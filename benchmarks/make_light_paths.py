"""Draw real light paths, traced by the CPU integrator, over a render of the same camera view.

  benchmark sponza --size 1920x1280 --trace-paths DIR     -> DIR/sponza_camera.csv, DIR/sponza_paths.csv
  benchmark sponza --size 1920x1280 --spp 1024 --paths gpu --save-dir BG   -> BG/sponza_gpu.png

The CSV holds every hit, shadow ray and escape of about 11,000 paths, plus which stretches of each
segment the camera can see. This script picks paths that stay in view, projects them with the
scene camera, and draws them: hidden stretches dotted, visible ones solid.

Usage (from the repo root):
  python benchmarks/make_light_paths.py DIR BG/sponza_gpu.png            # rank candidates, draw the best
  python benchmarks/make_light_paths.py DIR BG/sponza_gpu.png --id N     # draw path N
  python benchmarks/make_light_paths.py DIR BG/sponza_gpu.png --preview OUT --top 12
The chosen path's rows are saved next to the figure, so it can be redrawn without DIR:
  python benchmarks/make_light_paths.py benchmarks/figures/light_path_sponza.csv BG/sponza_gpu.png
Needs numpy, matplotlib and Pillow.
"""
import argparse
import csv
import pathlib

import matplotlib
import numpy as np
from PIL import Image, ImageEnhance

matplotlib.use("Agg")
import matplotlib.patheffects as pe  # noqa: E402
import matplotlib.pyplot as plt  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT_PNG = ROOT / "benchmarks/figures/light_path_sponza.jpg"
OUT_CSV = ROOT / "benchmarks/figures/light_path_sponza.csv"
FIELDS = ["id", "px", "py", "kind", "k", "light", "x", "y", "z", "ax", "ay", "az", "status", "vis"]

BOUNCE = "#7cc8ff"
LIGHT = {0: "#ffc94d", 1: "#c3b1ff"}  # sun, fill light (scene order)
BLOCKED = "#ff6b5e"


# ---- data --------------------------------------------------------------------------------------
class Camera:
    def __init__(self, row, img_w, img_h):
        f = {k: float(v) for k, v in row.items()}
        self.o = np.array([f["ox"], f["oy"], f["oz"]])
        ll = np.array([f["llx"], f["lly"], f["llz"]])
        self.m = np.linalg.inv(np.column_stack([[f["hx"], f["hy"], f["hz"]], [f["vx"], f["vy"], f["vz"]], ll - self.o]))
        self.w, self.h = img_w, img_h

    def project(self, p):
        """Pixel coordinates (x right, y down) of world points; NaN behind the camera."""
        a, b, c = self.m @ (np.atleast_2d(p) - self.o).T
        with np.errstate(divide="ignore", invalid="ignore"):
            x, y = a / c * self.w, (1.0 - b / c) * self.h
        bad = c <= 1e-3
        x[bad] = np.nan
        y[bad] = np.nan
        return np.column_stack([x, y])


def load(trace):
    trace = pathlib.Path(trace)
    if trace.suffix == ".csv":  # a saved figure path: camera row first, then the path rows
        rows = list(csv.DictReader(open(trace, newline="")))
        cam = {k[4:]: v for k, v in rows[0].items() if k.startswith("cam_") and v}
        return cam, rows[1:]
    cam = next(csv.DictReader(open(trace / "sponza_camera.csv", newline="")))
    return cam, list(csv.DictReader(open(trace / "sponza_paths.csv", newline="")))


def group(rows):
    paths = {}
    for r in rows:
        paths.setdefault(int(r["id"]), []).append(r)
    return paths


def point(r):
    return np.array([float(r["x"]), float(r["y"]), float(r["z"])])


def segments(path, eye):
    """(kind, light, start, end, status, vis) for everything drawn, in path order."""
    out, prev, cur = [], eye, None
    for r in path:
        if r["kind"] == "hit":
            cur = point(r)
            out.append(("bounce" if out else "camera", -1, prev, cur, r["status"], r["vis"]))
            prev = cur
        elif r["kind"] == "shadow" and r["status"] != "away":
            out.append(("shadow", int(r["light"]), cur, point(r), r["status"], r["vis"]))
        elif r["kind"] == "escape":
            out.append(("escape", -1, prev, point(r), "sky", r["vis"]))
    return out


