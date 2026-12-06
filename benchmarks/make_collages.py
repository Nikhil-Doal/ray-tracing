"""Compose the README image grids from GPU frames saved by `benchmark --save-dir`.

  assets/renders/sponza_spp_convergence.png  1, 4, 16, 64, 256, 1024 spp   (J2 logs, 480x320)
  assets/renders/sponza_bounce_depth.png     max depth 1, 2, 3, 4, 8, 16    (J1 logs, 720x480, 256 spp)
  assets/renders/san_miguel_4k_preview.jpg   half-size preview of san_miguel_4k.png (K1 log)
  assets/renders/san_miguel_4k_crops.jpg     three 640x360 crops of it at 100%

The GPU path uses a fixed per-pixel seed, so re-running the logged commands reproduces the
frames exactly.

Usage (from the repo root):  python benchmarks/make_collages.py FRAMES_DIR
FRAMES_DIR holds spp<N>/sponza_gpu.png and depth<N>/sponza_gpu.png. Needs Pillow.
"""
import pathlib
import sys

from PIL import Image, ImageDraw, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent
GAP = 4


def font(size):
    for name in ("segoeui.ttf", "arial.ttf", "DejaVuSans.ttf"):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            continue
    return ImageFont.load_default()


def grid(frames, labels, out, cols=3):
    images = [Image.open(f).convert("RGB") for f in frames]
    w, h = images[0].size
    rows = (len(images) + cols - 1) // cols
    canvas = Image.new("RGB", (cols * w + (cols - 1) * GAP, rows * h + (rows - 1) * GAP), (255, 255, 255))
    draw = ImageDraw.Draw(canvas)
    f = font(max(14, h // 18))
    for k, (img, text) in enumerate(zip(images, labels)):
        x, y = (k % cols) * (w + GAP), (k // cols) * (h + GAP)
        canvas.paste(img, (x, y))
        l, t, r, b = draw.textbbox((0, 0), text, font=f)
        pad = max(5, h // 64)
        draw.rectangle([x + pad, y + pad, x + pad + (r - l) + 2 * pad, y + pad + (b - t) + 2 * pad], fill=(0, 0, 0))
        draw.text((x + 2 * pad - l, y + 2 * pad - t), text, font=f, fill=(255, 255, 255))
    canvas.save(out, optimize=True)
    print("wrote", out.relative_to(ROOT), canvas.size)


def hero(full):
    """1920-wide preview of the 4K render for the README, and a strip of 100% crops from it."""
    im = Image.open(full).convert("RGB")
    preview = im.resize((im.width // 2, im.height // 2), Image.LANCZOS)
    preview.save(ROOT / "assets/renders/san_miguel_4k_preview.jpg", quality=92, optimize=True)
    boxes = [(760, 1180), (2066, 1790), (2760, 200)]  # chairs, place setting, lanterns (top-left corners)
    w, h = 640, 360
    strip = Image.new("RGB", (3 * w + 2 * GAP, h), (255, 255, 255))
    for k, (x, y) in enumerate(boxes):
        strip.paste(im.crop((x, y, x + w, y + h)), (k * (w + GAP), 0))
    strip.save(ROOT / "assets/renders/san_miguel_4k_crops.jpg", quality=92, optimize=True)
    print("wrote san_miguel_4k_preview.jpg", preview.size, "and san_miguel_4k_crops.jpg", strip.size)


def main(src):
    spp = (1, 4, 16, 64, 256, 1024)
    grid([src / f"spp{s}" / "sponza_gpu.png" for s in spp], [f"{s} spp" for s in spp],
         ROOT / "assets/renders/sponza_spp_convergence.png")
    depth = {1: "max depth 1: direct sunlight only", 2: "depth 2: + sky light, 1 bounce", 3: "depth 3: + 2 bounces",
             4: "depth 4: + 3 bounces", 8: "depth 8", 16: "depth 16 (scene default)"}
    grid([src / f"depth{d}" / "sponza_gpu.png" for d in depth], list(depth.values()),
         ROOT / "assets/renders/sponza_bounce_depth.png")
    full = ROOT / "assets/renders/san_miguel_4k.png"  # K1 log: benchmark san_miguel --size 3840x2160 --spp 256
    if full.exists():
        hero(full)


if __name__ == "__main__":
    main(pathlib.Path(sys.argv[1]))
