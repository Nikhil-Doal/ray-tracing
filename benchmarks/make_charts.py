"""Draw the README charts from the raw benchmark logs (dark theme).

Every number is read from the logs in benchmarks/raw/: CSV lines (median render times) and HEAT
lines (BVH tests per primary ray). The convergence chart also reads the saved GPU frames. Nothing
is typed in by hand, so the charts can't drift from the measurements.

Usage (from the repo root):
  python benchmarks/make_charts.py [FRAMES_DIR]
FRAMES_DIR holds the J2 renders (spp<N>/sponza_gpu.png); without it the convergence chart is
skipped. Writes benchmarks/charts/*.png. Needs numpy, Pillow and matplotlib.
"""
import pathlib
import sys

import matplotlib
import numpy as np

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.lines import Line2D
from matplotlib.ticker import FuncFormatter, LogLocator, NullFormatter

HERE = pathlib.Path(__file__).resolve().parent
RAW, OUT = HERE / "raw", HERE / "charts"
COLS = ("scene,path,size,spp,depth,primitives,runs,setup_med,setup_min,setup_max,"
        "render_med,render_min,render_max,msamples_per_s").split(",")
HEAT = ("scene,bvh,size,build_s,box_mean,box_median,box_p99,box_max,prim_mean,prim_median,"
        "prim_p99,prim_max,hit_rays").split(",")

# GitHub's dark page colour, and the dark steps of the validated reference palette
# (slot 1 blue, slot 2 orange; both pass lightness, chroma, CVD and 3:1 contrast on this surface).
BG, PANEL, GRID = "#0d1117", "#161b22", "#30363d"
TEXT, MUTED = "#e6edf3", "#9198a1"
FAST, SLOW = "#338ced", "#e76624"


def log_lines(log):
    return (RAW / f"{log}.txt").read_text(encoding="utf-8", errors="replace").splitlines()


def render_median(log, path):
    for line in log_lines(log):
        if line.startswith("CSV,"):
            row = dict(zip(COLS, line.split(",")[1:]))
            if row["path"] == path:
                return float(row["render_med"])
    raise KeyError((log, path))


def heat(log):
    for line in log_lines(log):
        if line.startswith("HEAT,"):
            return {k: (float(v) if k not in ("scene", "bvh", "size") else v)
                    for k, v in zip(HEAT, line.split(",")[1:])}
    raise KeyError(log)


def secs(v):
    return f"{v:.3g} s" if v < 10 else f"{v:.1f} s"


def count(v):
    return f"{v:.1f}"


def setup_axes(fig, ax):
    fig.patch.set_facecolor(BG)
    ax.set_facecolor(BG)
    for side in ("top", "right", "left"):
        ax.spines[side].set_visible(False)
    ax.spines["bottom"].set_color(GRID)
    ax.tick_params(colors=MUTED, labelsize=9, length=0)
    ax.xaxis.grid(True, which="major", color=GRID, linewidth=0.8, zorder=0)


def header(fig, title, subtitle):
    fig.text(0.012, 0.985, title, color=TEXT, fontsize=13.5, fontweight="bold", va="top")
    fig.text(0.012, 0.985 - 0.36 / fig.get_figheight(), subtitle, color=MUTED, fontsize=9.5, va="top")


