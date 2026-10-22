# Pure-Swift `.bark` unpacker: bit-exactness report

Goal: prove that `bench/runner` target `bark-unpack` (pure Swift, no Python, no
constriction, no liblzma) reproduces Underdog's `bark_loader.load_state_dict` +
`bark_mlx.prepare` output exactly, before anything goes into the app.

Reference: `ConwayResearch/Underdog-Bark-3.0-Clean@6d34ed86` and
`ConwayResearch/Underdog-Bark-3.0@85db2ad1` (`bark_loader.py`, `bark_mlx.py`,
`model.bark`, `mlx/*`, downloaded by `bench/fetch.py` into
`bench/.cache/models/{clean,bark}-src`). Python env for the reference: uv venv
at `/tmp/barkref`, Python 3.12, `mlx==0.32.2 mlx-audio==0.5.3
constriction==0.5.0 numpy==2.5.4` (the `bench/fetch.py` pins).

## Algorithm

### Container (`bark_loader.load_state_dict`)

`u64 LE n` | `n` bytes JSON header `{format, config, index[]}` | blobs, in
index order. Both files are `bark-levels-v3` (see *Format coverage*). Each index
entry `e` (`n` name, `k` kind, `shape`):

- `raw`: `b` bytes (`zr`: LZMA-compressed). dtype `torch.int64` -> i64,
  `torch.int32` -> i32, anything else (all `torch.float32` entries) -> **f16**.
- `ansint{bits}`: `s` bytes of f16 row scales (`zs`: LZMA), `meta` bytes of u32
  symbol counts, `b` bytes of u32 ANS words. Decode `prod(shape)` symbols with one
  categorical model; `q = sym - (2^(bits-1) - 1)` (constriction returns int32
  here, so no unsigned wrap); value `= f32(q) * f32(scale[row])`, rows =
  `len(scale)`. Result f32.
- `levels2`: `lev` bytes f16 `[rows, K]` levels (`zl`: LZMA); `meta` = column
  classes (4 bits per column, MSB-first `np.unpackbits` order, `nb =
  ceil(cols*4/8)` bytes) then `16 x (2K+1)` u32 counts; `b` bytes ANS words.
  `cols = prod(shape[1:])`. One ANS coder for the whole tensor; for class
  `c = 0..15` in order: columns `idx = [j | cls[j] == c]` ascending, decode
  `rows*len(idx)` symbols with the class-`c` model; symbol `t` goes to column
  `idx[t / rows]`, row `t % rows` (column-major within the class). Code -> value:
  `0 -> 0`, `1..K -> lev[r][code-1]`, `K+1..2K -> -lev[r][code-K-1]`, in f32.
  Result f32.

### constriction 0.5.0 (`AnsCoder(words)` + `Categorical(p, perfect=False)`)

Source: github.com/bamler-lab/constriction tag `v0.5.0`.

