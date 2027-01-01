import CoreGraphics
import Foundation

/// 归一化矩形，原点在左下角，与 Vision 的 boundingBox 一致。
struct NormalizedRect: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var centerX: Double { x + width / 2 }
    var centerY: Double { y + height / 2 }
    var area: Double { max(0, width) * max(0, height) }

    var horizontalPosition: SubjectPosition {
        if centerX < 0.38 { return .left }
        if centerX > 0.62 { return .right }
        return .center
    }

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    init(_ rect: CGRect) {
        self.init(
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            width: Double(rect.width),
            height: Double(rect.height)
        )
    }

    var verticalPosition: SubjectPosition {
        if centerY < 0.38 { return .lower }
        if centerY > 0.62 { return .upper }
        return .center
    }

    /// 主体到最近画面边缘的距离，0…1。
    var edgeMargin: Double {
        min(min(x, 1 - (x + width)), min(y, 1 - (y + height)))
    }

    /// 主体顶部到画面上沿的留白比例。
    var headroom: Double { max(0, 1 - (y + height)) }
}

enum SubjectPosition: String, Codable, Sendable {
    case left = "左"
    case right = "右"
    case center = "中"
    case upper = "上"
    case lower = "下"
}

enum SceneKind: String, Codable, CaseIterable, Sendable {
    case portrait
    case groupPortrait
    case sports
    case event
    case landscape
    case stillLife
    case night
    case backlit
    case document
    case unknown

    var displayName: String {
        switch self {
        case .portrait: return "人像"
        case .groupPortrait: return "合影/多人"
        case .sports: return "体育/动作"
        case .event: return "活动/舞台"
        case .landscape: return "风景/建筑"
        case .stillLife: return "静物/物件"
        case .night: return "夜景/弱光"
        case .backlit: return "逆光"
        case .document: return "文档/截图"
        case .unknown: return "通用"
        }
    }
}

struct CropSuggestion: Codable, Sendable, Identifiable {
    var id: String { "\(ratioLabel)-\(rect.x)-\(rect.y)" }
    let ratioLabel: String
    let rect: NormalizedRect
}

struct CompositionAdvice: Codable, Sendable {
    var subject: NormalizedRect?
    var subjectPosition: String
    var headroom: Double
    var edgeMargin: Double
    var horizonAngle: Double
    var horizonTilted: Bool
    var crops: [CropSuggestion]
    var notes: [String]
}

enum BurstPhase: String, Codable, Sendable {
    case anticipation = "蓄力"
    case peak = "峰值"
    case followThrough = "收势"
    case staticMoment = "静态"
}

struct BurstFrame: Sendable {
    let record: ImageRecord
    let index: Int
    let secondsFromStart: Double
    let motion: Double
    let phase: BurstPhase
    let momentScore: Double
}

struct BurstAnalysis: Sendable {
    let frames: [BurstFrame]
    let peak: BurstFrame?
    /// 建议保留的 1–2 张：峰值帧，以及动作阶段明显不同的次优帧。
    let recommended: [ImageRecord]
    let notes: [String]
}

/// 可解释评分：所有维度都是 0…100，权重归一化后求和。
struct QualityBreakdown: Codable, Sendable {
    var aesthetics = 0.0
    var sharpness = 0.0
    var exposure = 0.0
    var face = 0.0
    var action = 0.0
    var moment = 0.0
    var composition = 0.0
    var color = 0.0
    var noise = 0.0
    var objective = 0.0
    var sceneFit = 0.0
    var personal: Double?
    var final = 0.0

    struct Item: Identifiable {
        var id: String { name }
        let name: String
        let value: Double
        let weight: Double
    }

