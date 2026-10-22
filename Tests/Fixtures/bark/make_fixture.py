# /// script
# requires-python = "==3.12.*"
# dependencies = [
#     "constriction==0.5.0",
#     "numpy==2.5.4",
# ]
# ///
"""Writes tiny.bark and expected.json for BarkUnpackerTests.

  uv run Tests/Fixtures/bark/make_fixture.py

tiny.bark is a bark-levels-v3 file covering levels2 (LZMA and plain
levels), ansint6/ansint5 (LZMA and plain scales), raw f16 (LZMA and plain),
raw int64, the LSTM bias pair, both transposed conv kinds and a dropped
vad_head tensor. expected.json holds the state dict as decoded by
`reference_load_state_dict`, a verbatim copy of the decode loop of
Underdog's bark_loader.load_state_dict
(ConwayResearch/Underdog-Bark-3.0-Clean@6d34ed86), plus the f16 output of
the tensors bark_mlx.prepare leaves unquantized.
"""
import base64
import json
import lzma
import os

import constriction
import numpy as np

NC = 16
HERE = os.path.dirname(os.path.abspath(__file__))
rng = np.random.default_rng(20261021)


def categorical(counts):
    c = counts.astype(np.float64)
    return constriction.stream.model.Categorical(c / c.sum(), perfect=False)


def levels2(name, shape, K, lzma_levels):
    rows, cols = shape[0], int(np.prod(shape[1:]))
    lev = np.sort(
        rng.uniform(0.01, 0.5, (rows, K)).astype(np.float16), axis=1
    )
    codes = rng.integers(0, 2 * K + 1, (rows, cols)).astype(np.uint32)
    cls = rng.integers(0, NC, cols).astype(np.uint8)
    cls[:NC] = np.arange(NC)  # every class non-empty
    counts = np.ones((NC, 2 * K + 1), np.uint32)
    for c in range(NC):
        idx = np.nonzero(cls == c)[0]
        counts[c] += np.bincount(
            codes[:, idx].T.ravel(), minlength=2 * K + 1
        ).astype(np.uint32)
    enc = constriction.stream.stack.AnsCoder()
    for c in reversed(range(NC)):
        idx = np.nonzero(cls == c)[0]
        enc.encode_reverse(
            codes[:, idx].T.ravel().astype(np.int32), categorical(counts[c])
        )
    words = enc.get_compressed().astype(np.uint32).tobytes()
    nb = (cols * 4 + 7) // 8
    nibbles = np.zeros(nb * 2, np.uint8)
    nibbles[:cols] = cls
    packed = (nibbles[0::2] << 4 | nibbles[1::2]).astype(np.uint8)
    meta = packed.tobytes() + counts.tobytes()
    levb = lev.tobytes()
    if lzma_levels:
        levb = lzma.compress(levb)
    entry = dict(n=name, k="levels2", shape=shape, K=K, lev=len(levb),
                 zl=lzma_levels, meta=len(meta), b=len(words))
    return entry, levb + meta + words


def ansint(name, shape, bits, lzma_scales):
    rows = shape[0]
    count = int(np.prod(shape))
    half = 2 ** (bits - 1) - 1
    nsym = 2 * half + 1
    sym = rng.integers(0, nsym, count).astype(np.int32)
    counts = (np.bincount(sym, minlength=nsym) + 1).astype(np.uint32)
    enc = constriction.stream.stack.AnsCoder()
    enc.encode_reverse(sym, categorical(counts))
    words = enc.get_compressed().astype(np.uint32).tobytes()
    scale = rng.uniform(0.001, 0.1, rows).astype(np.float16).tobytes()
    if lzma_scales:
        scale = lzma.compress(scale)
    meta = counts.tobytes()
    entry = dict(n=name, k=f"ansint{bits}", shape=shape, s=len(scale),
                 zs=lzma_scales, meta=len(meta), b=len(words))
    return entry, scale + meta + words


def raw(name, shape, dtype, compress):
    if dtype == "torch.int64":
        data = rng.integers(-5, 5, shape).astype(np.int64).tobytes()
    else:
        values = rng.normal(0, 0.2, shape).astype(np.float16)
        if values.size:
            values.flat[0] = -0.0  # exercises bark_mlx's `0 + v`
        data = values.tobytes()
    if compress:
        data = lzma.compress(data)
    entry = dict(n=name, k="raw", shape=shape, dtype=dtype, b=len(data),
                 zr=compress)
    return entry, data


