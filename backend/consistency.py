"""V8.0.2(Swift/Vision 2048px) vs V10 后端(448px) 双路径指标一致性测试。

同批图分别跑两条路径，逐张比 Δ = |M_v8 - M_v10|，输出 max / mean / p95。
用法（需先构建 picpicker 并启动后端）：
    python3 backend/consistency.py --dir <图片目录> --picpicker <二进制路径> [--n 30]
"""
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import glob
import shutil
import tempfile

FIELDS = [
    "focusRaw", "exposure", "lumaStd", "blackClippedFraction", "whiteClippedFraction",
]
BOOL_FIELDS = ["isDeadWhite", "isDeadBlack", "isBlurry", "isYellowFlagged", "isRedFlagged"]


def run(bin_path, folder, backend: bool) -> dict[str, dict]:
    cmd = [bin_path, "--folder", folder, "--dry-run", "--json", "--no-people"]
    if backend:
        cmd.append("--backend")
    else:
        # 显式禁用后端，确保走纯 Apple Vision（App 默认已启用后端）。
        cmd.append("--no-backend")
    subprocess.run(cmd + ["--clear-cache"], stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL, timeout=600)
    out = subprocess.run(cmd, capture_output=True, text=True, timeout=600)
    data = json.loads(out.stdout)
    return {os.path.basename(m["path"]): m for m in data["metrics"]}


def percentiles(values, p):
    if not values:
        return 0.0
    s = sorted(values)
    k = max(0, min(len(s) - 1, int(round(p / 100 * (len(s) - 1)))))
    return s[k]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", required=True)
    ap.add_argument("--picpicker", required=True)
    ap.add_argument("--n", type=int, default=30)
    args = ap.parse_args()

    files = sorted(glob.glob(os.path.join(args.dir, "*.jpg")) + glob.glob(os.path.join(args.dir, "*.JPG")))[: args.n]
    if not files:
        print("找不到 jpg")
        sys.exit(1)
    tmp = tempfile.mkdtemp(prefix="picpicker_consistency_")
    for f in files:
        shutil.copy2(f, tmp)
    print(f"对比 {len(files)} 张：V8(Vision/2048px) vs V10(后端/448px)\n")
    v8 = run(args.picpicker, tmp, backend=False)
    v10 = run(args.picpicker, tmp, backend=True)
    shutil.rmtree(tmp, ignore_errors=True)

    common = sorted(set(v8) & set(v10))
    print("=== 数值指标 Δ = |V8 - V10| ===")
    print(f"{'指标':22} {'n':>3} {'mean':>9} {'p95':>9} {'max':>9}")
    for f in FIELDS:
        deltas = []
        for k in common:
            a, b = v8[k].get(f), v10[k].get(f)
            if isinstance(a, (int, float)) and isinstance(b, (int, float)):
                deltas.append(abs(a - b))
        if deltas:
            print(f"{f:22} {len(deltas):>3} {sum(deltas)/len(deltas):>9.4f} "
                  f"{percentiles(deltas,95):>9.4f} {max(deltas):>9.4f}")
    print("\n=== 相对误差 % (对 V8) ===")
    for f in FIELDS:
        rels = []
        for k in common:
            a, b = v8[k].get(f), v10[k].get(f)
            if isinstance(a, (int, float)) and isinstance(b, (int, float)) and abs(a) > 1e-6:
                rels.append(abs(a - b) / abs(a) * 100)
        if rels:
            print(f"{f:22} mean={sum(rels)/len(rels):>6.2f}%  "
                  f"p95={percentiles(rels,95):>6.2f}%  max={max(rels):>6.2f}%")
    print("\n=== 布尔判定一致率 ===")
    for f in BOOL_FIELDS:
        agree = sum(1 for k in common if v8[k].get(f) == v10[k].get(f))
        n = len(common)
        flag = "" if agree == n else "  <-- 差异"
        print(f"{f:22} {agree}/{n} = {agree/n*100:.1f}%{flag}")
        if agree != n:
            for k in common:
                if v8[k].get(f) != v10[k].get(f):
                    print(f"    {k}: V8={v8[k].get(f)}  V10={v10[k].get(f)}  focusRaw(V8={v8[k].get('focusRaw')},V10={v10[k].get('focusRaw')})")
    print("\n=== 闭眼 eyesClosedScore ===")
    closed8 = {k for k in common if "闭眼" in (v8[k].get("yellowReasons") or [])}
    closed10 = {k for k in common if "闭眼" in (v10[k].get("yellowReasons") or [])}
    print(f"V8 标闭眼 {len(closed8)} 张；V10 标闭眼 {len(closed10)} 张；一致 {len(closed8 & closed10)}")
    if closed8 ^ closed10:
        print("  差异：", sorted(closed8 ^ closed10))
    scores = []
    for k in common:
        a, b = v8[k].get("eyesClosedScore"), v10[k].get("eyesClosedScore")
        if a is not None and b is not None:
            scores.append(abs(a - b))
    if scores:
        print(f"eyesClosedScore Δ mean={sum(scores)/len(scores):.4f} max={max(scores):.4f}")
    print("\n=== faceCount ===")
    diffs = [(k, v8[k].get("faceCount"), v10[k].get("faceCount")) for k in common]
    same = sum(1 for _, a, b in diffs if a == b)
    print(f"相同 {same}/{len(diffs)}")
    big = [(k, a, b) for k, a, b in diffs if (a or 0) != (b or 0)]
    for k, a, b in big[:5]:
        print(f"  {k}: V8={a}  V10={b}")


if __name__ == "__main__":
    main()