    func items(for scene: SceneKind) -> [Item] {
        let weights = Scoring.weights(for: scene)
        return [
            Item(name: "美学/构图", value: aesthetics, weight: weights.aesthetics),
            Item(name: "主体清晰度", value: sharpness, weight: weights.sharpness),
            Item(name: "曝光质量", value: exposure, weight: weights.exposure),
            Item(name: "人像质量", value: face, weight: weights.face),
            Item(name: "动作/瞬间", value: action, weight: weights.moment),
            Item(name: "构图建议", value: composition, weight: weights.composition),
            Item(name: "色彩/白平衡", value: color, weight: weights.color),
            Item(name: "噪声控制", value: noise, weight: weights.noise)
        ]
        .filter { $0.weight > 0.001 }
    }
}

struct ScoreExplanation: Codable, Sendable {
    var headline: String
    var positives: [String]
    var negatives: [String]
    var region: NormalizedRect?
    var scene: SceneKind
}

struct ScoringWeights: Codable, Sendable {
    var aesthetics = 0.0
    var sharpness = 0.0
    var exposure = 0.0
    var face = 0.0
    var action = 0.0
    var moment = 0.0
    var composition = 0.0
    var color = 0.0
    var noise = 0.0

    var sum: Double {
        aesthetics + sharpness + exposure + face + moment + composition + color + noise
    }

    func normalized() -> ScoringWeights {
        let total = sum
        guard total > 0.0001 else { return Scoring.weights(for: .unknown) }
        var result = ScoringWeights()
        result.aesthetics = aesthetics / total
        result.sharpness = sharpness / total
        result.exposure = exposure / total
        result.face = face / total
        result.moment = moment / total
        result.composition = composition / total
        result.color = color / total
        result.noise = noise / total
        return result
    }
}

enum Scoring {
    static func weights(for scene: SceneKind) -> ScoringWeights {
        var weights = ScoringWeights()
        switch scene {
        case .portrait:
            weights = ScoringWeights(aesthetics: 0.20, sharpness: 0.18, exposure: 0.12,
                                     face: 0.26, moment: 0.08, composition: 0.10,
                                     color: 0.04, noise: 0.02)
        case .groupPortrait:
            weights = ScoringWeights(aesthetics: 0.18, sharpness: 0.16, exposure: 0.12,
                                     face: 0.30, moment: 0.08, composition: 0.10,
                                     color: 0.04, noise: 0.02)
        case .sports:
            weights = ScoringWeights(aesthetics: 0.14, sharpness: 0.20, exposure: 0.10,
                                     face: 0.10, moment: 0.26, composition: 0.08,
                                     color: 0.04, noise: 0.08)
        case .event:
            weights = ScoringWeights(aesthetics: 0.18, sharpness: 0.18, exposure: 0.14,
                                     face: 0.16, moment: 0.18, composition: 0.08,
                                     color: 0.04, noise: 0.04)
        case .landscape:
            weights = ScoringWeights(aesthetics: 0.26, sharpness: 0.22, exposure: 0.18,
                                     face: 0.0, moment: 0.0, composition: 0.22,
                                     color: 0.08, noise: 0.04)
        case .stillLife:
            weights = ScoringWeights(aesthetics: 0.22, sharpness: 0.26, exposure: 0.18,
                                     face: 0.0, moment: 0.02, composition: 0.18,
                                     color: 0.08, noise: 0.06)
        case .night:
            weights = ScoringWeights(aesthetics: 0.18, sharpness: 0.18, exposure: 0.18,
                                     face: 0.04, moment: 0.08, composition: 0.12,
                                     color: 0.06, noise: 0.16)
        case .backlit:
            weights = ScoringWeights(aesthetics: 0.22, sharpness: 0.18, exposure: 0.24,
                                     face: 0.10, moment: 0.06, composition: 0.12,
                                     color: 0.04, noise: 0.04)
        case .document:
            weights = ScoringWeights(aesthetics: 0.10, sharpness: 0.34, exposure: 0.24,
                                     face: 0.0, moment: 0.0, composition: 0.10,
                                     color: 0.06, noise: 0.16)
        case .unknown:
            weights = ScoringWeights(aesthetics: 0.26, sharpness: 0.24, exposure: 0.18,
                                     face: 0.10, moment: 0.06, composition: 0.10,
                                     color: 0.04, noise: 0.02)
        }
        return weights.normalized()
    }