def dumbbell(name, title, subtitle, rows, slow_label, fast_label, fmt, xlabel, ratio_word="faster"):
    """rows: (label, slow value, fast value). One log axis; the ratio is printed at the right."""
    n = len(rows)
    fig, ax = plt.subplots(figsize=(10, 0.72 * n + 1.75), dpi=160)
    setup_axes(fig, ax)
    ys = np.arange(n)[::-1]
    lo = min(r[2] for r in rows)
    hi = max(r[1] for r in rows)
    for y, (label, slow, fast) in zip(ys, rows):
        ax.plot([fast, slow], [y, y], color=GRID, linewidth=4, solid_capstyle="round", zorder=2)
        ax.scatter([slow], [y], s=120, color=SLOW, edgecolor=BG, linewidth=2, zorder=3)
        ax.scatter([fast], [y], s=120, color=FAST, edgecolor=BG, linewidth=2, zorder=3)
        ax.text(slow * 1.18, y, fmt(slow), va="center", ha="left", color=MUTED, fontsize=9.5)
        ax.text(fast / 1.18, y, fmt(fast), va="center", ha="right", color=MUTED, fontsize=9.5)
        ax.annotate(f"{slow / fast:.2f}x {ratio_word}", xy=(1.01, y), xycoords=("axes fraction", "data"),
                    va="center", ha="left", color=TEXT, fontsize=10.5, fontweight="bold")
    ax.set_xscale("log")
    ax.set_xlim(lo / 4, hi * 4)
    ax.set_ylim(-0.6, n - 0.4)
    ax.set_yticks(ys)
    ax.set_yticklabels([r[0] for r in rows], color=TEXT, fontsize=9.5)
    ax.xaxis.set_major_locator(LogLocator(base=10))
    ax.xaxis.set_minor_formatter(NullFormatter())
    ax.xaxis.set_major_formatter(FuncFormatter(lambda v, _: fmt(v).replace(".0 s", " s") if fmt is secs else f"{v:g}"))
    ax.set_xlabel(xlabel, color=MUTED, fontsize=9)
    handles = [Line2D([], [], marker="o", linestyle="", markersize=9, color=SLOW, label=slow_label),
               Line2D([], [], marker="o", linestyle="", markersize=9, color=FAST, label=fast_label)]
    leg = ax.legend(handles=handles, loc="lower left", bbox_to_anchor=(0, 1.0), ncol=2, frameon=False,
                    fontsize=9.5, handletextpad=0.3, columnspacing=1.4, borderaxespad=0.2)
    for t in leg.get_texts():
        t.set_color(TEXT)
    H = fig.get_figheight()
    fig.subplots_adjust(left=0.25, right=0.84, top=1 - 1.02 / H, bottom=0.62 / H)
    header(fig, title, subtitle)
    save(fig, name)
    print(name, "; ".join(f"{r[0].splitlines()[0]}: {r[1] / r[2]:.2f}x" for r in rows))


def convergence(frames):
    """RMSE of each frame against a 16384-spp reference, log-log, with a 1/sqrt(N) guide."""
    from PIL import Image

    def load(spp):
        return np.asarray(Image.open(frames / f"spp{spp}" / "sponza_gpu.png").convert("RGB"), dtype=np.float64)

    ref = load(16384)
    spp = np.array([1, 2, 4, 8, 16, 32, 64, 128, 256, 512, 1024])
    rmse = np.array([np.sqrt(((load(s) - ref) ** 2).mean()) for s in spp])
    # From 16 spp on: at lower counts the tone map compresses the large errors and flattens the curve.
    fit = spp >= 16
    slope = np.polyfit(np.log(spp[fit]), np.log(rmse[fit]), 1)[0]
    times = {s: render_median(f"G2-sponza-gpu-480x320-spp{s}", "gpu") for s in (1, 4, 16, 64, 256, 1024)}

    fig, ax = plt.subplots(figsize=(10, 5.0), dpi=160)
    setup_axes(fig, ax)
    ax.yaxis.grid(True, which="major", color=GRID, linewidth=0.8, zorder=0)
    guide = rmse[0] / np.sqrt(spp)
    ax.plot(spp, guide, color=MUTED, linewidth=1.2, linestyle=(0, (4, 4)), zorder=2)
    ax.text(spp[-1] * 1.15, guide[-1], "ideal 1/√N", color=MUTED, fontsize=9, va="center")
    ax.plot(spp, rmse, color=FAST, linewidth=2, zorder=3)
    ax.scatter(spp, rmse, s=60, color=FAST, edgecolor=BG, linewidth=2, zorder=4)
    for s, t in times.items():
        r = rmse[list(spp).index(s)]
        ax.annotate(secs(t), xy=(s, r), xytext=(0, 12), textcoords="offset points", ha="center",
                    color=TEXT, fontsize=8.5)
    ax.set_xscale("log", base=2)
    ax.set_yscale("log")
    ax.set_xticks(spp)
    ax.xaxis.set_major_formatter(FuncFormatter(lambda v, _: f"{int(v)}"))
    ax.yaxis.set_major_locator(matplotlib.ticker.FixedLocator([2, 3, 5, 10, 20, 30, 50]))
    ax.yaxis.set_major_formatter(FuncFormatter(lambda v, _: f"{v:g}"))
    ax.yaxis.set_minor_formatter(NullFormatter())
    ax.tick_params(axis="y", colors=MUTED)
    ax.spines["left"].set_visible(False)
    ax.set_xlim(0.75, 1024 * 2.2)
    ax.set_xlabel("samples per pixel", color=MUTED, fontsize=9)
    ax.set_ylabel("RMSE vs 16,384-spp reference (8-bit levels)", color=MUTED, fontsize=9)
    fig.subplots_adjust(left=0.09, right=0.97, top=0.80, bottom=0.13)
    header(fig, f"Monte Carlo convergence on Sponza: error falls as $N^{{{slope:.2f}}}$ (ideal $N^{{-0.5}}$)",
           "GPU, 480x320, depth 16. RMSE on the 8-bit PNGs; labels are render times (median after warm-up). 4x the samples, half the noise.")
    save(fig, "convergence")
    print("convergence slope (16-1024 spp):", round(slope, 3), "rmse:", dict(zip(spp.tolist(), rmse.round(2).tolist())))
    return slope, dict(zip(spp.tolist(), rmse.tolist()))


