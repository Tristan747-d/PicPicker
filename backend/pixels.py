"""V8.0.2 像素层指标的 Python 复刻，供 V10 后端一次返回完整结果。

对应 Sources/PicPicker/Analyzer.swift 的 GrayImage 扩展与 ToneAnalysis.swift：
- exposureMetrics：灰度直方图 -> 均值/方差/裁切/分数
- ToneAnalyzer.analyze（非 RAW 路径）：白/黑裁切比例 + 死白/死黑
- sharpness(in:)：3x3 拉普拉斯 [0,-1,0;-1,4,-1;0,-1,0] 的区域方差
- colorMetrics：256px 采样，饱和度/色彩丰富度/白平衡偏差/通道裁切
- noiseEstimate：高频残差中位数
- dHash：9x8 块平均的相邻比较
- thumbnailSignature：96x96 亮度 + 梯度 + 24x24 粗对齐
- ColorSignature：48x48 RGB
"""
from __future__ import annotations

import math
from typing import Any

import numpy as np
import cv2

WHITE_LEVEL = 254
BLACK_LEVEL = 2
DEAD_AREA_THRESHOLD = 0.35
FLAT_DETAIL_SIGMA = 0.10


def _clamp(v: float, lo: float = 0.0, hi: float = 1.0) -> float:
    return max(lo, min(hi, v))


def exposure_metrics(gray: np.ndarray) -> dict[str, float]:
    """复刻 GrayImage.exposureMetrics()。"""
    hist = np.bincount(gray.ravel(), minlength=256)
    total = float(gray.size)
    if total == 0:
        return {"mean": 0, "standardDeviation": 0, "clippedFraction": 0,
                "shadowClippedFraction": 0, "highlightClippedFraction": 0, "score": 0}
    values = np.arange(256, dtype=np.float64) / 255.0
    mean = float((values * hist).sum() / total)
    variance = max(0.0, float((values ** 2 * hist).sum() / total) - mean * mean)
    std = math.sqrt(variance)
    low = int(hist[0:3].sum())
    high = int(hist[253:256].sum())
    clipped = (low + high) / total
    mean_score = math.exp(-((mean - 0.55) ** 2) / (2 * 0.23 ** 2))
    clip_score = 1 - _clamp(clipped / 0.06)
    contrast_score = _clamp(std / 0.24)
    score = _clamp(mean_score * 0.45 + clip_score * 0.35 + contrast_score * 0.20)
    return {
        "mean": mean,
        "standardDeviation": std,
        "clippedFraction": clipped,
        "shadowClippedFraction": low / total,
        "highlightClippedFraction": high / total,
        "score": score,
    }


def tone_clipping(gray: np.ndarray, is_raw: bool = False) -> dict[str, Any]:
    """复刻 ToneAnalyzer.analyze 的非 RAW 路径。

    RAW 的二次 EV 解码需要 CoreImage，本模块只覆盖 JPG/HEIC/PNG 的 8 位路径。
    """
    hist = np.bincount(gray.ravel(), minlength=256)
    total = float(gray.size)
    if total == 0:
        return {"whiteFraction": 0, "blackFraction": 0,
                "isDeadWhite": False, "isDeadBlack": False,
                "highlightRecoverable": False, "shadowRecoverable": False}
    white_fraction = float(hist[WHITE_LEVEL:256].sum()) / total
    black_fraction = float(hist[0:BLACK_LEVEL + 1].sum()) / total
    # detailSigma：非裁切部分的归一化标准差
    values = np.arange(BLACK_LEVEL + 1, WHITE_LEVEL, dtype=np.float64) / 255.0
    sub = hist[BLACK_LEVEL + 1:WHITE_LEVEL].astype(np.float64)
    count = sub.sum()
    if count > 0:
        mean = float((values * sub).sum() / count)
        detail_sigma = math.sqrt(max(0.0, float((values ** 2 * sub).sum() / count) - mean * mean))
    else:
        detail_sigma = 0.0
    is_flat = detail_sigma < FLAT_DETAIL_SIGMA
    is_dead_white = is_flat and white_fraction >= DEAD_AREA_THRESHOLD
    is_dead_black = is_flat and black_fraction >= DEAD_AREA_THRESHOLD
    return {
        "whiteFraction": white_fraction,
        "blackFraction": black_fraction,
        "isDeadWhite": bool(is_dead_white),
        "isDeadBlack": bool(is_dead_black),
        "highlightRecoverable": False,
        "shadowRecoverable": False,
    }


