"""人脸分析后端：SCRFD 检测 + ArcFace 嵌入 + 2d106 关键点 + 闭眼 CNN。

模型从 SMF_MODELS 环境变量指定的目录加载（buffalo_l 包），用 onnxruntime(CoreML EP)
加载，不依赖 insightface Python 包。输出字段对齐 PicPicker ImageRecord 的视觉层。
"""
from __future__ import annotations

import math
import os
import numpy as np
import cv2
import onnxruntime as ort

_LOCAL_DEFAULT = os.path.join(
    os.path.expanduser("~"),
    "Library", "Application Support", "PicPicker", "models",
)
MODELS = (
    os.environ.get("SMF_MODELS")
    or os.environ.get("PICPICKER_MODELS")
    or _LOCAL_DEFAULT
)
_PROVIDERS = ["CoreMLExecutionProvider", "CPUExecutionProvider"]

# ArcFace 标准 5 点模板（112x112）
ARC_TEMPLATE = np.float32([
    [38.2946, 51.6963], [73.5318, 51.5014], [56.0252, 71.7366],
    [41.5493, 92.3655], [70.7299, 92.2041],
])


def _sess(path: str) -> ort.InferenceSession:
    so = ort.SessionOptions()
    so.log_severity_level = 3
    try:
        return ort.InferenceSession(path, so, providers=_PROVIDERS)
    except Exception:
        return ort.InferenceSession(path, so, providers=["CPUExecutionProvider"])