- Python `Categorical(probabilities, perfect=False)` with lazy unset ->
  `(lazy, perfect) = (false, false)`
  ([pybindings/stream/model.rs#L509-L530](https://github.com/bamler-lab/constriction/blob/v0.5.0/src/pybindings/stream/model.rs#L509-L530)) ->
  `DefaultContiguousCategoricalEntropyModel::from_floating_point_probabilities_fast(p, None)`
  on f64 input ([#L460-L491](https://github.com/bamler-lab/constriction/blob/v0.5.0/src/pybindings/stream/model.rs#L460-L491)).
  `DefaultContiguousCategoricalEntropyModel = ContiguousCategoricalEntropyModel<u32, Vec<u32>, 24>`
  ([stream/model/categorical/contiguous.rs#L21-L22](https://github.com/bamler-lab/constriction/blob/v0.5.0/src/stream/model/categorical/contiguous.rs#L21-L22)): PRECISION = 24.
- Python passes `p = counts / counts.sum()` (f64; counts are integers < 2^53
  so `counts.sum()` is exact regardless of numpy's pairwise summation, and
  each `p[i]` is one correctly rounded f64 division).
- `fast_quantized_cdf`
  ([stream/model/categorical.rs#L16-L54](https://github.com/bamler-lab/constriction/blob/v0.5.0/src/stream/model/categorical.rs#L16-L54)):
  `n = len(p)` must satisfy `2 <= n < 2^24 - 1`;
  `free_weight = 2^24 - n` (u32); `normalization = sum(p)` (sequential f64 left
  fold); `scale = f64(free_weight) / normalization`; then for `i = 0..n-1`:
  `cdf[i] = u32(trunc(cum * scale)) + i` with `cum` the sequential f64 sum of
  `p[0..i-1]` (Rust `f64 as u32`: truncation toward zero, saturating). Then
  `cdf[n] = 2^24` (`from_fixed_point_cdf`,
  [contiguous.rs#L499-L511](https://github.com/bamler-lab/constriction/blob/v0.5.0/src/stream/model/categorical/contiguous.rs#L499-L511)).
  Every symbol gets >= 1 slot through the `+ i` slack.
- Symbol lookup `quantile_function`
  ([contiguous.rs#L628-L664](https://github.com/bamler-lab/constriction/blob/v0.5.0/src/stream/model/categorical/contiguous.rs#L628-L664)):
  binary search over `cdf[0..n-1]` for the last `i` with `cdf[i] <= quantile`;
  returns `(i, cdf[i], cdf[i+1] - cdf[i])`.
- `AnsCoder(words)` (seal=False) -> `AnsCoder::from_compressed(Vec<u32>)`
  ([pybindings/stream/stack.rs#L218-L235](https://github.com/bamler-lab/constriction/blob/v0.5.0/src/pybindings/stream/stack.rs#L218-L235)),
  `DefaultAnsCoder = AnsCoder<u32, u64>`
  ([stream/stack.rs#L139](https://github.com/bamler-lab/constriction/blob/v0.5.0/src/stream/stack.rs#L139)).
  The `Vec` backend is a stack: `read()` = `Vec::pop()` (last word first,
  [backends.rs#L495-L506](https://github.com/bamler-lab/constriction/blob/v0.5.0/src/backends.rs#L495-L506)).
  Initial state ([stack.rs#L440-L462](https://github.com/bamler-lab/constriction/blob/v0.5.0/src/stream/stack.rs#L440-L462)):
  pop `w0` (error if 0); `state = w0`; while a word pops: `state = state<<32 | w`,
  stop once `state >= 2^32` (so: at most one more word). Empty input -> state 0.
- `decode(model, amt)` -> `decode_iid_symbols`, each step `decode_symbol`
  ([stack.rs#L1070-L1100](https://github.com/bamler-lab/constriction/blob/v0.5.0/src/stream/stack.rs#L1070-L1100)):
  `q = state mod 2^24`; `(s, left, prob) = quantile(q)`;
  `state = (state >> 24) * prob + (q - left)`; if `state < 2^32` and a word
  pops: `state = state<<32 | w`. Decoding past the end is defined (no refill),
  never an error. The coder persists across the 16 class models of a levels2
  tensor.

### LZMA blobs

All 688 compressed blobs in each file start with `fd 37 7a 58 5a 00` (xz
container). Decoded with Apple `Compression` (`COMPRESSION_LZMA`, which reads
the xz container) through the streaming `compression_stream` API.

### Renames (`bark_mlx.to_mlx_names`) and output

- Drop `*num_batches_tracked`, `vad_head*`. Everything is converted to f32 first.
- `decoder.lstm.{weight_ih,weight_hh,bias_ih,bias_hh}_l{i}` ->
  `decoder.prediction.dec_rnn.lstm.{i}.{Wx,Wh,bias}`; `bias = 0 + bias_ih + bias_hh`
  in f32 (two-operand IEEE add, order irrelevant).
- `encoder.subsampling.layers.N.weight` (4-D) transposed `(0,2,3,1)`;
  `conv.{depthwise_conv,pointwise_conv1,pointwise_conv2}.weight` transposed
  `(0,2,1)`; then the `_RENAMES` regex chain, in order.
- fp16 folder: every tensor `f32 -> f16` (`mx.astype`, round-to-nearest-even
  = Swift `Float16(Float)`), `config.json` copied from `mlx/`.
- 4-bit folder: `bark_mlx.prepare` loads the fp16 folder into mlx-audio's
  Parakeet and calls `nn.quantize(model, group_size=64, bits=4)`. mlx 0.32.2's
  default predicate quantizes every module with `to_quantized`: in this graph,
  220 `Linear` + 1 `Embedding` (verified by enumerating `named_modules()`):
  `decoder.prediction.embed`, `encoder.pre_encode.out`,
  `encoder.layers.N.feed_forward{1,2}.linear{1,2}`,
  `encoder.layers.N.self_attn.linear_{q,k,v,out,pos}`, `joint.enc`,
  `joint.pred`, `joint.joint_net.2`. All other 476 tensors are unchanged f16
  (verified equal between the reference fp16 and 4-bit files). `config.json`
  gets `"quantization": {"bits": 4, "group_size": 64, "mode": "affine"}` via
  `json.dump`; the source config is already in `json.dumps` default form
  (round-trip identical), so this is a textual append before the final `}`.
- Affine quantize = mlx 0.32.2 Metal kernel `affine_quantize`
  (`mlx/backend/metal/kernels/quantized.h` L2621-L2724 in the wheel's
  include dir), per group of 64 consecutive f16 values along the last axis,
  in f32: `w_min = min(FLT16_MAX, vals)`, `w_max = max(0, vals)` (note: the
  max starts at 0, the min at the f16 max), `scale = max((w_max - w_min)/15, 1e-7)`;
  `side = |w_min| > |w_max|`; `scale = side ? scale : -scale`;
  `edge = side ? w_min : w_max`; `q0 = round(edge/scale)` (half away from zero);
  if `q0 == 0`: bias 0, else `scale = edge/q0`, `bias = edge`; stored
  `f16(scale)`, `f16(bias)`; `q_i = min(round((w_i - bias)/scale), 15)` as u8;
  value `i` of the group goes to bits `4*(i%8)` of u32 word `i/8`.

## Implementation

- `bench/runner/Sources/bark-unpack/main.swift`, target `bark-unpack` in
  `bench/runner/Package.swift` (no package dependencies; imports only
  `Foundation` and `Compression`; shares no code with the app or `otis-bench`).
- `bench/unpack_check.py` (uv script, same pins as `fetch.py`): reference
  `dump-sd` (calls the repo's own `bark_loader.load_state_dict`), `cmp-sd`,
  `cmp-st` (per-tensor byte compare of two safetensors via their headers; on
  mismatch prints differing element count and max abs diff, 4-bit codes
  unpacked).
- Streaming: the output plan (names, dtypes, shapes, offsets) is computed from
  the `.bark` index alone, the safetensors header is written first, then each
  tensor is decoded, renamed/transposed, converted (and quantized) and appended
  before the next is read. Only one tensor (plus one pending LSTM bias) is in
  memory. The `.bark` is read sequentially with `FileHandle`, not mapped.
- Safetensors layout: header keys sorted, `"__metadata__":null`, no padding
  (as mlx writes it); data in decode order. mlx orders data by
  `std::unordered_map` iteration, so whole-file bytes differ while every tensor
  (name, dtype, shape, bytes) is identical. Loaders read by header offsets.
- Format coverage: both published files are `bark-levels-v3` (723 entries:
  264 `levels2` all `zl`, 33 `ansint6` (31 `zs`, 2 not), 2 `ansint5` (`zs`),
  400 `raw` f16 (391 `zr`, 9 not), 24 `raw` int64). No `bark-levels-v2` file
  exists in either repo revision, so v2 is untested; v2 differs only in the
  absent `z*` flags, which take the already-exercised uncompressed branches.
- Bug found in my first reference dump, not in Swift: `np.ascontiguousarray`
  turns 0-d `num_batches_tracked` into shape `(1,)`; fixed by recording
  `v.shape` (24 false metadata mismatches, bytes were equal).

## Commands and observed output

Machine: Apple M5 Pro, macOS 26.6.1, Swift 6.4. Paths relative to `bench/`;
`B=runner/.build/release/bark-unpack`, `U=.cache/unpack`, `M=.cache/models`.

```
$ (cd runner && cp ../../Package.resolved . && swift build -c release --product bark-unpack)
Build complete! (5.40 secs.)

# (a) pre-rename state dict
$ /usr/bin/time -l $B --dump-sd $M/clean-src/model.bark $U/sd-clean-swift
format bark-levels-v3, 723 entries
        7.46 real         6.44 user         0.31 sys
           276594688  maximum resident set size
$ /usr/bin/time -l uv run unpack_check.py dump-sd $M/clean-src/model.bark $U/sd-clean-py
       11.73 real        11.10 user         0.42 sys
          2858467328  maximum resident set size
$ uv run unpack_check.py cmp-sd $U/sd-clean-py $U/sd-clean-swift
state dict: 723 identical, 0 mismatched, 723 vs 723 tensors
$ (same for $M/bark-src) cmp-sd $U/sd-bark-py $U/sd-bark-swift
state dict: 723 identical, 0 mismatched, 723 vs 723 tensors

# (b) final folders; Swift
$ /usr/bin/time -l $B $M/{clean,bark}-src/model.bark $U/<f>-<bits>-swift --bits {16,4}
  (times/RSS in the table)
# Python reference, fresh, same venv pins:
$ cd $M/<f>-src && /usr/bin/time -l python -c "import sys, bark_mlx as B; \
    B.prepare(sys.argv[1], sys.argv[2], int(sys.argv[3]))" model.bark $U/<f>-<bits>-py <bits>
$ uv run unpack_check.py cmp-st $M/clean-fp16/model.safetensors $U/clean-16-swift/model.safetensors
safetensors: 697 identical, 0 mismatched, 697 vs 697 tensors; file sha256 9f95aa16847b6c20 vs 74636fc4147efbde
$ ... cmp-st $M/clean-4bit/... $U/clean-4-swift/...
safetensors: 1139 identical, 0 mismatched, 1139 vs 1139 tensors; file sha256 fd405176b1e3e12b vs 95a6ba7d9a37be4e
$ ... cmp-st $M/bark-fp16/... $U/bark-16-swift/...
safetensors: 697 identical, 0 mismatched, 697 vs 697 tensors; file sha256 af405e8a85140581 vs 62df5fc3d22ed09c
$ ... cmp-st $M/bark-4bit/... $U/bark-4-swift/...
safetensors: 1139 identical, 0 mismatched, 1139 vs 1139 tensors; file sha256 a389b2b3d3bf9110 vs a24302b1282caba3
# config.json, tokenizer.model, tokenizer.vocab, vocab.txt: cmp identical in all 4 folders
# (incl. the 4-bit config.json with the appended "quantization" key).
# The fresh Python outputs ($U/<f>-<bits>-py) have the same file sha256 as the
# fetch.py folders and also compare 697/1139 identical against Swift.

# (c) transcription with the existing otis-bench binary (scripts/bench.sh build)
$ otis-bench parakeet $U/clean-4-swift data/manifest.json 0.0 $U/clean-4bit-swift.jsonl
$ jq -c 'select(.event=="clip")|[.id,.text]' | sort, then cmp against
  runs/2026-10-21-all-librispeech_ami/clean-4bit.jsonl
150 clips (100 librispeech + 50 ami): clean-4bit transcripts identical
# same for clean-fp16 (extra): clean-fp16 transcripts identical
```

## Results

| Check | Clean 3.0 | Bark 3.0 |
|---|---|---|
| Format | bark-levels-v3 | bark-levels-v3 |
| (a) state dict tensors byte-identical | 723/723 | 723/723 |
| (b) fp16 safetensors tensors identical | 697/697, yes | 697/697, yes |
| (b) 4-bit safetensors tensors identical | 1139/1139, yes | 1139/1139, yes |
| (b) whole-file bytes identical | no (data order only, see above) | no (same) |
| config/tokenizer files identical | yes | yes |
| (c) transcripts librispeech+ami, 4-bit | identical, 150/150 | not run (not requested) |
| (c) transcripts librispeech+ami, fp16 | identical, 150/150 | not run |

Peak RSS (`/usr/bin/time -l`, maximum resident set size) and wall time:

| Run | Swift time | Swift peak RSS | Python time | Python peak RSS |
|---|---|---|---|---|
| Clean fp16 | 7.37 s | 263 MB | 12.01 s | 6.50 GB |
| Clean 4-bit | 8.34 s | 259 MB | 13.43 s | 7.89 GB |
| Bark fp16 | 6.88 s | 248 MB | 11.75 s | 6.49 GB |
| Bark 4-bit | 7.96 s | 242 MB | 12.36 s | 7.88 GB |
| Clean state-dict dump only | 7.46 s | 277 MB | 11.73 s | 2.86 GB |

Swift is single-threaded; the time is dominated by ANS decoding. Python's
4-bit quantize runs on the GPU; Swift's runs on one CPU core.

## Known / Unknown

Known:
- constriction 0.5.0 `AnsCoder` + `Categorical(perfect=False)` is reproduced
  bit-exactly (every levels2/ansint tensor of both files identical).
- Apple `Compression` `COMPRESSION_LZMA` decodes all 688 xz blobs per file
  (`compression_decode_buffer` where the size is known from the shape;
  `compression_stream` for ansint scales, whose count is not in the header);
  the resulting tensors are byte-identical to Python `lzma.decompress`. No
  fallback was needed.
- A pure-Swift CPU port of mlx 0.32.2's Metal `affine_quantize` (IEEE f32
  ops, `rounded()` = Metal `round`, half away from zero) matches the GPU
  output for all 221 quantized tensors of both models. No mlx-swift needed.
- Transcripts from the Swift-unpacked Clean 4-bit and fp16 folders equal the
  existing results exactly.

Unknown:
- `bark-levels-v2`: no published file to test; same code path minus LZMA.
- Quantization equality is empirical for these weights: if mlx compiled its
  Metal kernels with non-IEEE division, some other weights could round
  differently; none did here (0 of ~0.6 G codes, scales, biases). Groups where
  `(w - bias)/scale` rounds below 0 would hit a uint8 cast with undefined
  behavior in Metal; the Swift port throws instead (never triggered).
- Behavior on other mlx versions (the app's mlx-swift 0.31.6) was not checked;
  the port pins 0.32.2's kernel semantics, which are what the Python reference
  produced.
- Python RSS includes the mlx/mlx-audio import and the extra fp16-save +
  reload step of `prepare`; Swift's does not need them.
