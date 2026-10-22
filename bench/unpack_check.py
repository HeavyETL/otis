# /// script
# requires-python = "==3.12.*"
# dependencies = [
#     "mlx==0.32.2",
#     "mlx-audio==0.5.3",
#     "constriction==0.5.0",
#     "numpy==2.5.4",
# ]
# ///
"""Reference side of the bark-unpack bit-exactness check (bench/UNPACK.md).

  dump-sd <model.bark> <dir>      bark_loader.load_state_dict -> <dir>/<name>.bin + index.json
  cmp-sd <dirA> <dirB>            byte-compare two state-dict dumps
  cmp-st <a.safetensors> <b.safetensors>   byte-compare per tensor
"""
import hashlib
import json
import os
import sys

import numpy as np


def dump_sd(bark, out):
    sys.path.insert(0, os.path.dirname(os.path.abspath(bark)))
    from bark_loader import load_state_dict
    sd, _ = load_state_dict(bark, as_numpy=True)
    os.makedirs(out, exist_ok=True)
    index = {}
    for k, v in sd.items():
        # tobytes() is C-order; record v.shape (np.ascontiguousarray would
        # turn 0-d scalars into shape (1,)).
        open(f"{out}/{k}.bin", "wb").write(v.tobytes())
        index[k] = [v.dtype.str, list(v.shape)]
    json.dump(index, open(f"{out}/index.json", "w"), sort_keys=True)


def cmp_sd(a, b):
    ia, ib = json.load(open(f"{a}/index.json")), json.load(open(f"{b}/index.json"))
    if set(ia) != set(ib):
        print("key sets differ:", sorted(set(ia) ^ set(ib))[:10])
    same = bad = 0
    for k in sorted(set(ia) & set(ib)):
        if ia[k] != ib[k]:
            print(f"MISMATCH meta {k}: {ia[k]} vs {ib[k]}"); bad += 1; continue
        x, y = open(f"{a}/{k}.bin", "rb").read(), open(f"{b}/{k}.bin", "rb").read()
        if x == y:
            same += 1
            continue
        bad += 1
        dt = np.dtype(ia[k][0])
        xa, ya = np.frombuffer(x, dt).astype(np.float64), np.frombuffer(y, dt).astype(np.float64)
        print(f"MISMATCH {k}: {int((xa != ya).sum())} elems differ, max abs diff {np.abs(xa - ya).max()}")
    print(f"state dict: {same} identical, {bad} mismatched, {len(ia)} vs {len(ib)} tensors")
    return bad == 0 and set(ia) == set(ib)


def st_tensors(path):
    f = open(path, "rb")
    n = int.from_bytes(f.read(8), "little")
    h = json.loads(f.read(n))
    h.pop("__metadata__", None)
    return f, 8 + n, h


def cmp_st(a, b):
    fa, oa, ha = st_tensors(a)
    fb, ob, hb = st_tensors(b)
    if set(ha) != set(hb):
        print("key sets differ:", sorted(set(ha) ^ set(hb))[:10])
    same = bad = 0
    for k in sorted(set(ha) & set(hb)):
        ta, tb = ha[k], hb[k]
        if (ta["dtype"], ta["shape"]) != (tb["dtype"], tb["shape"]):
            print(f"MISMATCH meta {k}: {ta} vs {tb}"); bad += 1; continue
        fa.seek(oa + ta["data_offsets"][0]); x = fa.read(ta["data_offsets"][1] - ta["data_offsets"][0])
        fb.seek(ob + tb["data_offsets"][0]); y = fb.read(tb["data_offsets"][1] - tb["data_offsets"][0])
        if x == y:
            same += 1
            continue
        bad += 1
        dt = {"F16": np.float16, "U32": np.uint32, "F32": np.float32}[ta["dtype"]]
        xa, ya = np.frombuffer(x, dt), np.frombuffer(y, dt)
        if dt is np.uint32:  # compare the 4-bit codes
            xa = ((xa[:, None] >> (4 * np.arange(8, dtype=np.uint32))) & 15).ravel()
            ya = ((ya[:, None] >> (4 * np.arange(8, dtype=np.uint32))) & 15).ravel()
        xa, ya = xa.astype(np.float64), ya.astype(np.float64)
        print(f"MISMATCH {k}: {int((xa != ya).sum())}/{xa.size} elems differ, max abs diff {np.abs(xa - ya).max()}")
    sha = lambda p: hashlib.sha256(open(p, "rb").read()).hexdigest()[:16]
    print(f"safetensors: {same} identical, {bad} mismatched, {len(ha)} vs {len(hb)} tensors; "
          f"file sha256 {sha(a)} vs {sha(b)}")
    return bad == 0 and set(ha) == set(hb)


if __name__ == "__main__":
    cmd, *rest = sys.argv[1:]
    ok = {"dump-sd": lambda: dump_sd(*rest) or True, "cmp-sd": lambda: cmp_sd(*rest),
          "cmp-st": lambda: cmp_st(*rest)}[cmd]()
    sys.exit(0 if ok else 1)
