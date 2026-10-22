# /// script
# requires-python = "==3.12.*"
# dependencies = [
#     "mlx==0.32.2",
#     "mlx-audio==0.5.3",
#     "constriction==0.5.0",
#     "numpy==2.5.4",
#     "soundfile==0.14.0",
#     "soxr==1.1.0",
#     "datasets==5.1.0",
#     "huggingface_hub==2.2.0",
#     "transformers==5.20.2",
# ]
# ///
"""Download benchmark clips and models into bench/.cache (idempotent).

  uv run bench/fetch.py --models parakeet,bark-4bit --sets librispeech,ami
  uv run bench/fetch.py --sets local --local ~/my-clips   # *.wav + same-name *.txt
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import numpy as np
import soundfile as sf

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parent
CACHE = ROOT / ".cache"
DATA = CACHE / "data"
MODELS = CACHE / "models"
SR = 16000

DATASET = "hf-audio/esb-datasets-test-only-sorted"
DATASET_REV = "de79e57adf9983993bcc72586d7313460825f5eb"
CATALOG_DIR = REPO / "Sources/otis/ModelCatalog"
# Candidates not in the Otis catalog: family -> (repo, revision, label, leading pad s).
# Bark pads 0.25 s (bark_mlx.transcribe default); Clean's evaluated setting is 0.
BARK_REPOS = {
    "bark": ("ConwayResearch/Underdog-Bark-3.0", "85db2ad18ab41e534a222ee253c29191d77ed919", "Bark 3.0", 0.25),
    "clean": ("ConwayResearch/Underdog-Bark-3.0-Clean", "6d34ed8639b2b9a33e764acf06748519bbb950cf",
              "Bark 3.0 Clean", 0.0),
}
BARK_FILES = ["model.bark", "bark_loader.py", "bark_mlx.py", "NOTICE", "mlx/*"]
# clean-4bit is in the Otis catalog now (bark-3.0-clean-4bit), so not a candidate.
CANDIDATES = ["bark-fp16", "bark-4bit", "clean-fp16"]
LONG_SECONDS = [120, 300, 600]


def log(*a):
    print("[fetch]", *a, file=sys.stderr, flush=True)


def _block(src, start):
    """Text of the balanced (...) group opening at src[start] == '('."""
    depth = 0
    for i in range(start, len(src)):
        depth += {"(": 1, ")": -1}.get(src[i], 0)
        if depth == 0:
            return src[start:i + 1]
    raise ValueError("unbalanced")


def catalog():
    """Otis catalog parsed read-only from Registry.swift + ModelArtifacts.swift, so new
    entries are benched automatically. Returns {id: spec dict} in Registry order."""
    reg = (CATALOG_DIR / "Registry.swift").read_text()
    art = (CATALOG_DIR / "ModelArtifacts.swift").read_text()
    q = lambda key, s: re.search(rf'{key}:\s*"([^"]+)"', s).group(1)  # noqa: E731

    # artifact (repo, rev) -> file list; helper calls like cohereFiles(...) expand to that helper's names
    names = lambda s: re.findall(r'(?:gitFile|lfsFile)\(\s*"([^"]+)"', s)  # noqa: E731
    helpers = {}
    for m in re.finditer(r"func (\w+Files)\(", art):  # helper body: declaration to the next func
        body = art[m.start():]
        nxt = body.find("func ", 5)
        helpers[m.group(1)] = names(body[: nxt if nxt > 0 else None])
    artifacts, art_names, unpacks = {}, {}, {}
    for m in re.finditer(r"static let (\w+)\s*=\s*ModelArtifact\(", art):
        blk = _block(art, m.end() - 1)
        files = names(blk) + [f for h in re.findall(r"(\w+Files)\(", blk) for f in helpers[h]]
        key = (q("repository", blk), q("revision", blk))
        artifacts[key] = files
        u = re.search(r"unpack:\s*\.(\w+)", blk)
        unpacks[key] = u.group(1) if u else None
        art_names[m.group(1)] = key
    # tokenizer(for:) switch: case "a", "b": artifactName
    tok_fn = art[art.index("func tokenizer(for"):]
    tok_fn = tok_fn[: tok_fn.index("static let")]
    tokenizer_of = {}
    for ids, var in re.findall(r"case ((?:\"[^\"]+\"(?:,\s*)?)+):\s*(\w+)", tok_fn):
        for i in re.findall(r'"([^"]+)"', ids):
            tokenizer_of[i] = art_names[var]

    # ModelArtifact.Unpack: case -> output subdirectory (`case .bark4Bit: "mlx-4bit"`)
    unpack_dirs = dict(re.findall(r'case \.(\w+):\s*"([^"]+)"', (CATALOG_DIR / "ModelArtifact.swift").read_text()))

    out = {}
    for m in re.finditer(r"ModelSpec\(", reg):
        blk = _block(reg, m.end() - 1)
        mid = q("id", blk)
        repo, rev = q("engineID", blk), q("revision", blk)
        spec = {"id": mid, "label": q("displayName", blk), "engine": re.search(r"engine:\s*\.(\w+)", blk).group(1),
                "repo": repo, "revision": rev, "files": artifacts.get((repo, rev)), "catalog": True, "pad": 0.0,
                "tokenizer": None}
        if not spec["files"]:
            sys.exit(f"fetch: no ModelArtifact for {repo}@{rev}")
        if unpacks[(repo, rev)]:
            kind = unpacks[(repo, rev)]
            bits = re.fullmatch(r"bark(\d+)Bit", kind)
            if not bits or kind not in unpack_dirs:
                sys.exit(f"fetch: unsupported unpack .{kind} for {mid}")
            spec["unpack"] = {"kind": kind, "bits": int(bits.group(1)), "dir": unpack_dirs[kind]}
            spec["family"] = "clean" if repo.endswith("-Clean") else "bark"
        if mid in tokenizer_of:
            trepo, trev = tokenizer_of[mid]
            spec["tokenizer"] = {"repo": trepo, "revision": trev, "files": artifacts[(trepo, trev)]}
        out[mid] = spec
    if not out:
        sys.exit("fetch: no ModelSpec entries parsed from Registry.swift")
    return out


def candidate(name):
    fam, kind = name.split("-")
    repo, rev, label, pad = BARK_REPOS[fam]
    return {"id": name, "label": f"{label} {kind}", "engine": "parakeet", "repo": repo, "revision": rev,
            "files": BARK_FILES, "catalog": False, "pad": pad, "tokenizer": None,
            "bits": 16 if kind == "fp16" else 4, "family": fam}


def write_atomic(path: Path, data: bytes):
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_bytes(data)
    tmp.replace(path)


def save_clip(cid, wave):
    """wav (PCM16, for humans) + raw float32 (for otis-bench). Source audio is 16-bit, so lossless."""
    wav, f32 = DATA / f"{cid}.wav", DATA / f"{cid}.f32"
    if not wav.exists():
        tmp = DATA / f"{cid}.tmp.wav"
        sf.write(tmp, wave, SR, subtype="PCM_16")
        tmp.replace(wav)
    if not f32.exists():
        w, _ = sf.read(wav, dtype="float32")
        write_atomic(f32, w.astype(np.float32).tobytes())
    w = np.fromfile(f32, np.float32)
    return w, len(w) / SR


def entry(cid, set_, dur, ref):
    return {"id": cid, "set": set_, "path": str(DATA / f"{cid}.f32"), "wav": str(DATA / f"{cid}.wav"),
            "duration": round(dur, 4), "reference": ref}


def manifest_path(set_):
    return DATA / f"manifest.{set_}.json"


def complete(set_):
    p = manifest_path(set_)
    if not p.exists():
        return False
    return all(Path(e["path"]).exists() for e in json.loads(p.read_text()))


def stream(config, split):
    from datasets import Audio, load_dataset
    ds = load_dataset(DATASET, config, split=split, streaming=True, revision=DATASET_REV)
    return ds.cast_column("audio", Audio(decode=False))


def decode(row):
    import io
    w, sr = sf.read(io.BytesIO(row["audio"]["bytes"]), dtype="float32")
    assert sr == SR and w.ndim == 1, (sr, w.shape)
    return w


def fetch_librispeech():
    """test.clean, every 26th row -> 100 clips (spike rule)."""
    out = []
    for i, row in enumerate(stream("librispeech", "test.clean")):
        if i % 26:
            continue
        cid = f"librispeech_{i:05d}"
        _, dur = save_clip(cid, decode(row))
        out.append(entry(cid, "librispeech", dur, row["text"]))
        if len(out) == 100:
            break
    assert len(out) == 100, len(out)
    return out


def fetch_ami():
    """test: every 250th row with >=2 s (all of them), then rows i%60==0 not yet
    chosen with >=2 s and >=4 reference words, until 50 clips (spike rule)."""
    first, second = [], []
    for i, row in enumerate(stream("ami", "test")):
        if i % 250 and i % 60:
            continue
        dur = row["audio_length_s"]
        if dur < 2.0:
            continue
        if i % 250 == 0:
            first.append((i, row))
        elif len(row["text"].split()) >= 4 and len(second) < 50:
            second.append((i, row))
    picked = first + second[: 50 - len(first)]
    assert len(picked) == 50, len(picked)
    out = []
    for i, row in picked:
        cid = f"ami_{i:05d}"
        _, dur = save_clip(cid, decode(row))
        out.append(entry(cid, "ami", dur, row["text"]))
    return out


def fetch_long():
    """All 100 LibriSpeech clips concatenated, tiled/truncated to 120/300/600 s. No reference."""
    ls = json.loads(manifest_path("librispeech").read_text())
    cat = np.concatenate([np.fromfile(e["path"], np.float32) for e in ls])
    out = []
    for s in LONG_SECONDS:
        cid = f"long_{s}"
        f32 = DATA / f"{cid}.f32"
        n = s * SR
        if not f32.exists():
            write_atomic(f32, np.resize(cat, n).astype(np.float32).tobytes())
        out.append({"id": cid, "set": "long", "path": str(f32), "duration": float(s), "reference": None})
    return out


def fetch_local(src: Path):
    """User folder of *.wav + same-name *.txt; resampled to 16 kHz mono f32. Always rebuilt (cheap)."""
    import soxr
    dst = DATA / "local"
    dst.mkdir(parents=True, exist_ok=True)
    out = []
    for wav in sorted(src.glob("*.wav")):
        txt = wav.with_suffix(".txt")
        if not txt.exists():
            log(f"skip {wav.name}: no {txt.name}")
            continue
        w, sr = sf.read(wav, dtype="float32", always_2d=True)
        w = w.mean(1)
        if sr != SR:
            w = soxr.resample(w, sr, SR)
        f32 = dst / f"{wav.stem}.f32"
        write_atomic(f32, w.astype(np.float32).tobytes())
        out.append({"id": f"local_{wav.stem}", "set": "local", "path": str(f32), "wav": str(wav),
                    "duration": round(len(w) / SR, 4), "reference": txt.read_text().strip()})
    if not out:
        sys.exit(f"fetch: no *.wav with matching *.txt in {src}")
    return out


def fetch_sets(sets, local):
    DATA.mkdir(parents=True, exist_ok=True)
    if "long" in sets and "librispeech" not in sets and not complete("librispeech"):
        sets = ["librispeech"] + sets
    for s in sets:
        if s != "local" and complete(s):
            log(f"{s}: cached")
            continue
        log(f"{s}: fetching")
        if s == "librispeech":
            m = fetch_librispeech()
        elif s == "ami":
            m = fetch_ami()
        elif s == "long":
            m = fetch_long()
        elif s == "local":
            if not local:
                sys.exit("fetch: --sets local needs --local DIR")
            m = fetch_local(Path(local).expanduser())
        else:
            sys.exit(f"fetch: unknown set {s}")
        write_atomic(manifest_path(s), json.dumps(m, indent=1).encode())
        log(f"{s}: {len(m)} clips, {sum(e['duration'] for e in m):.1f} s")
    # combined manifest for the requested sets
    allm = [e for s in sets for e in json.loads(manifest_path(s).read_text())]
    write_atomic(DATA / "manifest.json", json.dumps(allm, indent=1).encode())


def snapshot(repo, rev, dest: Path, patterns):
    """Pinned download of `patterns` into dest; skipped when the marker matches."""
    from huggingface_hub import snapshot_download
    marker = dest / ".complete"
    want = json.dumps({"revision": rev, "files": sorted(patterns)})
    if marker.exists() and marker.read_text() == want:
        return dest
    log(f"download {repo}@{rev[:8]} -> {dest}")
    snapshot_download(repo, revision=rev, local_dir=dest, allow_patterns=patterns)
    marker.write_text(want)
    return dest


def unpack(src: Path, dest: Path, bits: int, rev: str):
    """Run the repo's own bark_mlx.prepare in a subprocess (6-8 GB peak once), atomically."""
    marker = dest / ".complete"
    if marker.exists() and marker.read_text().strip() == f"{rev} bits={bits}":
        return
    tmp = dest.with_name(dest.name + ".tmp")
    shutil.rmtree(tmp, ignore_errors=True)
    shutil.rmtree(dest, ignore_errors=True)
    log(f"unpack {src.name} -> {dest.name} (bits={bits})")
    code = "import sys, bark_mlx as B; B.prepare(sys.argv[1], sys.argv[2], int(sys.argv[3]))"
    subprocess.run([sys.executable, "-c", code, str(src / "model.bark"), str(tmp), str(bits)],
                   cwd=src, check=True, env={**os.environ, "PYTHONPATH": str(src)})
    (tmp / ".complete").write_text(f"{rev} bits={bits}\n")
    tmp.replace(dest)


