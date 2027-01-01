"""本地视觉加速后端服务（FastAPI + ONNX Runtime CoreML EP）。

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
    is_raw: bool = False


class AnalyzeRequest(BaseModel):
    images: list[ImageItem]


def _gray(img: np.ndarray) -> np.ndarray:
    return cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)


def _analyze_one(item: ImageItem, fa: FaceAnalyzer) -> dict[str, Any]:
    """后端只做视觉层：人脸检测 + ArcFace 嵌入 + phash + 人脸区域质量。

    像素层指标（清晰度/曝光/色调/色彩/噪声/dHash/签名）由 Swift 在 2048px
    原图上用 vImage/Accelerate 计算——448px 缩图会让分辨率敏感指标失真；
    闭眼/断头由 Swift 复用 Apple Vision 人脸地标 EAR（V8 原逻辑），后端不重复实现。
    """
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
    face_quality = None
    embedding = None
    if primary:
        x1, y1, x2, y2 = primary["box"]
        # Vision 约定的归一化矩形：左下角原点 + 宽高。
        # 之前返回的是点坐标 [x1, y1, x2, y2]，Swift 侧按宽高解析导致框错位、
        # 主体区域清晰度恒为 0。
        primary_rect = [
            x1 / w,
            1.0 - y2 / h,
            (x2 - x1) / w,
            (y2 - y1) / h,
        ]
        embedding = primary.get("embedding")
        crop = gray[int(y1):int(y2), int(x1):int(x2)]
        if crop.size > 0:
            # 归一化到 0…1，与 V8 Apple Vision 的 captureQuality 口径一致；
            # 直接输出原始拉普拉斯方差（无界）会让评分公式爆量级。
            raw = float(cv2.Laplacian(crop, cv2.CV_64F).var())
            face_quality = float(np.log1p(max(0.0, raw)) / np.log1p(1400.0))

    phash = compute_phash(gray)

    return {
        "name": item.name,
        "faceCount": face_count,
        "primaryFaceRect": primary_rect,
        "faceQuality": face_quality,
        "embedding": embedding,
        "eyeRect": primary.get("eye_rect") if primary else None,
        "phash": phash,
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
