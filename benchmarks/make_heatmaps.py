"""Colour the BVH traversal heatmaps written by `benchmark <scene> --heatmap DIR`.

Each PFM holds, per pixel, how many bounding-box tests one primary ray through the pixel centre
needed. The v1.1.0 harness build (median-split BVHNode) writes <scene>_v110_boxes.pfm and the
current build (SAH BVH) writes <scene>_sah_boxes.pfm. Pairs share one logarithmic colour scale,
so equal colours mean equal work.

Usage (from the repo root):
  python benchmarks/make_heatmaps.py PFM_DIR
Writes benchmarks/figures/bvh_heatmap_<scene>.png. Needs numpy and matplotlib.
"""
import pathlib
import sys

import matplotlib
import numpy as np

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.colors import LogNorm

OUT = pathlib.Path(__file__).resolve().parent / "figures"
BG, TEXT, MUTED = "#0d1117", "#e6edf3", "#9198a1"


def read_pfm(path):
    with open(path, "rb") as f:
        assert f.readline().strip() == b"Pf", "expected a grayscale PFM"
        w, h = map(int, f.readline().split())
        scale = float(f.readline())
        data = np.fromfile(f, dtype="<f4" if scale < 0 else ">f4", count=w * h)
    return np.flipud(data.reshape(h, w))  # PFM rows run bottom to top


def panel(ax, img, norm, title, sub):
    im = ax.imshow(img, cmap="inferno", norm=norm, interpolation="nearest")
    ax.set_title(title, color=TEXT, fontsize=12, fontweight="bold", loc="left", pad=22)
    ax.text(0, 1.015, sub, transform=ax.transAxes, color=MUTED, fontsize=9.5, va="bottom")
    ax.set_xticks([])
    ax.set_yticks([])
    for s in ax.spines.values():
        s.set_visible(False)
    return im


def stats(img):
    return f"mean {img.mean():.1f} box tests per ray   ·   99th percentile {np.percentile(img, 99):.0f}"


def floor_of(*imgs):
    """Bottom of the colour scale: just under the cheapest 0.5 % of rays, so the range is used."""
    return max(1.0, 0.8 * min(np.percentile(i, 0.5) for i in imgs))


def colorbar(fig, im, axes):
    cb = fig.colorbar(im, ax=axes, fraction=0.03, pad=0.01, shrink=0.92)
    cb.set_label("bounding-box tests per primary ray (log scale)", color=MUTED, fontsize=9)
    lo, hi = im.norm.vmin, im.norm.vmax
    ticks = [t for t in (5, 10, 20, 50, 100, 200, 500, 1000, 2000) if lo <= t <= hi]
    cb.set_ticks(ticks)
    cb.set_ticklabels([str(t) for t in ticks])
    cb.ax.minorticks_off()
    cb.ax.tick_params(colors=MUTED, labelsize=8)
    cb.outline.set_visible(False)


def pair(src, scene, label):
    old = read_pfm(src / f"{scene}_v110_boxes.pfm")
    new = read_pfm(src / f"{scene}_sah_boxes.pfm")
    norm = LogNorm(vmin=floor_of(old, new), vmax=max(old.max(), new.max()))
    h, w = old.shape
    fig, axes = plt.subplots(1, 2, figsize=(14, 14 * h / (2 * w) + 1.0), dpi=150, layout="constrained")
    fig.patch.set_facecolor(BG)
    panel(axes[0], old, norm, "v1.1.0 BVH  ·  median split, random axis", stats(old))
    im = panel(axes[1], new, norm, "SAH BVH  ·  16-bin surface area heuristic", stats(new))
    colorbar(fig, im, axes)
    fig.suptitle(f"{label}: BVH work per primary ray ({old.mean() / new.mean():.1f}x fewer box tests with SAH)",
                 color=TEXT, fontsize=14, fontweight="bold", x=0.01, ha="left")
    save(fig, scene)
    print(f"{scene}: v110 mean {old.mean():.1f}, sah mean {new.mean():.1f}, ratio {old.mean() / new.mean():.2f}")


def single(src, scene, label):
    img = read_pfm(src / f"{scene}_sah_boxes.pfm")
    h, w = img.shape
    fig, ax = plt.subplots(figsize=(10, 10 * h / w + 0.9), dpi=150, layout="constrained")
    fig.patch.set_facecolor(BG)
    im = panel(ax, img, LogNorm(vmin=floor_of(img), vmax=img.max()), f"{label}  ·  SAH BVH", stats(img))
    colorbar(fig, im, ax)
    save(fig, scene)
    print(f"{scene}: sah mean {img.mean():.1f}")


def save(fig, scene):
    OUT.mkdir(exist_ok=True)
    fig.savefig(OUT / f"bvh_heatmap_{scene}.png", facecolor=BG, bbox_inches="tight", pad_inches=0.25)
    plt.close(fig)


if __name__ == "__main__":
    src = pathlib.Path(sys.argv[1])
    pair(src, "sponza", "Sponza (66,450 triangles)")
    pair(src, "test", "Stanford Bunny (4,970 triangles)")
    if (src / "san_miguel_sah_boxes.pfm").exists():
        single(src, "san_miguel", "San Miguel (9,980,699 triangles)")