def tokenizer_cache(tok):
    """HubCache root laid out as WhisperModel.fromDirectory expects
    (<root>/mlx-audio/<org>_<name>_tokenizer_only/), like Otis's otis-tokenizers cache."""
    sub = tok["repo"].replace("/", "_")
    root = CACHE / "tokenizers" / f"{sub}@{tok['revision']}"
    snapshot(tok["repo"], tok["revision"], root / "mlx-audio" / f"{sub}_tokenizer_only", tok["files"])
    return root


def visible_bytes(d: Path):
    return sum(p.stat().st_size for p in d.rglob("*")
               if p.is_file() and not any(part.startswith(".") for part in p.relative_to(d).parts))


def swift_unpack(tool: Path, src: Path, out: Path, bits: int, rev: str):
    """bench/runner bark-unpack (same algorithm as the app's BarkUnpacker), atomic + idempotent."""
    marker = out / ".complete"
    if marker.exists() and marker.read_text().strip() == f"{rev} bits={bits}":
        return
    if not tool or not Path(tool).exists():
        sys.exit(f"fetch: {out} needs unpacking; pass --bark-unpack <bench/runner bark-unpack binary>")
    tmp = out.with_name(out.name + ".tmp")
    shutil.rmtree(tmp, ignore_errors=True)
    shutil.rmtree(out, ignore_errors=True)
    log(f"bark-unpack {src.name}/model.bark -> {out.name} (bits={bits})")
    subprocess.run([str(tool), str(src / "model.bark"), str(tmp), "--bits", str(bits),
                    "--mlx-dir", str(src / "mlx")], check=True)
    (tmp / ".complete").write_text(f"{rev} bits={bits}\n")
    tmp.replace(out)