    /// 场景适配度：照片是否“像这个场景里值得留下的那一类”。
    static func sceneFit(for record: ImageRecord, scene: SceneKind) -> Double {
        var value = 55.0
        switch scene {
        case .portrait, .groupPortrait:
            if record.faceCount > 0 { value += 25 }
            if let face = record.faceQuality { value += (face - 0.5) * 30 }
            if record.eyesClosed { value -= 35 }
            if record.headCutoff { value -= 20 }
        case .sports, .event:
        if let moment = record.momentScore { value += (moment - 50) * 0.42 }
        value += (record.actionScore - 0.5) * 24
            if record.sharpness > 0.55 { value += 12 }
            if record.faceCount > 0, (record.faceQuality ?? 0) > 0.6 { value += 8 }
        case .landscape:
            if record.faceCount == 0 { value += 12 }
            if let angle = record.horizonAngle, abs(angle) > 5 { value -= 18 }
            if record.colorfulness > 0.25 { value += 8 }
        case .night:
            if record.meanLuma < 0.35 { value += 18 }
            if record.noiseEstimate < 0.18 { value += 10 }
        case .backlit:
            if record.highlightClippedFraction > 0.08 { value += 12 }
            if record.shadowClippedFraction > 0.08 { value += 8 }
        case .document:
            if record.isDocument { value += 25 }
            if record.sharpness > 0.6 { value += 10 }
        case .stillLife, .unknown:
            break
        }
        return clamp(value, 0, 100)
    }

    static func evaluate(
        _ record: ImageRecord,
        scene: SceneKind,
        relativeSharpness: Double? = nil,
        personal: Double? = nil
    ) -> QualityBreakdown {
        let weights = weights(for: scene)
        var result = QualityBreakdown()
        result.aesthetics = (record.aesthetics ?? 0.5) * 100
        result.sharpness = (relativeSharpness ?? record.sharpness) * 100
        result.exposure = record.exposure * 100
        result.face = (record.faceQuality ?? (record.faceCount > 0 ? 0.45 : 0.55)) * 100
        result.action = record.actionScore * 100
        result.moment = record.momentScore ?? 50
        result.composition = compositionScore(record.composition)
        result.color = colorScore(record)
        result.noise = clamp(100 - record.noiseEstimate * 220, 0, 100)

        result.objective =
            result.aesthetics * weights.aesthetics
            + result.sharpness * weights.sharpness
            + result.exposure * weights.exposure
            + result.face * weights.face
            + (result.action * 0.55 + result.moment * 0.45) * weights.moment
            + result.composition * weights.composition
            + result.color * weights.color
            + result.noise * weights.noise
        result.sceneFit = sceneFit(for: record, scene: scene)
        result.personal = personal

        // 客观质量是主体；场景适配和个人偏好只做小幅调整，避免把概念混成一个分数。
        if let personal {
            result.final = result.objective * 0.72 + result.sceneFit * 0.13 + personal * 0.15
        } else {
            result.final = result.objective * 0.85 + result.sceneFit * 0.15
        }
        if record.isExcludedFromPicking {
            result.final *= 0.55
        }
        return result
    }

    private static func compositionScore(_ advice: CompositionAdvice?) -> Double {
        guard let advice else { return 55 }
        var value = 60.0
        if advice.subjectPosition == "中" { value += 8 }
        if advice.headroom >= 0.03, advice.headroom <= 0.22 { value += 10 }
        if advice.headroom > 0.35 { value -= 12 }
        if advice.edgeMargin < 0.015 { value -= 18 }
        if advice.edgeMargin > 0.05 { value += 6 }
        if advice.horizonTilted { value -= 15 }
        return clamp(value, 0, 100)
    }

