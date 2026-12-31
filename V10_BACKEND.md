# PicPicker V10 — 筛图魔方方案后端

V10 把视觉分析层从 Apple Vision 换成筛图魔方方案的本地 Python 后端
（FastAPI + ONNX Runtime CoreML EP），保留原有评分/分组/选片逻辑。

## 架构

- `backend/face.py`：SCRFD 人脸检测 + ArcFace 嵌入 + 2d106 关键点，模型来自
  `/Applications/筛图魔方.app/.../models`，用 `onnxruntime-silicon` 的 CoreML EP。
- `backend/photo.py`：8×8 DCT 感知哈希（phash）、汉明距离、连拍分组。
- `backend/server.py`：FastAPI 服务，端口 `127.0.0.1:8791`，`/health`、`/analyze`。
- `Sources/PicPicker/BackendClient.swift`：把 CGImage 编码为 JPEG 发给后端，
  用返回的 JSON 回填 `ImageRecord` 视觉字段；后端不可用时静默回退 Apple Vision。
- `Sources/PicPicker/Analyzer.swift`：`analyze()` 里后端可用时跳过 `visionMetrics`。

## 启用

```zsh
# 1. 启动后端
python3 backend/server.py &
# 2. V10 扫描（--backend 打开后端加速）
./picpicker --folder <目录> --dry-run --json --no-people --backend
```

`--backend-endpoint <地址>` 可改后端地址（默认 `http://127.0.0.1:8791`）。

## 测速（M5，2026艺术节导出 JPG）

| 模式 | 单张 | 24 张 | 100 张 |
|---|---|---|---|
| V8.0.2（纯 Apple Vision） | ~9.7 s | 超时 >120 s | 未完成 |
| V10 `--backend`（ONNX CoreML） | ~61 ms | 1.5 s | 6.1 s |

**提速约 160×**。后端单张人脸推理约 49 ms（CoreML EP）。

## 精度

- 曝光/色调：V10 与 V8.0.2 完全一致（同一套 Swift 像素层指标）。
- 人脸：V10 后端 SCRFD 比 Apple Vision 更敏感，检出张数更多（大合照场景）。
- 清晰度：V10 用人脸区域拉普拉斯，V8 用 Vision 显著性区域，量级一致。
