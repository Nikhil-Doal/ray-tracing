"""Compare two renders of the same size, per channel.

Reports, in 8-bit display levels (0-255, after the renderer's own tonemap + gamma):
  MAD  = mean |B - A|
  RMSE = sqrt(mean (B - A)^2)
  bias = mean (B - A)   (signed: > 0 means B is brighter than A)

Usage:
  python compare_images.py A.png B.png [--labels CPU GPU] [--side-by-side out.png] [--diff-gain 4]

The side-by-side image is A | B | |B - A| * gain, with labels. Needs numpy and Pillow.
"""
import argparse
import sys

import numpy as np
from PIL import Image, ImageDraw


def load(path):
    return np.asarray(Image.open(path).convert("RGB"), dtype=np.float64)


def compare(a, b):
    d = b - a
    rows = {}
    for i, ch in enumerate("RGB"):
        rows[ch] = (np.abs(d[..., i]).mean(), np.sqrt((d[..., i] ** 2).mean()), d[..., i].mean())
    rows["all"] = (np.abs(d).mean(), np.sqrt((d ** 2).mean()), d.mean())
    return rows


def side_by_side(a, b, labels, gain, out_path):
    h, w, _ = a.shape
    diff = np.clip(np.abs(b - a) * gain, 0, 255)
    bar = 18
    canvas = Image.new("RGB", (3 * w, h + bar), (255, 255, 255))
    for k, img in enumerate((a, b, diff)):
        canvas.paste(Image.fromarray(img.astype(np.uint8)), (k * w, bar))
    draw = ImageDraw.Draw(canvas)
    titles = [labels[0], labels[1], f"|{labels[1]} - {labels[0]}| x {gain:g}"]
    for k, t in enumerate(titles):
        draw.text((k * w + 4, 3), t, fill=(0, 0, 0))
    canvas.save(out_path)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("a")
    p.add_argument("b")
    p.add_argument("--labels", nargs=2, default=["A", "B"])
    p.add_argument("--side-by-side", dest="sbs")
    p.add_argument("--diff-gain", type=float, default=4.0)
    args = p.parse_args()

    a, b = load(args.a), load(args.b)
    if a.shape != b.shape:
        sys.exit(f"size mismatch: {a.shape} vs {b.shape}")

    print(f"A = {args.labels[0]}: {args.a}")
    print(f"B = {args.labels[1]}: {args.b}")
    print(f"{a.shape[1]}x{a.shape[0]}, 8-bit display levels (0-255)")
    print("| channel | MAD | RMSE | bias (B - A) |")
    print("|---|---:|---:|---:|")
    for ch, (mad, rmse, bias) in compare(a, b).items():
        print(f"| {ch} | {mad:.2f} | {rmse:.2f} | {bias:+.2f} |")
    identical = np.array_equal(a, b)
    print(f"byte-identical: {'yes' if identical else 'no'}")

    if args.sbs:
        side_by_side(a, b, args.labels, args.diff_gain, args.sbs)
        print(f"side-by-side: {args.sbs}")


if __name__ == "__main__":
    main()
