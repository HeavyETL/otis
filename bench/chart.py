# /// script
# requires-python = "==3.12.*"
# dependencies = [
#     "matplotlib==3.11.2",
#     "adjustText==1.4.0",
# ]
# ///
"""WER vs size frontier from score.py --json output.

  uv run bench/chart.py results.json out.png
x = bytes on disk of the model folder (log), y = unweighted mean WER of the
scored sets (LibriSpeech + AMI by default). Otis catalog vs candidates are
coloured; the Pareto frontier is outlined and stepped. Labels are placed by
adjustText so they do not overlap each other or the markers.
"""
import datetime
import json
import platform
import subprocess
import sys

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402
from adjustText import adjust_text  # noqa: E402
from matplotlib.lines import Line2D  # noqa: E402

MARK = {"parakeet": "o", "bark": "D", "clean": "s", "whisper": "^", "cohereTranscribe": "P"}
FAMNAME = {"parakeet": "Parakeet", "bark": "Bark 3.0", "clean": "Bark 3.0 Clean", "whisper": "Whisper",
           "cohereTranscribe": "Cohere Transcribe"}
OTIS_C, CAND_C = "#1f4e9c", "#e0712c"


def fmt_size(b):
    return f"{b / 1e9:.2f} GB" if b >= 1e9 else f"{b / 1e6:.0f} MB"


def main():
    src, png = sys.argv[1], sys.argv[2]
    res = json.load(open(src))
    sets = res["sets"]
    rows = [m for m in res["models"] if m["size_bytes"] and all(s in m["wer"] for s in sets)]
    if not rows:
        sys.exit("chart: no scored models with size metadata")
    for r in rows:
        r["avg"] = sum(r["wer"][s] for s in sets) / len(sets)

    front, best = [], float("inf")
    for r in sorted(rows, key=lambda r: (r["size_bytes"], r["avg"])):
        if r["avg"] < best:
            front.append(r)
            best = r["avg"]
    fk = {r["id"] for r in front}

    plt.rcParams.update({"font.size": 11})
    fig, ax = plt.subplots(figsize=(16, 9), dpi=100)
    ax.set_xscale("log")
    ax.step([r["size_bytes"] / 1e6 for r in front], [r["avg"] for r in front], where="post",
            color="#888", lw=1.6, ls="--", zorder=1)
    texts, xs, ys = [], [], []
    for r in rows:
        c = OTIS_C if r["catalog"] else CAND_C
        x, y = r["size_bytes"] / 1e6, r["avg"]
        # catalog markers larger and underneath so a coincident candidate stays visible
        ax.scatter(x, y, s=230 if r["catalog"] else 110, marker=MARK.get(r["family"], "o"), color=c,
                   edgecolor="black" if r["id"] in fk else c, linewidth=1.6, zorder=3 if r["catalog"] else 4)
        sub = fmt_size(r["size_bytes"]) + (f"  ({r['note']})" if r.get("note") else "")
        texts.append(ax.text(x, y, f"{r['label']} · {r['avg']:.2f}%\n{sub}", fontsize=10.5, color=c,
                             fontweight="bold" if r["catalog"] else "normal", ha="center", va="center", zorder=5,
                             bbox=dict(boxstyle="round,pad=0.2", fc="white", ec="none", alpha=.85)))
        xs.append(x)
        ys.append(y)

    ax.invert_yaxis()
    lo, hi = min(xs), max(xs)
    ax.set_xlim(lo / 1.8, hi * 2.8)
    ymin, ymax = min(ys), max(ys)
    span = max(ymax - ymin, 1.0)
    ax.set_ylim(ymax + span * 0.2, max(0, ymin - span * 0.25))
    ticks = [t for t in [50, 100, 200, 500, 1000, 2000, 5000, 10000] if lo / 1.8 <= t <= hi * 2.8]
    ax.set_xticks(ticks)
    ax.set_xticklabels([fmt_size(t * 1e6) for t in ticks])
    ax.minorticks_off()
    ax.grid(True, alpha=.3)
    ax.set_xlabel("Size on disk, log scale (catalog: pinned files Otis downloads; candidates: unpacked MLX folder)")
    ax.set_ylabel(f"WER % (mean of {' and '.join(sets)})  — better ↑")
    fig.suptitle("Otis catalog vs candidates: WER vs size", fontsize=18, fontweight="bold", y=.975)
    pads = sorted({(r["family"], r["pad_s"]) for r in rows if r["pad_s"]})
    ax.set_title("y = unweighted mean of corpus WER over the scored sets; bf16 compute via mlx-audio-swift; "
                 + ("lead pad " + ", ".join(f"{FAMNAME.get(f, f)} {p:g} s" for f, p in pads) + ", others 0 s"
                    if pads else "no lead pad"), fontsize=11.5, color="#444")
    fams = list(dict.fromkeys(r["family"] for r in rows))
    h = [Line2D([], [], marker=MARK.get(k, "o"), ls="", color="#555", ms=10, label=FAMNAME.get(k, k)) for k in fams]
    h += [Line2D([], [], marker="o", ls="", color=OTIS_C, ms=10, label="in Otis catalog"),
          Line2D([], [], marker="o", ls="", color=CAND_C, ms=10, label="candidate (not in Otis)"),
          Line2D([], [], marker="o", ls="", mfc="white", mec="black", mew=1.6, ms=10, label="on frontier"),
          Line2D([], [], color="#888", ls="--", lw=1.6, label="Pareto frontier")]
    ax.legend(handles=h, loc="lower right", fontsize=10, framealpha=.95, ncol=2)
    chip = subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"], capture_output=True, text=True).stdout.strip()
    mem = int(subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True, text=True).stdout) / 2**30
    fig.text(.01, .012, "Data: hf-audio/esb-datasets-test-only-sorted. Normalizer: Whisper EnglishTextNormalizer + "
             f"jiwer corpus WER.  Machine: {chip}, {mem:.0f} GB, macOS {platform.mac_ver()[0]}.  "
             f"Rendered {datetime.date.today().isoformat()}.", fontsize=9, color="#555")
    fig.tight_layout(rect=(0, .03, 1, .97))
    adjust_text(texts, x=xs, y=ys, ax=ax, expand=(1.25, 1.6), force_text=(0.4, 0.8), force_static=(0.5, 1.0),
                arrowprops=dict(arrowstyle="-", color="#999", lw=.8), min_arrow_len=8, ensure_inside_axes=True)
    fig.savefig(png, dpi=100)
    print(f"wrote {png}")


if __name__ == "__main__":
    main()
