"""phash 感知哈希、汉明距离、连拍/查重分组（对应筛图魔方 photo_gpu 方案）。

多因子修正：raw_phash距离 - 时间窗口奖励 - 文件序号奖励 -> 有效距离；
人脸嵌入守卫：余弦 < 0.20 且两张都有人脸时阻断归组。
"""
from __future__ import annotations

import numpy as np
import cv2
from datetime import datetime


def compute_phash(gray: np.ndarray, hash_size: int = 8) -> int:
    arr = cv2.resize(gray, (hash_size + 1, hash_size + 1)).astype(np.float64)
    dct = _dct2(arr)
    med = np.median(dct[1:, 1:].flatten())
    d = (dct[1:, 1:] > med).astype(np.uint8)
    bits = 0
    for i in range(hash_size):
        for j in range(hash_size):
            bits = (bits << 1) | int(d[i, j])
    return bits


def _dct2(arr: np.ndarray) -> np.ndarray:
    n = arr.shape[0]
    coeff = np.zeros((n, n), dtype=np.float64)
    for k in range(n):
        for i in range(n):
            coeff[k, i] = np.cos(np.pi * (2 * i + 1) * k / (2 * n))
    coeff[0] *= 1.0 / np.sqrt(2)
    norm = np.sqrt(2 / n)
    return norm * coeff @ arr @ coeff.T


def hamming_distance(h1: int, h2: int) -> int:
    if not h1 or not h2:
        return 9999
    return bin(h1 ^ h2).count("1")


def embedding_cos(a, b) -> float:
    if a is None or b is None:
        return 0.0
    a = np.asarray(a, dtype=np.float64)
    b = np.asarray(b, dtype=np.float64)
    na = float(np.linalg.norm(a)); nb = float(np.linalg.norm(b))
    if na == 0 or nb == 0:
        return 0.0
    return float(np.dot(a, b) / (na * nb))


MODE_THRESHOLD = {"lenient": 5, "moderate": 7, "strict": 9, "extreme": 9}


def _time_bonus(t1, t2) -> int:
    if t1 is None or t2 is None:
        return 0
    try:
        dt = abs((t1 - t2).total_seconds())
    except Exception:
        return 0
    if dt <= 2:
        return 4
    if dt <= 5:
        return 3
    if dt <= 15:
        return 2
    if dt <= 30:
        return 1
    return 0


def _seq_bonus(s1, s2) -> int:
    if s1 is None or s2 is None:
        return 0
    d = abs(int(s1) - int(s2))
    if d <= 2:
        return 4
    if d <= 5:
        return 2
    if d <= 12:
        return 1
    if d <= 25:
        return 1
    return 0


def group_similar(records: list[dict], mode: str = "moderate", keep_count: int = 1):
    """对记录做查重/相似分组。

    输入每条需含：name, phash(int), capture_date(datetime|None), seq(int|None),
    embedding(list|None), score(float)。
    返回每条记录附带：groupID(int), is_duplicate(bool), distanceToBest(int),
    winner(bool)。组号从 1 开始；groupID 为 0 表示未入组（单张）。
    """
    thr = MODE_THRESHOLD.get(mode, 7)
    n = len(records)
    if n == 0:
        return []

    parent = list(range(n))

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(x, y):
        rx, ry = find(x), find(y)
        if rx != ry:
            parent[max(rx, ry)] = min(rx, ry)

    embs = [r.get("embedding") for r in records]
    for i in range(n):
        for j in range(i + 1, n):
            raw = hamming_distance(records[i].get("phash", 0) or 0,
                                   records[j].get("phash", 0) or 0)
            if raw > 22:
                continue
            bonus = min(_time_bonus(records[i].get("capture_date"),
                                    records[j].get("capture_date")) +
                        _seq_bonus(records[i].get("seq"), records[j].get("seq")), 5)
            eff = max(0, raw - bonus)
            if eff > thr:
                continue
            # 人脸嵌入守卫
            cos = embedding_cos(embs[i], embs[j])
            if embs[i] is not None and embs[j] is not None and cos < 0.20:
                continue
            union(i, j)

    # 组号从 1 编号，按 root 排序后按最佳分降序
    roots: dict[int, list[int]] = {}
    for i in range(n):
        roots.setdefault(find(i), []).append(i)

    group_of_root: dict[int, int] = {}
    group_id = 1
    winner_of_group: dict[int, int] = {}
    members_of_group: dict[int, list[int]] = {}

    for root in sorted(roots.keys()):
        members = roots[root]
        group_of_root[root] = group_id
        members_of_group[group_id] = members
        # 选组内最佳：分数最高者为 winner
        best = max(members, key=lambda i: records[i].get("score", 0.0))
        winner_of_group[group_id] = best
        group_id += 1

    out = []
    for i in range(n):
        root = find(i)
        gid = group_of_root[root]
        members = members_of_group[gid]
        winner = winner_of_group[gid]
        rec = dict(records[i])
        rec["groupID"] = gid
        rec["is_duplicate"] = (len(members) > 1) and (i != winner)
        rec["winner"] = (i == winner)
        best_phash = records[winner].get("phash", 0) or 0
        rec["distanceToBest"] = hamming_distance(records[i].get("phash", 0) or 0, best_phash)
        out.append(rec)
    return out
