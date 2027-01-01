"""双路径一致性回归测试：V8.0.2 纯 Vision 路径 vs V10/V11 后端路径。

背景：后端只接收最长边 448px 的缩略图，像素层指标（拉普拉斯方差、噪声、
曝光直方图）在缩图上会失真。V10.1 起这些指标全部回到 Swift 端在 2048px
原图上计算，因此两条路径的数值必须**逐项完全一致**。

本测试断言这一点，防止将来有人把像素指标挪回后端。

用法：
    python3 backend/consistency_test.py --dir <图片目录> [--picpicker <路径>]
"""
from __future__ import annotations

import argparse
import glob
import json
import os
import shutil
import subprocess
import sys
import tempfile

NUMERIC_FIELDS = [
    "focusRaw", "exposure", "lumaStd",
    "blackClippedFraction", "whiteClippedFraction",
]
BOOL_FIELDS = [
    "isDeadWhite", "isDeadBlack", "isBlurry", "isYellowFlagged", "isRedFlagged",
]


def _run(bin_path: str, folder: str, backend: bool) -> dict[str, dict]:
    cmd = [bin_path, "--folder", folder, "--dry-run", "--json", "--no-people"]
    cmd.append("--backend" if backend else "--no-backend")
    subprocess.run(cmd + ["--clear-cache"], stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL, timeout=900)
    out = subprocess.run(cmd, capture_output=True, text=True, timeout=900)
    data = json.loads(out.stdout)
    return {os.path.basename(m["path"]): m for m in data["metrics"]}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", required=True, help="测试图片目录")
    ap.add_argument("--picpicker", default="")
    ap.add_argument("--n", type=int, default=10)
    args = ap.parse_args()

    bin_path = args.picpicker
    if not bin_path:
        script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build.sh")
        subprocess.run(["bash", script], stdout=subprocess.DEVNULL, check=True)
        bin_path = os.path.join(
            os.path.dirname(os.path.abspath(__file__)), "..",
            ".build", "out", "Products", "Release", "picpicker")

    files = sorted(
        glob.glob(os.path.join(args.dir, "*.jpg"))
        + glob.glob(os.path.join(args.dir, "*.JPG"))
        + glob.glob(os.path.join(args.dir, "*.jpeg"))
    )[: args.n]
    if not files:
        print("找不到测试图片", file=sys.stderr)
        return 2

    tmp = tempfile.mkdtemp(prefix="picpicker_consistency_")
    try:
        for f in files:
            shutil.copy2(f, tmp)
        v8 = _run(bin_path, tmp, backend=False)
        v10 = _run(bin_path, tmp, backend=True)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    common = sorted(set(v8) & set(v10))
    if not common:
        print("没有可比对的样本", file=sys.stderr)
        return 2

    failures: list[str] = []
    print(f"对比 {len(common)} 张：V8(Vision/2048px) vs V10(后端/448px)\n")
    print("=== 数值指标 Δ（必须全为 0）===")
    print(f"{'指标':22} {'n':>3} {'mean':>9} {'p95':>9} {'max':>9}")
    for f in NUMERIC_FIELDS:
        deltas = [
            abs(v8[k][f] - v10[k][f])
            for k in common
            if isinstance(v8[k].get(f), (int, float)) and isinstance(v10[k].get(f), (int, float))
        ]
        if not deltas:
            continue
        mean = sum(deltas) / len(deltas)
        p95 = sorted(deltas)[int(round(0.95 * (len(deltas) - 1)))]
        print(f"{f:22} {len(deltas):>3} {mean:>9.4f} {p95:>9.4f} {max(deltas):>9.4f}")
        if max(deltas) > 1e-6:
            failures.append(f"{f}: max Δ = {max(deltas):.6f}（像素指标必须由 Swift 在原图计算）")

    print("\n=== 布尔判定一致率（必须 100%）===")
    for f in BOOL_FIELDS:
        agree = sum(1 for k in common if v8[k].get(f) == v10[k].get(f))
        print(f"{f:22} {agree}/{len(common)} = {agree / len(common) * 100:.1f}%")
        if agree != len(common):
            failures.append(f"{f}: 仅 {agree}/{len(common)} 一致")

    print("\n=== 闭眼判定 ===")
    c8 = {k for k in common if "闭眼" in (v8[k].get("yellowReasons") or [])}
    c10 = {k for k in common if "闭眼" in (v10[k].get("yellowReasons") or [])}
    print(f"V8 标闭眼 {len(c8)} 张；V10 标闭眼 {len(c10)} 张；一致 {len(c8 & c10)}")
    if c8 != c10:
        failures.append(f"闭眼判定不一致：{sorted(c8 ^ c10)}")

    if failures:
        print("\n❌ 一致性回归：")
        for f in failures:
            print("  - " + f)
        return 1
    print("\n✅ 两条路径完全一致：像素指标仍在 Swift 2048px 原图上计算。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
