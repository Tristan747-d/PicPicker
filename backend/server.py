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
    # 基础曝光/清晰度（供 Swift 复用或兜底）
    mean_l = float(gray.mean()) / 255.0
    sharp = float(cv2.Laplacian(gray, cv2.CV_64F).var())

    return {
        "name": item.name,
        "faceCount": face_count,
        "primaryFaceRect": primary_rect,
        "eyesClosed": eyes_closed,
        "headCutoff": head_cutoff,
        "faceQuality": face_quality,
        "embedding": embedding,
        "phash": phash,
        "dHash": int(compute_phash(gray, 8)),
        "meanLuma": mean_l,
        "sharpnessRaw": sharp,
        "_face_t": round(face_t, 4),
        "capture_date": item.capture_date,
        "seq": item.seq,
        "score": item.score,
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
