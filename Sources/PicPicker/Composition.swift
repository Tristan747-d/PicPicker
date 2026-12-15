import Foundation

enum CompositionAnalyzer {
    static let ratios: [(label: String, value: Double)] = [
        ("3:2", 3.0 / 2.0),
        ("4:5", 4.0 / 5.0),
        ("1:1", 1.0),
        ("16:9", 16.0 / 9.0)
    ]

    static func advice(for record: ImageRecord) -> CompositionAdvice {
        let subject = record.primaryFaceRect ?? record.salientRect
        let horizon = record.horizonAngle ?? 0
        var notes: [String] = []

        if let subject {
            if subject.edgeMargin < 0.015 {
                notes.append("主体贴近画面边缘，裁切时容易切到手脚")
            }
            if subject.headroom > 0.35 {
                notes.append("头顶留白偏多，可考虑上移或裁掉多余空间")
            } else if subject.headroom < 0.02 {
                notes.append("头顶几乎没有留白")
            }
            if subject.horizontalPosition != .center {
                notes.append("主体偏\(subject.horizontalPosition.rawValue)，可利用视线方向留白")
            }
        }
        if abs(horizon) > 3 {
            notes.append("地平线倾斜 \(Int(horizon.rounded()))°，后期可校正")
        }

        let crops = suggestions(subject: subject, aspectRatio: record.aspectRatio)
        return CompositionAdvice(
            subject: subject,
            subjectPosition: subject?.horizontalPosition.rawValue ?? "未检测",
            headroom: subject?.headroom ?? 0,
            edgeMargin: subject?.edgeMargin ?? 0,
            horizonAngle: horizon,
            horizonTilted: abs(horizon) > 5,
            crops: crops,
            notes: notes
        )
    }

    /// 给出只读裁切建议：保持主体完整，尽量让主体落在三分线附近。
    private static func suggestions(subject: NormalizedRect?, aspectRatio: Double) -> [CropSuggestion] {
        guard let subject else { return [] }
        var result: [CropSuggestion] = []
        for (label, ratio) in ratios {
            var width = 1.0
            var height = 1.0 / ratio
            if aspectRatio >= ratio {
                width = height * aspectRatio
            } else {
                height = width / aspectRatio
            }
            // 让主体完整落在框内，并保留少量呼吸空间。
            let margin = 0.06
            let desiredWidth = max(subject.width + margin * 2, width * 0.45)
            let desiredHeight = max(subject.height + margin * 2, height * 0.45)
            var cropWidth = max(desiredWidth, desiredHeight * ratio)
            var cropHeight = cropWidth / ratio
            if cropWidth > 1 { cropWidth = 1; cropHeight = cropWidth / ratio }
            if cropHeight > 1 { cropHeight = 1; cropWidth = cropHeight * ratio }

            var x = subject.centerX - cropWidth * 0.42
            var y = subject.centerY - cropHeight * 0.45
            x = min(max(0, x), 1 - cropWidth)
            y = min(max(0, y), 1 - cropHeight)
            let rect = NormalizedRect(x: x, y: y, width: cropWidth, height: cropHeight)
            if rect.area < 0.12 { continue }
            result.append(CropSuggestion(ratioLabel: label, rect: rect))
        }
        return result
    }
}

enum SceneClassifier {
    /// Vision 主请求之后先给出粗分类；像素指标到位后再细化。
    static func classify(
        faceCount: Int,
        faceQuality: Double?,
        isDocument: Bool,
        horizonAngle: Double?
    ) -> SceneKind {
        if isDocument { return .document }
        if faceCount >= 3 { return .groupPortrait }
        if faceCount > 0 {
            if let quality = faceQuality, quality > 0.55 { return .portrait }
            return .event
        }
        if horizonAngle != nil { return .landscape }
        return .unknown
    }

    static func refine(_ initial: SceneKind, for record: ImageRecord) -> SceneKind {
        // 颁奖台背景的大屏/横幅会被文档分割误判；画面里有人脸时不按文档处理。
        if record.isDocument, record.faceCount == 0 { return .document }

        let mean = record.meanLuma
        let highClip = record.highlightClippedFraction
        let lowClip = record.shadowClippedFraction
        let actionCamera = (record.shutterSeconds ?? 1) <= 1.0 / 250.0

        if mean < 0.30, record.noiseEstimate > 0.10 || (record.iso ?? 0) >= 3200 {
            return .night
        }
        if highClip > 0.10, lowClip > 0.06 {
            return .backlit
        }
        if record.faceCount > 0 {
            if record.faceCount >= 3 { return .groupPortrait }
            if actionCamera || record.sharpness > 0.58 { return .sports }
            return initial == .event ? .event : .portrait
        }
        if initial == .landscape || (record.horizonAngle != nil && record.faceCount == 0) {
            return .landscape
        }
        if record.meanLuma > 0.35, record.meanLuma < 0.8,
           record.colorfulness > 0.18, record.sharpness > 0.45 {
            return .stillLife
        }
        return initial
    }

    /// 用系统 `ClassifyImageRequest` 的标签细化场景；只在置信度够高时覆盖粗分类。
    static func apply(labels: [String], to scene: SceneKind, record: ImageRecord) -> SceneKind {
        guard !labels.isEmpty else { return scene }
        if record.isDocument, record.faceCount == 0 { return .document }
        let joined = labels.joined(separator: " ").lowercased()
        let hasFace = record.faceCount > 0
        if joined.contains("sport") || joined.contains("athlet") || joined.contains("running")
            || joined.contains("basketball") || joined.contains("volleyball") || joined.contains("soccer") {
            return hasFace ? .sports : .event
        }
        if joined.contains("wedding") || joined.contains("ceremony") || joined.contains("concert")
            || joined.contains("stage") || joined.contains("audience") {
            return .event
        }
        if joined.contains("landscape") || joined.contains("mountain") || joined.contains("sky")
            || joined.contains("building") || joined.contains("architecture") || joined.contains("city") {
            return hasFace ? .event : .landscape
        }
        if joined.contains("portrait") || joined.contains("selfie") {
            return hasFace ? (record.faceCount >= 3 ? .groupPortrait : .portrait) : scene
        }
        if joined.contains("food") || joined.contains("still life") || joined.contains("product") {
            return .stillLife
        }
        return scene
    }
}