def laplacian_variance(gray: np.ndarray, rect: tuple[int, int, int, int] | None) -> float:
    """复刻 GrayImage.sharpness(in:) = PixelMath.laplacianVariance。"""
    h, w = gray.shape[:2]
    if rect is None:
        x0, y0, x1, y1 = 0, 0, w, h
    else:
        rx, ry, rw, rh = rect
        x0, y0 = int(rx), int(ry)
        x1, y1 = int(rx + rw), int(ry + rh)
    x0 = max(1, min(x0, w - 2))
    y0 = max(1, min(y0, h - 2))
    x1 = min(w - 1, max(x1, x0 + 3))
    y1 = min(h - 1, max(y1, y0 + 3))
    if x1 - x0 <= 2 or y1 - y0 <= 2:
        return 0.0
    region = gray[y0:y1, x0:x1].astype(np.float64)
    # 3x3 拉普拉斯 [0,-1,0;-1,4,-1;0,-1,0]
    response = (
        4 * region[1:-1, 1:-1]
        - region[0:-2, 1:-1] - region[2:, 1:-1]
        - region[1:-1, 0:-2] - region[1:-1, 2:]
    )
    if response.size == 0:
        return 0.0
    mean = response.mean()
    return float(max(0.0, (response ** 2).mean() - mean * mean))


def color_metrics(bgr: np.ndarray) -> dict[str, float]:
    """复刻 GrayImage.colorMetrics(from:)。"""
    h, w = bgr.shape[:2]
    target_width = min(256, w)
    if target_width == 0:
        return {"saturation": 0, "colorfulness": 0, "cast": 0,
                "redClippedFraction": 0, "greenClippedFraction": 0, "blueClippedFraction": 0}
    target_height = max(1, int(h * target_width / max(1, w)))
    sample = cv2.resize(bgr, (target_width, target_height), interpolation=cv2.INTER_AREA)
    rgb = cv2.cvtColor(sample, cv2.COLOR_BGR2RGB).astype(np.float64) / 255.0
    r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
    max_ch = rgb.max(axis=2)
    min_ch = rgb.min(axis=2)
    denom = np.where(max_ch > 0.0001, max_ch, 1)
    saturation = float(((max_ch - min_ch) / denom)[max_ch > 0.0001].mean()) if (max_ch > 0.0001).any() else 0.0
    mean_r, mean_g, mean_b = float(r.mean()), float(g.mean()), float(b.mean())
    mean = max(0.0001, (mean_r + mean_g + mean_b) / 3)
    cast = _clamp((abs(mean_r - mean) + abs(mean_g - mean) + abs(mean_b - mean)) / (3 * mean))
    rg = r - g
    yb = 0.5 * (r + g) - b
    colorfulness = float(math.sqrt(max(0.0, rg.var() + yb.var())))
    return {
        "saturation": saturation,
        "colorfulness": colorfulness,
        "cast": cast,
        "redClippedFraction": float((r >= 0.996).mean()),
        "greenClippedFraction": float((g >= 0.996).mean()),
        "blueClippedFraction": float((b >= 0.996).mean()),
    }