def reference_load_state_dict(raw_bytes):
    raw = raw_bytes
    n = int.from_bytes(raw[:8], "little")
    head = json.loads(raw[8:8 + n])
    p = 8 + n
    sd = {}

    def _unz(b, flag):
        return lzma.decompress(b) if flag else b

    for e in head["index"]:
        shape = e["shape"]
        if e["k"] == "levels2":
            K, rows, cols = e["K"], shape[0], int(np.prod(shape[1:]))
            lev = np.frombuffer(_unz(raw[p:p + e["lev"]], e.get("zl")), np.float16).reshape(rows, K); p += e["lev"]
            meta = raw[p:p + e["meta"]]; p += e["meta"]
            nb = (cols * 4 + 7) // 8
            bits = np.unpackbits(np.frombuffer(meta[:nb], np.uint8))[:cols * 4].reshape(cols, 4)
            cls = np.packbits(np.concatenate([np.zeros((cols, 4), np.uint8), bits], 1), axis=1)[:, 0]
            counts = np.frombuffer(meta[nb:], np.uint32).reshape(NC, 2 * K + 1).astype(np.float64)
            words = np.frombuffer(raw[p:p + e["b"]], np.uint32).copy(); p += e["b"]
            dec = constriction.stream.stack.AnsCoder(words)
            codes = np.empty((rows, cols), np.uint8)
            for c in range(len(counts)):
                idx = np.nonzero(cls == c)[0]
                model = constriction.stream.model.Categorical(counts[c] / counts[c].sum(), perfect=False)
                codes[:, idx] = dec.decode(model, rows * len(idx)).reshape(len(idx), rows).T
            lev = lev.astype(np.float32)
            mag = np.where(codes == 0, 0, np.where(codes <= K, codes, codes - K)).astype(np.int64)
            val = np.take_along_axis(np.concatenate([np.zeros((lev.shape[0], 1), np.float32), lev], 1), mag, 1)
            sd[e["n"]] = np.where(codes > K, -val, val).reshape(shape)
        elif e["k"].startswith("ansint"):
            bits = int(e["k"][6:])
            scale = np.frombuffer(_unz(raw[p:p + e["s"]], e.get("zs")), np.float16).astype(np.float32); p += e["s"]
            counts = np.frombuffer(raw[p:p + e["meta"]], np.uint32).astype(np.float64); p += e["meta"]
            words = np.frombuffer(raw[p:p + e["b"]], np.uint32).copy(); p += e["b"]
            model = constriction.stream.model.Categorical(counts / counts.sum(), perfect=False)
            sym = constriction.stream.stack.AnsCoder(words).decode(model, int(np.prod(shape)))
            q = (sym - (2 ** (bits - 1) - 1)).astype(np.float32)
            sd[e["n"]] = (q.reshape(len(scale), -1) * scale[:, None]).reshape(shape)
        elif e["k"] == "raw":
            dtype = {"torch.int64": np.int64, "torch.int32": np.int32}.get(e["dtype"], np.float16)
            sd[e["n"]] = np.frombuffer(_unz(raw[p:p + e["b"]], e.get("zr")), dtype).copy().reshape(shape); p += e["b"]
    return sd


def main():
    parts = [
        levels2("encoder.layers.0.feed_forward1.linear1.weight",
                [8, 64], 3, True),
        levels2("encoder.layers.0.self_attn.q_proj.weight", [5, 64], 2,
                False),
        ansint("encoder_projector.weight", [4, 64], 6, True),
        ansint("decoder.decoder_projector.weight", [2, 64], 5, False),
        raw("encoder.layers.0.norm_out.weight", [64], "torch.float32",
            True),
        raw("joint.head.bias", [5], "torch.float32", False),
        raw("encoder.layers.0.conv.norm.num_batches_tracked", [],
            "torch.int64", False),
        raw("encoder.layers.0.conv.norm.running_mean", [4],
            "torch.float32", True),
        raw("decoder.lstm.bias_ih_l0", [8], "torch.float32", True),
        raw("decoder.lstm.bias_hh_l0", [8], "torch.float32", False),
        raw("encoder.subsampling.layers.0.weight", [2, 3, 2, 3],
            "torch.float32", True),
        raw("encoder.layers.0.conv.depthwise_conv.weight", [4, 2, 3],
            "torch.float32", False),
        raw("decoder.prediction_steps", [3], "torch.int64", True),
        raw("vad_head.weight", [2], "torch.float32", False),
    ]
    header = json.dumps(dict(format="bark-levels-v3", config="{}",
                             index=[e for e, _ in parts])).encode()
    data = (len(header).to_bytes(8, "little") + header
            + b"".join(b for _, b in parts))
    with open(os.path.join(HERE, "tiny.bark"), "wb") as f:
        f.write(data)

    sd = reference_load_state_dict(data)
    dtypes = {np.dtype(np.float32): "<f4", np.dtype(np.float16): "<f2",
              np.dtype(np.int64): "<i8", np.dtype(np.int32): "<i4"}
    state = {k: dict(dtype=dtypes[v.dtype], shape=list(v.shape),
                     data=base64.b64encode(
                         np.ascontiguousarray(v).tobytes()).decode())
             for k, v in sd.items()}

    # bark_mlx.prepare for the unquantized tensors: f32, renamed,
    # transposed, LSTM biases summed, then f16.
    f32 = {k: v.astype(np.float32) for k, v in sd.items()}
    out = {
        "encoder.layers.0.norm_out.weight":
            f32["encoder.layers.0.norm_out.weight"],
        "joint.joint_net.2.bias": f32["joint.head.bias"],
        "encoder.layers.0.conv.batch_norm.running_mean":
            f32["encoder.layers.0.conv.norm.running_mean"],
        "decoder.prediction.dec_rnn.lstm.0.bias":
            0 + f32["decoder.lstm.bias_ih_l0"]
            + f32["decoder.lstm.bias_hh_l0"],
        "encoder.pre_encode.conv.0.weight":
            f32["encoder.subsampling.layers.0.weight"].transpose(0, 2, 3, 1),
        "encoder.layers.0.conv.depthwise_conv.weight":
            f32["encoder.layers.0.conv.depthwise_conv.weight"]
            .transpose(0, 2, 1),
        "decoder.prediction_steps": f32["decoder.prediction_steps"],
    }
    unpacked = {k: dict(shape=list(v.shape),
                        data=base64.b64encode(np.ascontiguousarray(
                            v.astype(np.float16)).tobytes()).decode())
                for k, v in out.items()}
    with open(os.path.join(HERE, "expected.json"), "w") as f:
        json.dump(dict(state=state, unpacked=unpacked), f, indent=1,
                  sort_keys=True)
        f.write("\n")


if __name__ == "__main__":
    main()
