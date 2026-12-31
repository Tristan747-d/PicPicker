"""筛图魔方方案后端服务（FastAPI + ONNX Runtime CoreML EP）。

替代 PicPicker 的 Apple Vision 视觉层：SCRFD 人脸检测、ArcFace 嵌入、
phash 感知哈希、基础质量指标，输出对齐 ImageRecord 的 JSON。
Swift 端解码图片后把 JPEG 缓冲发来，本服务做推理并回填视觉字段。
"""
from __future__ import annotations

import base64
import io
import os
import time
from typing import Any

import numpy as np
import cv2
from fastapi import FastAPI
from pydantic import BaseModel

from face import FaceAnalyzer
from photo import compute_phash, hamming_distance, group_similar
from pixels import (
    exposure_metrics,
    tone_clipping,
    laplacian_variance,
    color_metrics,
    noise_estimate,
    d_hash,
    thumbnail_signature,
    color_signature,
)

app = FastAPI(title="PicPicker V10 backend", version="10.0")
_analyzer: FaceAnalyzer | None = None


def _get_analyzer() -> FaceAnalyzer:
    global _analyzer
    if _analyzer is None:
        _analyzer = FaceAnalyzer()
    return _analyzer


def _decode_jpeg(b64: str) -> np.ndarray | None:
    raw = base64.b64decode(b64)
    arr = np.frombuffer(raw, np.uint8)
    img = cv2.imdecode(arr, cv2.IMREAD_COLOR)
    return img


class ImageItem(BaseModel):
    name: str
    image_b64: str
    capture_date: float | None = None
    seq: int | None = None
    score: float = 0.0
    is_raw: bool = False


class AnalyzeRequest(BaseModel):
    images: list[ImageItem]


def _gray(img: np.ndarray) -> np.ndarray:
    return cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)


def _analyze_one(item: ImageItem, fa: FaceAnalyzer) -> dict[str, Any]:
    img = _decode_jpeg(item.image_b64)
    if img is None:
        return {"name": item.name, "error": "无法解码"}
    h, w = img.shape[:2]
    gray = _gray(img)
    t0 = time.time()
    faces = fa.analyze(img)
    face_t = time.time() - t0

    face_count = len(faces)
    primary = faces[0] if faces else None
    primary_rect = None
    eyes_closed = False
    head_cutoff = False
    face_quality = None
    embedding = None
    if primary:
        x1, y1, x2, y2 = primary["box"]
        primary_rect = [x1 / w, y1 / h, x2 / w, y2 / h]
        # 归一化矩形按 Vision 约定左下角原点
        primary_rect = [x1 / w, 1.0 - y2 / h, x2 / w, 1.0 - y1 / h]
        embedding = primary.get("embedding")
        # 简单人脸质量：清晰度（拉普拉斯方差）+ 尺寸
        crop = gray[int(y1):int(y2), int(x1):int(x2)]
        if crop.size > 0:
            face_quality = float(cv2.Laplacian(crop, cv2.CV_64F).var())
        head_cutoff = (y2 / h) > 0.98

    phash = compute_phash(gray)

    # 主体区域：有人脸用扩展后的人脸框（padding 0.18，与 V8.0.2 一致），
    # 无人脸用全图，让清晰度与 V8.0.2 的显著性区域语义对齐。
    salient_pixel_rect = None
    if primary_rect is not None:
        nx, ny, nw, nh = primary_rect
        pad_w, pad_h = nw * 0.18, nh * 0.18
        x0 = max(0.0, nx - pad_w)
        y0 = max(0.0, ny - pad_h)
        x1 = min(1.0, nx + nw + pad_w)
        y1 = min(1.0, ny + nh + pad_h)
        salient_pixel_rect = (int(x0 * w), int(y0 * h), int((x1 - x0) * w), int((y1 - y0) * h))
    sharpness_raw = laplacian_variance(gray, salient_pixel_rect)

    exposure = exposure_metrics(gray)
    tone = tone_clipping(gray, is_raw=item.is_raw)
    color = color_metrics(img)
    noise = noise_estimate(gray)
    dhash_value = d_hash(gray)

    return {
        "name": item.name,
        "faceCount": face_count,
        "primaryFaceRect": primary_rect,
        "eyesClosed": eyes_closed,
        "headCutoff": head_cutoff,
        "faceQuality": face_quality,
        "embedding": embedding,
        "phash": phash,
        "dHash": dhash_value,
        "exposure": exposure,
        "tone": tone,
        "color": color,
        "noiseEstimate": noise,
        "sharpnessRaw": sharpness_raw,
        "_face_t": round(face_t, 4),
        "capture_date": item.capture_date,
        "seq": item.seq,
        "score": item.score,
        "thumbnailSignature": thumbnail_signature(gray),
        "colorSignature": color_signature(img),
    }


@app.post("/analyze")
def analyze(req: AnalyzeRequest):
    fa = _get_analyzer()
    out = []
    for item in req.images:
        out.append(_analyze_one(item, fa))
    return {"records": out}


@app.post("/group")
def group(req: AnalyzeRequest):
    recs = []
    for item in req.images:
        recs.append({
            "name": item.name,
            "phash": 0,
            "capture_date": item.capture_date,
            "seq": item.seq,
            "score": item.score,
            "embedding": None,
        })
    return {"records": recs}


@app.get("/health")
def health():
    return {"ok": True, "models": os.environ.get("SMF_MODELS", "default")}


def main():
    import uvicorn
    uvicorn.run(app, host="127.0.0.1", port=8791, log_level="warning")


if __name__ == "__main__":
    main()