def save(fig, name):
    OUT.mkdir(exist_ok=True)
    fig.savefig(OUT / f"{name}.png", facecolor=BG)
    plt.close(fig)


def main():
    dumbbell(
        "sah_vs_old_bvh", "SAH BVH vs the v1.1.0 BVH: median render time",
        "Same backend, same settings, same harness. Log scale.",
        [
            ("Sponza · CPU, 20 threads\n720x480, 16 spp", render_median("A1-sponza-cpumt-old", "cpumt"), render_median("A1-sponza-cpumt-new", "cpumt")),
            ("Sponza · GPU\n1080x720, 200 spp", render_median("A2-sponza-gpu-full-old", "gpu"), render_median("A2-sponza-gpu-full-new", "gpu")),
            ("Bunny · CPU, 20 threads\n1080x720, 32 spp", render_median("A3-test-spp32-old", "cpumt"), render_median("A3-test-spp32-new", "cpumt")),
            ("Bunny · GPU\n1080x720, 32 spp", render_median("A3-test-spp32-old", "gpu"), render_median("A3-test-spp32-new", "gpu")),
        ],
        "v1.1.0 BVH (median split)", "SAH BVH", secs, "render time (log scale)")
    dumbbell(
        "gpu_vs_cpu", "GPU vs CPU: median render time",
        "RTX 3060 (end to end: upload + kernels + readback) vs i7-12700 (20 threads). Log scale.",
        [
            ("Sponza\n720x480, 64 spp", render_median("B1-sponza-720x480-spp64", "cpumt"), render_median("B1-sponza-720x480-spp64", "gpu")),
            ("Stanford Bunny\n1080x720, 100 spp", render_median("B2-test-full", "cpumt"), render_median("B2-test-full", "gpu")),
        ],
        "CPU, 20 threads", "GPU (CUDA)", secs, "render time (log scale)")
    dumbbell(
        "thread_scaling", "CPU multithreading: 1 thread vs 20 threads",
        "64x64 tiles handed out by an atomic counter. i7-12700: 8 P-cores (HT) + 4 E-cores. Log scale.",
        [
            ("Bunny · 360x240, 8 spp\n24 tiles", render_median("B3-test-threads-360x240-spp8", "cpu1"), render_median("B3-test-threads-360x240-spp8", "cpumt")),
            ("Bunny · 720x480, 8 spp\n96 tiles", render_median("B3-test-threads-720x480-spp8", "cpu1"), render_median("B3-test-threads-720x480-spp8", "cpumt")),
            ("Sponza · 720x480, 4 spp\n96 tiles", render_median("B4-sponza-threads-720x480-spp4", "cpu1"), render_median("B4-sponza-threads-720x480-spp4", "cpumt")),
        ],
        "1 thread", "20 threads", secs, "render time (log scale)")
    so, sn = heat("I1-heatmap-sponza-v110"), heat("I1-heatmap-sponza-sah")
    bo, bn = heat("I1-heatmap-test-v110"), heat("I1-heatmap-test-sah")
    spread = [heat(log)["box_mean"] for log in ("I1-heatmap-sponza-v110", "I1-heatmap-sponza-v110-build2", "I1-heatmap-sponza-v110-build3")]
    dumbbell(
        "bvh_work_per_ray", "Why SAH is faster: work per primary ray",
        f"One ray per pixel centre, 1080x720 (benchmark --heatmap). v1.1.0 splits on a random axis, so its tree varies: "
        f"3 Sponza builds gave {min(spread):.0f}-{max(spread):.0f} box tests.",
        [
            ("Sponza · box tests", so["box_mean"], sn["box_mean"]),
            ("Sponza · triangle tests", so["prim_mean"], sn["prim_mean"]),
            ("Bunny · box tests", bo["box_mean"], bn["box_mean"]),
            ("Bunny · triangle tests", bo["prim_mean"], bn["prim_mean"]),
        ],
        "v1.1.0 BVH (median split)", "SAH BVH", count, "tests per ray (log scale)", ratio_word="fewer")
    if len(sys.argv) > 1:
        convergence(pathlib.Path(sys.argv[1]))


if __name__ == "__main__":
    main()