    private static func colorScore(_ record: ImageRecord) -> Double {
        var value = 70.0
        value += (record.saturation - 0.35) * 40
        value += (record.colorfulness - 0.22) * 60
        value -= record.colorCast * 120
        let channelClip = max(record.redClippedFraction,
                              max(record.greenClippedFraction, record.blueClippedFraction))
        value -= channelClip * 90
        return clamp(value, 0, 100)
    }

    static func explanation(for record: ImageRecord, scene: SceneKind) -> ScoreExplanation {
        var positives: [String] = []
        var negatives: [String] = []

        if record.sharpness > 0.62 { positives.append("主体对焦准确") }
        if record.sharpness < 0.35 { negatives.append("主体清晰度偏低") }
        // 摄影专项：主体/眼睛区域清晰度，区分"整张清晰但人眼失焦"
        if record.primaryFaceRect != nil {
            if record.subjectSharpness > 0.60 {
                positives.append("人像主体清晰")
            } else if record.subjectSharpness < 0.42 {
                negatives.append("人像主体对焦不足")
            }
            if record.eyeSharpness < 0.50 {
                negatives.append("人物眼睛对焦偏软")
            }
        }
        // 运动模糊 vs 失焦
        if record.motionBlurScore > 0.55 {
            negatives.append("存在运动模糊")
        }
        if let face = record.faceQuality, face > 0.66 { positives.append("人物表情质量较高") }
        if record.eyesClosed { negatives.append("检测到闭眼") }
        if record.headCutoff { negatives.append("头部贴近画面边缘") }
        if record.exposure > 0.72 { positives.append("曝光控制稳定") }
        // 高光/阴影细节独立验证
        if record.highlightClippedFraction > 0.06, record.highlightDetail < 0.65 {
            negatives.append(record.highlightRecoverable ? "高光损失较大，RAW 可部分恢复" : "高光溢出，细节已丢失")
        } else if record.highlightClippedFraction > 0.06 {
            negatives.append("高光略有损失")
        }
        if record.shadowClippedFraction > 0.12, record.shadowDetail < 0.65 {
            negatives.append(record.shadowRecoverable ? "暗部细节不足，RAW 可部分恢复" : "暗部细节缺失")
        } else if record.shadowClippedFraction > 0.12 {
            negatives.append("暗部细节偏少")
        }
        if record.isDeadWhite { negatives.append("大片死白，缺少细节") }
        if record.isDeadBlack { negatives.append("大片死黑，缺少细节") }
        // 色彩偏移独立验证
        if record.colorShift > 0.35 {
            negatives.append("存在明显偏色，建议调整白平衡")
        }
        if let moment = record.momentScore, moment > 62 { positives.append("捕捉到较强的动作瞬间") }
        if let advice = record.composition {
            if advice.headroom > 0.35 { negatives.append("头顶留白偏多") }
            if advice.edgeMargin < 0.015 { negatives.append("主体贴近画面边缘") }
            if advice.horizonTilted { negatives.append("地平线倾斜 \(Int(advice.horizonAngle.rounded()))°") }
        }
        if record.noiseEstimate > 0.22 { negatives.append("暗部噪声偏高") }
        if record.isRaw, record.highlightRecoverable { positives.append("RAW 高光仍可恢复") }
        if record.isRaw, record.shadowRecoverable { positives.append("RAW 阴影仍可恢复") }

        let headline: String
        if !record.redReasons.isEmpty {
            headline = "建议排除：\(record.redReasonText)"
        } else if record.hasYellowFlag {
            headline = "需要人工确认：\(record.yellowReasonText)"
        } else if let moment = record.momentScore, moment > 62 {
            headline = "建议保留：动作瞬间突出"
        } else if record.sharpness > 0.55, record.exposure > 0.55 {
            headline = "建议保留"
        } else {
            headline = "可保留，但技术质量一般"
        }

        return ScoreExplanation(
            headline: headline,
            positives: positives,
            negatives: negatives,
            region: record.primaryFaceRect ?? record.salientRect,
            scene: scene
        )
    }
}