def fetch_models(models, specs, unpack_tool=None):
    """Each model folder gets .bench.json (engine, pad, tokenizer cache, size, model_dir) for
    bench.sh/score/chart. size_bytes = what Otis downloads (catalog) or the unpacked folder (candidates)."""
    MODELS.mkdir(parents=True, exist_ok=True)
    for m in models:
        s = dict(specs[m])
        dest = MODELS / m
        model_dir = dest
        if s["catalog"]:
            snapshot(s["repo"], s["revision"], dest, s["files"])
            # bytes Otis downloads for this model (its artifact file list)
            s["size_bytes"] = sum((dest / f).stat().st_size for f in s["files"])
            if s["tokenizer"]:
                s["tokenizer_cache"] = str(tokenizer_cache(s["tokenizer"]))
            if s.get("unpack"):
                u = s["unpack"]
                model_dir = dest / u["dir"]  # same subdirectory the app uses
                swift_unpack(unpack_tool, dest, model_dir, u["bits"], s["revision"])
                s["note"] = f"unpacked {visible_bytes(model_dir) / 1e6:.0f} MB"
        else:
            src = snapshot(s["repo"], s["revision"], MODELS / f"{s['family']}-src", s["files"])
            unpack(src, dest, s["bits"], s["revision"])
            s["size_bytes"] = visible_bytes(dest)
            s["note"] = f".bark {(src / 'model.bark').stat().st_size / 1e6:.0f} MB"
        s["model_dir"] = str(model_dir)
        write_atomic(dest / ".bench.json", json.dumps(s, indent=1).encode())
        log(f"{m}: ready")


