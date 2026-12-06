"""Explanatory figure for the README (dark theme).

  bvh_boxes_sponza.png - the real node boxes of the v1.1.0 BVH and the SAH BVH over Sponza, from
                         the node dumps that `benchmark sponza --heatmap DIR` writes
                         (<scene>_<bvh>_nodes.csv: depth, primitives, box min xyz, box max xyz)

Usage (from the repo root):  python benchmarks/make_diagrams.py HEATMAP_DIR
Writes benchmarks/figures/. Needs numpy and matplotlib.
"""
import pathlib
import sys

import matplotlib
import numpy as np

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.collections import PolyCollection

HERE = pathlib.Path(__file__).resolve().parent
ROOT, OUT = HERE.parent, HERE / "figures"
BG, PANEL, GRID = "#0d1117", "#161b22", "#30363d"
TEXT, MUTED = "#e6edf3", "#9198a1"
BLUE, ORANGE = "#338ced", "#e76624"
FILL_ALPHA, LINE_W = 0.05, 0.45


def save(fig, name):
    OUT.mkdir(exist_ok=True)
    fig.savefig(OUT / f"{name}.png", facecolor=BG)
    plt.close(fig)


# ------------------------------------------------------------------------------------------------
# Real BVH node boxes, v1.1.0 vs SAH
# ------------------------------------------------------------------------------------------------
def load_nodes(path):
    return np.loadtxt(path, delimiter=",", skiprows=1)  # depth, prims, minx, miny, minz, maxx, maxy, maxz


def half_area(n):
    d = np.maximum(n[:, 5:8] - n[:, 2:5], 0)
    return d[:, 0] * d[:, 1] + d[:, 1] * d[:, 2] + d[:, 2] * d[:, 0]


def bvh_boxes(src, scene="sponza", depth=11, axes=(0, 1)):
    """Boxes of every node at one depth, projected onto two axes (x = 0, y = 1, z = 2)."""
    trees = {"v110": load_nodes(src / f"{scene}_v110_nodes.csv"), "sah": load_nodes(src / f"{scene}_sah_nodes.csv")}
    ax0, ax1 = axes
    root = trees["sah"][trees["sah"][:, 0] == 0][0]
    lo, hi = root[2:5], root[5:8]
    pad = 0.03 * (hi - lo)
    fig, panels = plt.subplots(1, 2, figsize=(14, 14 / 2 * (hi[ax1] - lo[ax1]) / (hi[ax0] - lo[ax0]) + 1.7), dpi=150)
    fig.patch.set_facecolor(BG)
    titles = {"v110": ("v1.1.0 BVH", "median split on a random axis"), "sah": ("SAH BVH", "cheapest of 15 binned planes per axis")}
    colors = {"v110": ORANGE, "sah": BLUE}
    stats = {}
    for ax, key in zip(panels, ("v110", "sah")):
        nodes = trees[key]
        level = nodes[nodes[:, 0] == depth]
        a_root = half_area(nodes[nodes[:, 0] == 0])[0]
        # Geometric probability, as in the SAH: a random ray that hits the root hits a box with
        # probability A(box) / A(root), so the summed area of one level ~ box tests at that level.
        stats[key] = (len(nodes), level.shape[0], half_area(level).sum() / a_root)
        quads = [[(b[2 + ax0], b[2 + ax1]), (b[5 + ax0], b[2 + ax1]), (b[5 + ax0], b[5 + ax1]), (b[2 + ax0], b[5 + ax1])] for b in level]
        ax.add_collection(PolyCollection(quads, facecolors=colors[key], edgecolors=colors[key], alpha=FILL_ALPHA, linewidths=0))
        ax.add_collection(PolyCollection(quads, facecolors="none", edgecolors=colors[key], alpha=0.85, linewidths=LINE_W))
        ax.set_xlim(lo[ax0] - pad[ax0], hi[ax0] + pad[ax0])
        ax.set_ylim(lo[ax1] - pad[ax1], hi[ax1] + pad[ax1])
        ax.set_aspect("equal")
        ax.set_facecolor(BG)
        ax.set_xticks([])
        ax.set_yticks([])
        for s in ax.spines.values():
            s.set_color(GRID)
        t, sub = titles[key]
        ax.set_title(f"{t}  ·  {sub}", color=TEXT, fontsize=12, fontweight="bold", loc="left", pad=24)
        ax.text(0, 1.015, f"{level.shape[0]} boxes at depth {depth}; their summed surface area = "
                          f"{stats[key][2]:.1f}x the root's", transform=ax.transAxes, color=MUTED, fontsize=9.5, va="bottom")
    names = "xyz"
    fig.text(0.01, 0.975, f"The real trees over Sponza: every node box at depth {depth}, seen along the "
                          f"{names[3 - ax0 - ax1]} axis", color=TEXT, fontsize=14, fontweight="bold", va="top")
    fig.text(0.01, 0.975 - 0.42 / fig.get_figheight(),
             "A ray that hits the root box hits a child box with probability A(child) / A(root), so a level's summed area ≈ how many of its boxes a ray must test. The median split "
             "cuts through geometry and smears boxes across the atrium; the SAH wraps them around the columns and arches.",
             color=MUTED, fontsize=9.5, va="top")
    fig.subplots_adjust(left=0.01, right=0.99, top=1 - 1.25 / fig.get_figheight(), bottom=0.02, wspace=0.04)
    save(fig, f"bvh_boxes_{scene}")
    print(f"bvh_boxes_{scene}: depth {depth}; v110 nodes {stats['v110'][0]}, area ratio {stats['v110'][2]:.2f}; "
          f"sah nodes {stats['sah'][0]}, area ratio {stats['sah'][2]:.2f}")


if __name__ == "__main__":
    bvh_boxes(pathlib.Path(sys.argv[1]))
