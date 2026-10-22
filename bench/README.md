# ASR benchmark

Self-downloading WER / latency / memory benchmark for every model in the Otis
catalog plus candidate models, under the same MLX stack the app ships. Needs
`uv`, `jq`, Xcode, and network on first run.

```sh
scripts/bench.sh --chart                            # all models on librispeech,ami + frontier PNG
scripts/bench.sh --models catalog --sets librispeech,ami,long
scripts/bench.sh --models parakeet-tdt-0.6b-v3-bf16,bark-4bit
scripts/bench.sh --models whisper-base.en --local ~/clips  # *.wav + same-name *.txt references
```

`--models` takes ids or groups: `all` (default; catalog + candidates),
`catalog`, `candidates`. Catalog ids are the `ModelSpec` ids in
`Sources/otis/ModelCatalog/Registry.swift` (including
`bark-3.0-clean-4bit`); candidates are `bark-fp16`, `bark-4bit`,
`clean-fp16` (Clean 4-bit is benched as the catalog entry). `uv run bench/fetch.py --list
--models all` prints the resolved ids. The baseline for Δ is the catalog
Parakeet model when it is in the run, otherwise the first id.

Output: `bench/results/YYYY-MM-DD-<models>-<sets>.md` plus `.json` (per-model
summary) and, with `--chart`, `.png`. Commit them. Everything downloaded or
built goes to `bench/.cache/` (git-ignored); reruns reuse it. Raw per-clip
JSONL (hyp, latency, MLX peak, RSS, footprint) lands in
`bench/.cache/runs/<tag>/`.

## Pieces

- `fetch.py` (uv script, pinned deps): clips from
  `hf-audio/esb-datasets-test-only-sorted@de79e57a`:
  LibriSpeech `test.clean` every 26th row (100 clips, 764 s); AMI `test`
  every 250th row with ≥2 s, then rows `i % 60 == 0` with ≥2 s and ≥4
  reference words up to 50 clips (331 s); `long` = the 100 LibriSpeech clips
  concatenated and tiled/truncated to 120/300/600 s (no reference; latency and
  memory only).
  Catalog models are parsed read-only from `Registry.swift` (id, display
  name, engine, repo, revision) and `ModelArtifacts.swift` (the exact file
  list Otis downloads, and the Whisper tokenizer artifact per model), so new
  catalog entries are benched without edits here. Artifacts that declare
  `unpack: .bark4Bit` (`ModelArtifact.Unpack`, output subdirectory read from
  `ModelArtifact.swift`) are downloaded as Otis pins them (`model.bark`,
  `mlx/*`, `NOTICE`) and unpacked by `runner`'s `bark-unpack` into the same
  subdirectory (`mlx-4bit/`), idempotently. Whisper tokenizers are laid
  out as the `HubCache` that `WhisperModel.fromDirectory` reads
  (`.cache/tokenizers/<repo>@<rev>/mlx-audio/<repo>_tokenizer_only/`), as
  Otis's `otis-tokenizers` cache does. Candidates: `bark-*` from
  `ConwayResearch/Underdog-Bark-3.0@85db2ad1`, `clean-*` from
  `ConwayResearch/Underdog-Bark-3.0-Clean@6d34ed86`, unpacked by each repo's
  own Python `bark_mlx.prepare` (6.5–8 GB RAM peak, once). Each model folder gets a
  `.bench.json` (engine, pad, tokenizer cache, size). Completion markers make
  every step idempotent.
- `runner/` (separate SwiftPM package; targets `otis-bench` and
  `bark-unpack`, both built by `scripts/bench.sh` before fetching): not part of the otis
  package, so the app build and bundle are unaffected. Depends on
  mlx-audio-swift `0.1.3` and swift-huggingface `0.9.0` like the app;
  `scripts/bench.sh` copies the app's `Package.resolved` into `runner/`
  before building, because a fresh transitive resolve fails to compile
  (Sendable errors in `ParakeetModel.swift`). Keep the runner's pins equal to
  `Package.swift`.
- `runner` target `bark-unpack`: pure-Swift `.bark` -> MLX folder unpacker
  (same algorithm as the app's `BarkUnpacker`; no Python, constriction or
  liblzma). `UNPACK.md` documents the format, the constriction 0.5.0 ANS
  decoder it reimplements, and the bit-exactness check against the Python
  reference; `unpack_check.py` (uv script) is that reference side
  (state-dict dump and per-tensor byte compare).
- `score.py` (uv script): Whisper `EnglishTextNormalizer` on ref and hyp,
  jiwer corpus WER per set, 10k-resample bootstrap 95% CI over clips, and a
  paired-bootstrap Δ against the baseline. Models that fail to load or miss
  clips are listed as FAILED. `--json` writes the summary used by `chart.py`.
- `chart.py` (uv script): WER (unweighted mean of the scored sets) vs size
  (log x), Pareto frontier, catalog vs candidate colouring; labels placed
  with adjustText to avoid overlap. Size = bytes of the files Otis downloads
  for catalog models (for `bark-3.0-clean-4bit`, the pinned `.bark` files;
  the unpacked size is noted in the label); bytes of the unpacked MLX folder
  for candidates (the `.bark` size is noted in the label).

## Gap vs the app

The runner loads models exactly as `MLXTranscriber.warmUp` does
(`WhisperModel.fromDirectory(dir, cache:)`,
`CohereTranscribeModel.fromDirectory`, `ParakeetModel.fromDirectory`), primes
once with 1 s of silence, and calls `generate(audio:)` with default params
(bf16 compute, single chunk ≤1200 s). It does **not** reproduce: the Silero
VAD no-speech gate, the trailing pad to `Fixed.minClipSeconds` (1.2 s; all
dataset clips are ≥2 s so this is a no-op there, not for `--local` clips), or
`MLXTranscriber.sanitize`. Leading pad: `bark-*` 0.25 s
(`bark_mlx.transcribe` default); everything else 0 s (Clean's evaluated
setting; the app adds none).