def main():
    specs = catalog()
    specs.update({c: candidate(c) for c in CANDIDATES})
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--models", default="all",
                    help="comma list, 'all' (catalog + candidates), 'catalog' or 'candidates'; known: "
                    + ",".join(specs))
    ap.add_argument("--sets", default="librispeech,ami", help="librispeech,ami,long,local")
    ap.add_argument("--local", help="folder of *.wav + same-name *.txt (implies set 'local')")
    ap.add_argument("--list", action="store_true", help="print resolved model ids, one per line, and exit")
    ap.add_argument("--bark-unpack", help="bench/runner bark-unpack binary, for catalog models with an unpack step")
    a = ap.parse_args()
    models = resolve_models(a.models, specs)
    if a.list:
        print("\n".join(models))
        return
    sets = [s for s in a.sets.split(",") if s]
    if a.local and "local" not in sets:
        sets.append("local")
    fetch_sets(sets, a.local)
    fetch_models(models, specs, a.bark_unpack)


def resolve_models(arg, specs):
    groups = {"all": list(specs), "catalog": [k for k, v in specs.items() if v["catalog"]],
              "candidates": list(CANDIDATES)}
    models = []
    for m in (x for x in arg.split(",") if x):
        for x in groups.get(m, [m]):
            if x not in specs:
                sys.exit(f"fetch: unknown model {x}; known: {', '.join(specs)}")
            if x not in models:
                models.append(x)
    # score.py compares against the first model; Parakeet is what Otis suggests for most Macs.
    base = next((m for m in models if specs[m]["catalog"] and specs[m]["engine"] == "parakeet"), None)
    return ([base] + [m for m in models if m != base]) if base else models


if __name__ == "__main__":
    main()