def noise_estimate(gray: np.ndarray) -> float:
    """复刻 GrayImage.noiseEstimate()：高频残差中位数。"""
    h, w = gray.shape[:2]
    if h <= 8 or w <= 8:
        return 0.0
    img = gray.astype(np.float64)
    center = img[1:-1, 1:-1]
    neighbors = (img[0:-2, 1:-1] + img[2:, 1:-1] +
                 img[1:-1, 0:-2] + img[1:-1, 2:])
    residual = np.abs(center * 4 - neighbors) / 4
    step_x = max(1, w // 64)
    step_y = max(1, h // 64)
    sampled = residual[::step_y, ::step_x].ravel()
    if sampled.size == 0:
        return 0.0
    return float(_clamp(np.median(sampled) / 18))


def block_means(gray: np.ndarray, columns: int, rows: int) -> np.ndarray:
    """复刻 PixelMath.blockSums 的块平均（列/行边界与逐像素版本一致）。"""
    h, w = gray.shape[:2]
    out = np.zeros((rows, columns), dtype=np.float64)
    if h == 0 or w == 0:
        return out
    # 列/行边界与 Swift 一致：start = i*size/columns, end = max(start+1, ...)
    col_edges = []
    for i in range(columns):
        start = i * w // columns
        end = min(max(start + 1, (i + 1) * w // columns), w)
        col_edges.append((start, end))
    row_edges = []
    for i in range(rows):
        start = i * h // rows
        end = min(max(start + 1, (i + 1) * h // rows), h)
        row_edges.append((start, end))
    for row in range(rows):
        rs, re = row_edges[row]
        if re <= rs:
            continue
        for col in range(columns):
            cs, ce = col_edges[col]
            if ce <= cs:
                continue
            block = gray[rs:re, cs:ce]
            out[row, col] = block.mean() if block.size else 0.0
    return out


def d_hash(gray: np.ndarray) -> int:
    """复刻 GrayImage.dHash()：9x8 块平均的横向相邻比较。"""
    blocks = block_means(gray, 9, 8)
    bits = 0
    bit = 0
    for row in range(8):
        for col in range(8):
            if blocks[row, col] < blocks[row, col + 1]:
                bits |= 1 << bit
            bit += 1
    return bits


def thumbnail_signature(gray: np.ndarray) -> dict[str, list[int]]:
    """复刻 GrayImage.thumbnailSignature()。"""
    side = 96
    coarse_side = 24
    blocks = block_means(gray, side, side)
    luma = np.clip(blocks, 0, 255).astype(np.uint8)
    edge = np.zeros((side, side), dtype=np.uint8)
    inner = luma[1:-1, 1:-1].astype(np.int32)
    gx = luma[1:-1, 2:].astype(np.int32) - luma[1:-1, :-2].astype(np.int32)
    gy = luma[2:, 1:-1].astype(np.int32) - luma[:-2, 1:-1].astype(np.int32)
    edge[1:-1, 1:-1] = np.clip(np.abs(gx) + np.abs(gy), 0, 255).astype(np.uint8)
    factor = side // coarse_side
    coarse = luma.reshape(coarse_side, factor, coarse_side, factor).mean(axis=(1, 3)).astype(np.uint8)
    return {
        "luma": luma.ravel().tolist(),
        "edge": edge.ravel().tolist(),
        "coarse": coarse.ravel().tolist(),
    }


def color_signature(bgr: np.ndarray) -> dict[str, list[int]]:
    """复刻 ColorSignature(cgImage:)：48x48 RGB。"""
    side = 48
    h, w = bgr.shape[:2]
    if h == 0 or w == 0:
        return {"red": [0] * (side * side), "green": [0] * (side * side), "blue": [0] * (side * side)}
    sample = cv2.resize(bgr, (side, side), interpolation=cv2.INTER_AREA)
    rgb = cv2.cvtColor(sample, cv2.COLOR_BGR2RGB)
    return {
        "red": rgb[..., 0].ravel().tolist(),
        "green": rgb[..., 1].ravel().tolist(),
        "blue": rgb[..., 2].ravel().tolist(),
    }
