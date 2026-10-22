# /// script
# requires-python = "==3.12.*"
# dependencies = [
#     "jiwer==4.0.0",
#     "whisper-normalizer==0.1.15",
#     "numpy==2.5.4",
# ]
# ///
"""Score otis-bench JSONL runs: corpus WER per set (Whisper English normalizer),
bootstrap 95% CI over clips, and paired-bootstrap delta vs a baseline model.

  uv run bench/score.py --manifest bench/.cache/data/manifest.json \
      --baseline parakeet parakeet=run/parakeet.jsonl bark-4bit=run/bark-4bit.jsonl
Prints Markdown to stdout.
"""
import argparse
import json
import warnings

import numpy as np

warnings.filterwarnings("ignore")
import jiwer  # noqa: E402
from whisper_normalizer.english import EnglishTextNormalizer  # noqa: E402

N = EnglishTextNormalizer()
B = 10_000
SEED = 0


def load(path):
    rows = [json.loads(line) for line in open(path)]
    head = next(r for r in rows if r["event"] == "load")
    return head, {r["id"]: r for r in rows if r["event"] == "clip"}


def clip_errors(ref, hyp):
    """(errors, ref words) for one clip after normalization; None if ref normalizes to empty."""
    r, h = N(ref), N(hyp)
    if not r.strip():
        return None
    o = jiwer.process_words(r, h)
    return o.substitutions + o.deletions + o.insertions, o.substitutions + o.deletions + o.hits


def ci(x):
    return np.percentile(x, 2.5), np.percentile(x, 97.5)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--baseline")
    ap.add_argument("--models-dir", help="bench/.cache/models (reads <name>/.bench.json metadata)")
    ap.add_argument("--json", help="write per-model summary JSON here (input for chart.py)")
    ap.add_argument("runs", nargs="+", help="name=path.jsonl")
    a = ap.parse_args()
    man = json.load(open(a.manifest))
    runs, failed = {}, {}
    for spec in a.runs:
        name, path = spec.split("=", 1)
        try:
            rows = [json.loads(line) for line in open(path)]
        except FileNotFoundError:
            failed[name] = "no results file"
            continue
        err = next((r["error"] for r in rows if r["event"] == "load_error"), None)
        n = sum(r["event"] == "clip" for r in rows)
        if err or n != len(man):
            failed[name] = err or f"only {n}/{len(man)} clips"
            continue
        runs[name] = load(path)
    base = a.baseline if a.baseline in runs else None
    sets = list(dict.fromkeys(e["set"] for e in man))
    scored = [s for s in sets if any(e["reference"] for e in man if e["set"] == s)]
    rng = np.random.default_rng(SEED)
    summary = {}
    for name, (head, rows) in runs.items():
        meta = {}
        if a.models_dir:
            try:
                meta = json.load(open(f"{a.models_dir}/{name}/.bench.json"))
            except FileNotFoundError:
                pass
        cl = list(rows.values())
        summary[name] = {
            "id": name, "label": meta.get("label", name), "catalog": meta.get("catalog"),
            "engine": meta.get("engine"), "family": meta.get("family", meta.get("engine")),
            "size_bytes": meta.get("size_bytes"), "bark_bytes": meta.get("bark_bytes"),
            "pad_s": head.get("pad_s"), "wer": {}, "ci": {},
            "p50_ms": sorted(c["latency_s"] * 1000 for c in cl)[len(cl) // 2],
            "peak_mlx_gb": max([head["mlx_peak_gb"]] + [c["mlx_peak_gb"] for c in cl]),
            "max_rss_gb": max(c["rss_gb"] for c in cl),
        }

    print(f"WER % (corpus, Whisper EnglishTextNormalizer, jiwer); 95% CI = {B} bootstrap resamples over clips"
          + (f"; Δ = model − {base}, paired bootstrap" if base else "") + ".\n")
    hdr = "| model | set | n | WER | 95% CI |" + (" Δ vs base | Δ 95% CI |" if base else "")
    print(hdr)
    print("|" + "---|" * (hdr.count("|") - 1))
    for s in scored:
        clips = [e for e in man if e["set"] == s and e["reference"]]
        # per clip errors/ref words per model; drop clips any model lacks or with empty normalized ref
        per = {}
        for name, (_, rows) in runs.items():
            per[name] = [clip_errors(e["reference"], rows[e["id"]]["text"]) if e["id"] in rows else None
                         for e in clips]
        keep = [i for i in range(len(clips)) if all(per[n][i] is not None for n in runs)]
        idx = rng.integers(0, len(keep), size=(B, len(keep)))
        boot = {}
        for name in runs:
            err = np.array([per[name][i][0] for i in keep], float)
            ref = np.array([per[name][i][1] for i in keep], float)
            wer = err.sum() / ref.sum() * 100
            boot[name] = (wer, err[idx].sum(1) / ref[idx].sum(1) * 100)
        for name in runs:
            wer, bw = boot[name]
            lo, hi = ci(bw)
            summary[name]["wer"][s] = wer
            summary[name]["ci"][s] = [lo, hi]
            line = f"| {name} | {s} | {len(keep)} | {wer:.2f} | {lo:.2f}–{hi:.2f} |"
            if base:
                if name == base:
                    line += " — | — |"
                else:
                    d = boot[name][1] - boot[base][1]
                    dl, dh = ci(d)
                    sig = "" if dl <= 0 <= dh else " *"
                    line += f" {wer - boot[base][0]:+.2f}{sig} | {dl:+.2f}–{dh:+.2f} |"
            print(line)
    if base:
        print("\n`*` = 95% CI of the paired delta excludes 0.")
    for name, why in failed.items():
        print(f"\nFAILED: {name}: {why}")
    if a.json:
        json.dump({"sets": scored, "baseline": base, "models": list(summary.values()),
                   "failed": failed}, open(a.json, "w"), indent=1)

    print("\n| model | set | load s | prime s | lat p50 ms | lat p90 ms | lat max ms | RTFx "
          "| load MLX peak GB | max clip MLX peak GB | max RSS GB | max footprint GB |")
    print("|---|---|---|---|---|---|---|---|---|---|---|---|")
    for name, (head, rows) in runs.items():
        for s in sets:
            cl = [rows[e["id"]] for e in man if e["set"] == s and e["id"] in rows]
            if not cl:
                continue
            lat = sorted(c["latency_s"] * 1000 for c in cl)
            rtf = sum(c["audio_s"] for c in cl) / sum(c["latency_s"] for c in cl)
            print(f"| {name} | {s} | {head['load_s']:.2f} | {head['prime_s']:.2f} | {lat[len(lat) // 2]:.0f} | "
                  f"{lat[int(len(lat) * .9)]:.0f} | {lat[-1]:.0f} | {rtf:.0f} | {head['mlx_peak_gb']:.2f} | "
                  f"{max(c['mlx_peak_gb'] for c in cl):.2f} | {max(c['rss_gb'] for c in cl):.2f} | "
                  f"{max(c['footprint_peak_gb'] for c in cl):.2f} |")


if __name__ == "__main__":
    main()