# ---- choosing a path ------------------------------------------------------------------------
def score(path, cam, eye):
    """None if the path can't be drawn clearly, else a number (higher is better)."""
    hits = [r for r in path if r["kind"] == "hit"]
    if not 3 <= len(hits) <= 4 or path[-1]["kind"] != "escape":
        return None
    W, H = cam.w, cam.h
    verts = cam.project(np.array([point(r) for r in hits]))
    if np.isnan(verts).any():
        return None
    m = 0.06
    if (verts[:, 0] < m * W).any() or (verts[:, 0] > (1 - m) * W).any() or (verts[:, 1] < m * H).any() or (verts[:, 1] > (1 - m) * H).any():
        return None
    if any(r["vis"][-1] != "1" for r in hits[1:]):  # every vertex must be in view
        return None
    d = np.linalg.norm(verts[:, None] - verts[None], axis=2) + np.eye(len(verts)) * 1e9
    if d.min() < 0.07 * W:
        return None
    sun = {int(r["k"]): r["status"] for r in path if r["kind"] == "shadow" and r["light"] == "0"}
    if sun.get(0) != "blocked" or "lit" not in [sun.get(k) for k in range(1, len(hits))]:
        return None  # the story: first hit in shade, a later hit in sunlight
    seg_len, vis_frac = [], []
    for kind, _, a, b, _, vis in segments(path, eye):
        if kind != "bounce":
            continue
        pa, pb = cam.project(np.array([a, b]))
        seg_len.append(np.hypot(*(pb - pa)) / W)
        vis_frac.append(vis.count("1") / len(vis))
    if min(seg_len) < 0.08 or max(seg_len) > 0.7 or min(vis_frac) < 0.6:
        return None
    esc = [s for s in segments(path, eye) if s[0] == "escape"][0]
    if esc[5][:16].count("1") < 10:
        return None
    return sum(seg_len) * min(vis_frac) + 0.3 * min(seg_len)


# ---- drawing --------------------------------------------------------------------------------
def runs(vis):
    """[(start, end, visible)] index runs of the visibility mask."""
    out, s = [], 0
    for i in range(1, len(vis) + 1):
        if i == len(vis) or vis[i] != vis[s]:
            out.append((s, i, vis[s] == "1"))
            s = i
    return out


def glow_line(ax, xy, color, width, alpha=1.0, dashed=False, z=5):
    ls = (0, (5, 4)) if dashed else "-"
    for w, a in ((width * 6, 0.07), (width * 3.2, 0.16), (width * 1.8, 0.35)):
        ax.plot(xy[:, 0], xy[:, 1], color=color, lw=w, alpha=a * alpha, solid_capstyle="round", ls=ls, zorder=z)
    ax.plot(xy[:, 0], xy[:, 1], color=color, lw=width, alpha=alpha, solid_capstyle="round", ls=ls, zorder=z + 1)
    ax.plot(xy[:, 0], xy[:, 1], color="white", lw=width * 0.35, alpha=0.75 * alpha, solid_capstyle="round", ls=ls, zorder=z + 2)


def draw_segment(ax, cam, a, b, vis, color, width, dashed=False, fade_end=False):
    n = len(vis) if vis else 48
    t = (np.arange(n + 1)) / n
    pts = cam.project(a[None] + (b - a)[None] * t[:, None])
    for s, e, seen in runs(vis or "1" * n):
        xy = pts[s:e + 1]
        xy = xy[~np.isnan(xy).any(axis=1)]
        if len(xy) < 2:
            continue
        if seen:
            if fade_end:  # rays that leave the scene fade out instead of stopping dead
                k = len(xy)
                for i in range(k - 1):
                    glow_line(ax, xy[i:i + 2], color, width, alpha=max(0.0, 1 - i / k) ** 1.4, dashed=dashed)
            else:
                glow_line(ax, xy, color, width, dashed=dashed)
        else:
            ax.plot(xy[:, 0], xy[:, 1], color=color, lw=width * 0.7, alpha=0.55, ls=(0, (1, 3)), zorder=4,
                    solid_capstyle="round")