class FaceAnalyzer:
    def __init__(self, det_thresh: float = 0.35):
        base = os.path.join(MODELS, "buffalo_l")
        self.det_thresh = det_thresh
        self.det = _sess(os.path.join(base, "det_10g.onnx"))
        self.arc = _sess(os.path.join(base, "w600k_r50.onnx"))
        self.landmark = _sess(os.path.join(base, "2d106det.onnx"))
        self.genderage = _sess(os.path.join(base, "genderage.onnx"))
        self.eye = _sess(os.path.join(MODELS, "eye_state_mobilenet.onnx"))
        self._det_in = self.det.get_inputs()[0].name
        self._arc_in = self.arc.get_inputs()[0].name
        self._lm_in = self.landmark.get_inputs()[0].name
        self._ga_in = self.genderage.get_inputs()[0].name
        self._eye_in = self.eye.get_inputs()[0].name

    # ---------- SCRFD 检测 ----------
    def _scrfd(self, bgr, det_size=(640, 640)):
        h, w = bgr.shape[:2]
        img = cv2.resize(bgr, det_size)
        x = img.astype(np.float32) / 127.5 - 1.0
        x = x[None].transpose(0, 3, 1, 2)
        raw = self.det.run(None, {self._det_in: x})
        # SCRFD 输出顺序：先 3 个 stride 的 score，再 bbox，再 kps
        strides = [8, 16, 32]
        num = len(strides)
        all_boxes, all_scores, all_kps = [], [], []
        for si in range(num):
            s = strides[si]
            feat = det_size[0] // s
            sc = raw[si].reshape(feat, feat, 2).transpose(2, 0, 1).reshape(-1)
            bc = raw[num + si].reshape(feat, feat, 2, 4).transpose(2, 0, 1, 3).reshape(-1, 4)
            kc = raw[2 * num + si].reshape(feat, feat, 2, 5, 2).transpose(2, 0, 1, 3, 4).reshape(-1, 5, 2)
            bc = bc * s
            kc = kc * s
            ys, xs = np.meshgrid(np.arange(feat), np.arange(feat), indexing="ij")
            cx_base = ((xs + 0.5) * s).reshape(-1)
            cy_base = ((ys + 0.5) * s).reshape(-1)
            # 输出按 anchor 分组：前一半 anchor0，后一半 anchor1
            cx = np.concatenate([cx_base, cx_base])
            cy = np.concatenate([cy_base, cy_base])
            keep = sc > self.det_thresh
            if not keep.any():
                continue
            idx = np.nonzero(keep)[0]
            sc_k = sc[idx]
            center = np.stack([cx[idx], cy[idx]], axis=1)
            xywh = bc[idx]
            b = np.concatenate([center + xywh[:, :2] - xywh[:, 2:] / 2,
                                center + xywh[:, :2] + xywh[:, 2:] / 2], axis=1)
            k = center[:, None, :] + kc[idx]
            scale_x, scale_y = w / det_size[0], h / det_size[1]
            b[:, 0] *= scale_x; b[:, 2] *= scale_x
            b[:, 1] *= scale_y; b[:, 3] *= scale_y
            k[..., 0] *= scale_x; k[..., 1] *= scale_y
            all_boxes.append(b); all_scores.append(sc_k); all_kps.append(k)
        if not all_boxes:
            return np.zeros((0, 4), np.float32), np.zeros((0,), np.float32), np.zeros((0, 5, 2), np.float32)
        boxes = np.concatenate(all_boxes)
        scores = np.concatenate(all_scores)
        kps = np.concatenate(all_kps)
        keep = self._nms_indices(boxes, scores, 0.4)
        return boxes[keep], scores[keep], kps[keep]

    @staticmethod
    def _nms_indices(boxes, scores, thresh):
        x1, y1, x2, y2 = boxes[:, 0], boxes[:, 1], boxes[:, 2], boxes[:, 3]
        areas = (x2 - x1) * (y2 - y1)
        order = scores.argsort()[::-1]
        keep = []
        while order.size:
            i = order[0]
            keep.append(i)
            xx1 = np.maximum(x1[i], x1[order[1:]])
            yy1 = np.maximum(y1[i], y1[order[1:]])
            xx2 = np.minimum(x2[i], x2[order[1:]])
            yy2 = np.minimum(y2[i], y2[order[1:]])
            w = np.maximum(0.0, xx2 - xx1)
            h = np.maximum(0.0, yy2 - yy1)
            inter = w * h
            iou = inter / (areas[i] + areas[order[1:]] - inter)
            order = order[1:][iou <= thresh]
        return keep

    # ---------- ArcFace 嵌入 ----------
    def _arcface(self, bgr, kps5):
        face = cv2.warpAffine(
            bgr, _similarity_transform(kps5, ARC_TEMPLATE), (112, 112),
            flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REPLICATE,
        )
        x = face.astype(np.float32) / 127.5 - 1.0
        x = x[None].transpose(0, 3, 1, 2)
        emb = self.arc.run(None, {self._arc_in: x})[0][0]
        n = np.linalg.norm(emb)
        return emb / n if n > 0 else emb

    # ---------- 106 关键点 ----------
    def _landmarks(self, bgr, box):
        x1, y1, x2, y2 = box
        pad = 0.3
        cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
        w, h = x2 - x1, y2 - y1
        s = max(w, h) * (1 + pad)
        src = np.float32([[cx - s / 2, cy - s / 2], [cx + s / 2, cy - s / 2],
                          [cx - s / 2, cy + s / 2], [cx + s / 2, cy + s / 2]])
        dst = np.float32([[0, 0], [192, 0], [0, 192], [192, 192]])
        m = cv2.getPerspectiveTransform(src, dst)
        face = cv2.warpPerspective(bgr, m, (192, 192))
        x = face.astype(np.float32) / 127.5 - 1.0
        x = x[None].transpose(0, 3, 1, 2)
        out = self.landmark.run(None, {self._lm_in: x})[0]
        pts = out.reshape(-1, 2).astype(np.float32)
        # 关键点在 192 裁剪空间，逆变换回原图坐标（m 是 原图->裁剪）。
        m_inv = np.linalg.inv(m)
        return cv2.perspectiveTransform(pts[None], m_inv)[0]

    def analyze(self, bgr):
        h, w = bgr.shape[:2]
        boxes, scores, kps = self._scrfd(bgr)
        faces = []
        order = np.argsort(scores)[::-1][:6]
        for i in order:
            box = boxes[i].astype(np.float32)
            det_score = float(scores[i])
            k5 = kps[i]
            emb = self._arcface(bgr, k5) if det_score > 0.4 else None
            face = {
                "box": box.tolist(),
                "det_score": det_score,
                "landmark5": k5.tolist(),
                "embedding": emb.tolist() if emb is not None else None,
            }
            faces.append(face)
        return faces


def _similarity_transform(src, dst):
    """估计相似变换（旋转+平放+缩放），用于 ArcFace 对齐。"""
    src = np.asarray(src, np.float32)
    dst = np.asarray(dst, np.float32)
    src_mean, dst_mean = src.mean(0), dst.mean(0)
    src_u = src - src_mean
    dst_u = dst - dst_mean
    cov = src_u.T @ dst_u
    U, S, Vt = np.linalg.svd(cov)
    d = np.ones_like(S)
    if np.linalg.det(Vt.T @ U.T) < 0:
        d[-1] = -1
    R = Vt.T @ np.diag(d) @ U.T
    theta = np.arctan2(R[1, 0], R[0, 0])
    cos, sin = math.cos(theta), math.sin(theta)
    scale = float(np.sum(S * d) / (src_u ** 2).sum())
    return np.float32([
        [scale * cos, -scale * sin, dst_mean[0] - scale * (cos * src_mean[0] - sin * src_mean[1])],
        [scale * sin, scale * cos, dst_mean[1] - scale * (sin * src_mean[0] + cos * src_mean[1])],
    ])
