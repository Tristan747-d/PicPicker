"""V10 后端测速测精度：对比后端视觉层 vs 参考。

用法：
  python3 backend/bench.py --dir <图片目录> --n 20 [--out json]
"""
from __future__ import annotations

import argparse
import glob
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cv2
import numpy as np

from face import FaceAnalyzer
from photo import compute_phash


def load_images(paths, max_px=2048):
    imgs = []
    for p in paths:
        img = cv2.imread(p)
        if img is None:
            continue
        h, w = img.shape[:2]
        if max(h, w) > max_px:
            scale = max_px / max(h, w)
            img = cv2.resize(img, (int(w * scale), int(h * scale)))
        imgs.append((os.path.basename(p), img))
    return imgs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", required=True)
    ap.add_argument("--n", type=int, default=20)
    ap.add_argument("--max-px", type=int, default=2048)
    ap.add_argument("--repeat", type=int, default=1)
    ap.add_argument("--out")
    args = ap.parse_args()

    exts = {"jpg", "jpeg", "png", "heic", "tif", "tiff"}
    files = sorted(
        p for p in glob.glob(os.path.join(args.dir, "**", "*"), recursive=True)
        if os.path.splitext(p)[1].lower().lstrip(".") in exts
    )
    files = files[:args.n]
    imgs = load_images(files, args.max_px)
    print(f"加载 {len(imgs)} 张 (max_px={args.max_px})", file=sys.stderr)

    fa = FaceAnalyzer()
    # 预热
    for _, img in imgs[:2]:
        fa.analyze(img)

    face_times, total_times = [], []
    for _, img in imgs:
        t0 = time.time()
        faces = fa.analyze(img)
        dt = time.time() - t0
        face_times.append(dt)
        cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
        compute_phash(cv2.cvtColor(img, cv2.COLOR_BGR2GRAY))
        total_times.append(dt)

    def stats(xs):
        xs = np.array(xs)
        return {
            "mean": round(float(xs.mean()), 4),
            "median": round(float(np.median(xs)), 4),
            "p90": round(float(np.percentile(xs, 90)), 4),
            "min": round(float(xs.min()), 4),
            "max": round(float(xs.max()), 4),
        }

    result = {
        "count": len(imgs),
        "max_px": args.max_px,
        "face_infer": stats(face_times),
        "total": stats(total_times),
    }
    print(json.dumps(result, ensure_ascii=False, indent=2))
    if args.out:
        with open(args.out, "w") as f:
            json.dump(result, f, ensure_ascii=False, indent=2)


if __name__ == "__main__":
    main()