def draw(cam, path, eye, bg, out, legend=True):
    W, H = cam.w, cam.h
    img = Image.open(bg).convert("RGB").resize((W, H), Image.LANCZOS)
    img = ImageEnhance.Color(img).enhance(0.75)
    arr = np.asarray(img).astype(np.float32) / 255.0
    yy, xx = np.mgrid[0:H, 0:W]
    vign = 1.0 - 0.35 * (((xx - W / 2) / (W / 2)) ** 2 + ((yy - H / 2) / (H / 2)) ** 2) / 2
    arr = arr * 0.74 * vign[..., None]

    dpi = 100
    strip = int(H * 0.13) if legend else 0  # legend band below the image
    fig = plt.figure(figsize=(W / dpi, (H + strip) / dpi), dpi=dpi, facecolor="#0d1117")
    ax = fig.add_axes([0, strip / (H + strip), 1, H / (H + strip)])
    ax.imshow(arr, extent=(0, W, H, 0), interpolation="lanczos")
    ax.set_xlim(0, W)
    ax.set_ylim(H, 0)
    ax.axis("off")

    lw = W / 640
    segs = segments(path, eye)
    for kind, light, a, b, status, vis in segs:
        if kind == "shadow":
            if status == "lit":
                draw_segment(ax, cam, a, b, vis, LIGHT[light], lw * (1.0 if light == 0 else 0.75), fade_end=True)
            else:  # dashed in the light's colour, ending at a red cross where it is blocked
                draw_segment(ax, cam, a, b, vis, LIGHT[light], lw * 0.75, dashed=True)
                x, y = cam.project(b[None])[0]
                seen = vis[-1] == "1"  # a blocker the camera can't see gets a faint cross
                ax.plot([x], [y], marker="x", ms=lw * (7 if seen else 5), mew=lw * (1.3 if seen else 0.9),
                        color=BLOCKED, alpha=1.0 if seen else 0.45, zorder=9,
                        path_effects=[pe.withStroke(linewidth=lw * 3, foreground="#000000aa")] if seen else [])
        elif kind == "bounce":
            draw_segment(ax, cam, a, b, vis, BOUNCE, lw * 1.25)
        elif kind == "escape":
            draw_segment(ax, cam, a, b, vis, BOUNCE, lw * 1.25, fade_end=True)  # a bounce that hits nothing

    hits = [point(r) for r in path if r["kind"] == "hit"]
    for k, p in enumerate(hits):
        x, y = cam.project(p[None])[0]
        if k == 0:  # the camera ray arrives head-on: mark the pixel with rings
            for r_, a_ in ((lw * 16, 0.25), (lw * 11, 0.5)):
                ax.add_patch(plt.Circle((x, y), r_, fill=False, ec="white", lw=lw * 0.6, alpha=a_, zorder=10))
        ax.add_patch(plt.Circle((x, y), lw * 6.5, fc="#0d1117", ec="white", lw=lw * 0.9, zorder=11))
        ax.text(x, y + lw * 0.3, str(k + 1), color="white", ha="center", va="center", fontsize=lw * 6.5,
                fontweight="bold", family="Segoe UI", zorder=12)
    if legend:
        add_legend(fig, lw, strip / (H + strip))
    fig.savefig(out, dpi=dpi, facecolor=fig.get_facecolor(), pil_kwargs={"quality": 93} if str(out).endswith(".jpg") else {})
    plt.close(fig)


def add_legend(fig, lw, band):
    from matplotlib.lines import Line2D
    def line(color, ls="-", marker=None, mec=None):
        return Line2D([], [], color=color, lw=lw * 1.6, ls=ls, marker=marker, ms=lw * 5, mew=lw * 1.1,
                      mec=mec or color, path_effects=[pe.withStroke(linewidth=lw * 4, foreground=color + "40")])
    handles = [  # matplotlib fills legend columns top to bottom
        line(BOUNCE),
        Line2D([], [], ls="none", marker="o", ms=lw * 6, mfc="#0d1117", mec="white", mew=lw * 0.8),
        line(LIGHT[0]),
        line(LIGHT[1]),
        line("#9aa4b1", (0, (3, 2)), "x", BLOCKED),
        line("#9aa4b1", (0, (0.6, 2))),
    ]
    labels = ["bounce ray (sampled by the material)", "surface hit, in path order", "shadow ray to the sun",
              "shadow ray to the fill light", "shadow ray, blocked", "hidden behind geometry"]
    size = lw * 6.6
    fig.legend(handles, labels, loc="center", bbox_to_anchor=(0.5, band / 2), ncol=3, frameon=False,
               labelcolor="#e6edf3", handlelength=2.4, columnspacing=2.4, labelspacing=0.7,
               prop={"family": "Segoe UI", "size": size})


def save_path(cam_row, path, out):
    cols = FIELDS + ["cam_" + k for k in cam_row]
    with open(out, "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=cols)
        w.writeheader()
        w.writerow({"cam_" + k: v for k, v in cam_row.items()})
        for r in path:
            w.writerow({k: r[k] for k in FIELDS})


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("trace")
    ap.add_argument("background")
    ap.add_argument("--id", type=int)
    ap.add_argument("--top", type=int, default=12)
    ap.add_argument("--preview")
    args = ap.parse_args()

    cam_row, rows = load(args.trace)
    W, H = Image.open(args.background).size
    cam = Camera(cam_row, W, H)
    eye = cam.o
    paths = group(rows)

    if args.id is not None:
        chosen = [args.id]
    else:
        ranked = sorted(((s, i) for i, p in paths.items() if (s := score(p, cam, eye)) is not None), reverse=True)
        print(f"{len(ranked)} of {len(paths)} paths qualify")
        for s, i in ranked[: args.top]:
            p = paths[i]
            print(f"  id {i:5d}  score {s:.3f}  pixel ({p[0]['px']},{p[0]['py']})  hits {sum(r['kind'] == 'hit' for r in p)}")
        chosen = [i for _, i in ranked[: args.top]] if args.preview else [ranked[0][1]]

    if args.preview:
        prev = pathlib.Path(args.preview)
        prev.mkdir(parents=True, exist_ok=True)
        small = Camera(cam_row, W // 2, H // 2)
        for i in chosen:
            draw(small, paths[i], eye, args.background, prev / f"path_{i}.jpg", legend=False)
        print("previews in", prev)
        return
    draw(cam, paths[chosen[0]], eye, args.background, OUT_PNG)
    if pathlib.Path(args.trace).suffix != ".csv":
        save_path(cam_row, paths[chosen[0]], OUT_CSV)
    print("wrote", OUT_PNG.relative_to(ROOT), "for path", chosen[0])


if __name__ == "__main__":
    main()
