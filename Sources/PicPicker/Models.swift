import CoreGraphics
import Foundation
import Vision

/// 界面标题里的版本号只从 Info.plist 读，避免发版时散落在各处的字符串漏改。
/// 命令行直接运行时没有 bundle 版本，退回源码里的默认值。
enum AppVersion {
    /// 与 `build_app.sh` 的 `VERSION` 保持一致；只影响未打包运行时的显示。
    private static let fallback = "8.0.2"

    static let displayName: String = {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let resolved = (version?.isEmpty == false) ? version! : fallback
        return "Picpicker选片 V\(resolved)"
    }()
}

struct Options {
    var folder: URL?
    var threshold: Double = 0.28
    var apply: Bool = false
    var dryRun: Bool = false
    var json: Bool = false
    var undo: Bool = false
    var preferRaw: Bool = false
    var globalBlur: Bool = false
    var isoLimit: Int = 16_000
    var blurRatio: Double = 0.50
    var eyeRatio: Double = 0.20
    var vlmEndpoint: URL?
    var vlmModel: String = "default"
    var vlmPairs: Bool = false
    var vlmReview: Bool = false
    var dumpPairsPath: String?
    var profilePath: String?
    var videoPath: String?
    var videoFPS: Double?
    var videoJSON = false
    var videoNote: String?
    /// 轻量模式：关掉人像分组、文档文字识别与镜片污渍检测。
    var noPeople = false
    /// V10：启用筛图魔方方案后端（SCRFD + ArcFace + phash，ONNX CoreML EP）。
    var backend = false
    /// 后端地址，默认 http://127.0.0.1:8791。
    var backendEndpoint: String = BackendClient.defaultEndpoint
    var showHelp: Bool = false
    /// 强制使用 SwiftUI 图形界面（Finder 双击时会自动进入）。
    var gui = false
    /// 清空当前文件夹的分析缓存与项目记录。
    var clearCache = false
    /// 只导出 XMP sidecar，不修改照片。
    var exportXMP = false
    /// 只输出统计 JSON，不进入审阅。
    var statistics = false

    static let usage = """
    用法: picpicker [选项]

      --folder <路径>     递归处理指定文件夹及其子文件夹（跳过选择框）
      --threshold <数值>  分组严格度，越小越严格，默认 0.28
      --iso-limit <数值>  JPG 高 ISO 红标阈值，默认 16000
      --blur-ratio <数值> 虚焦相对阈值，默认 0.50（越小越严格）
      --eye-ratio <数值>  闭眼 EAR 阈值，默认 0.20（越小越严格）
      --apply             识别完成后自动执行，无需确认
      --dry-run           只分析并输出计划，不修改任何文件
      --json              与 --dry-run 一起使用，输出机器可读 JSON
      --undo              撤销本文件夹上一次重命名
      --prefer-raw        同名的 RAW+JPG 只分析 RAW，JPG 跟随 RAW 一起改名
      --global-blur       关闭按机型的虚焦校准，改用全批中位数
      --vlm <地址>        用本机视觉模型复核拿不准的照片对，例如 http://127.0.0.1:8080/v1
      --vlm-model <名称>  视觉模型的模型名，默认 default
      --vlm-pairs         额外让视觉模型复核“拿不准的重复候选”（较慢）
      --vlm-review        初筛后用本机视觉模型给组内审阅建议（不改变自动分组）
      --dump-pairs <文件> 导出候选照片对的像素特征（离线标定用，不改文件）
      --profile <文件>    使用指定的分组参数 JSON（默认 ~/.config/picpicker/grouping.json）
      --video <路径>      逐帧分析视频（Vision VideoProcessor），挑封面帧；只读，不动文件
      --fps <数值>        --video 时每秒评分的帧数，不给则每 2 秒一帧；0 = 每帧都评分
      --video-json        --video 时输出机器可读 JSON（含逐帧分数）
      --video-note <文件> --video 时把封面帧时间点写进文件（供 ffmpeg -ss 使用）
      --gui               打开图形界面（Finder 双击 .app 时自动使用）
      --no-people         轻量模式：跳过人像分组、文档文字识别与镜片污渍检测
      --backend           V10：启用筛图魔方方案后端（SCRFD+ArcFace+phash，ONNX CoreML EP）加速视觉层
      --backend-endpoint <地址>  后端地址，默认 http://127.0.0.1:8791
      --clear-cache       清空当前文件夹的分析缓存与项目记录
      --export-xmp        分析后为照片写入 XMP sidecar（星级/颜色标签），不改原图
      --stats             输出统计 JSON（需与 --folder 一起使用）
      -h, --help          显示帮助
    """

    static func parse(_ args: [String]) -> Options {
        var options = Options()
        var index = 1

        func nextValue(_ name: String) -> String? {
            guard index + 1 < args.count else {
                FileHandle.standardError.write(Data("缺少参数值: \(name)\n".utf8))
                return nil
            }
            index += 1
            return args[index]
        }

        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--folder", "-f":
                if let value = nextValue(arg) {
                    options.folder = URL(
                        fileURLWithPath: (value as NSString).expandingTildeInPath
                    ).standardizedFileURL
                }
            case "--threshold", "-t":
                if let value = nextValue(arg), let number = Double(value) {
                    options.threshold = min(0.95, max(0.05, number))
                }
            case "--iso-limit":
                if let value = nextValue(arg), let number = Int(value), number > 0 {
                    options.isoLimit = number
                }
            case "--blur-ratio":
                if let value = nextValue(arg), let number = Double(value) {
                    options.blurRatio = min(0.95, max(0.10, number))
                }
            case "--eye-ratio":
                if let value = nextValue(arg), let number = Double(value) {
                    options.eyeRatio = min(0.45, max(0.05, number))
                }
            case "--apply", "-y":
                options.apply = true
            case "--dry-run":
                options.dryRun = true
            case "--json":
                options.json = true
            case "--undo":
                options.undo = true
            case "--prefer-raw":
                options.preferRaw = true
            case "--global-blur":
                options.globalBlur = true
            case "--vlm":
                if let value = nextValue(arg) {
                    options.vlmEndpoint = VisionAssist.normalizeEndpoint(value)
                    if options.vlmEndpoint == nil {
                        FileHandle.standardError.write(Data("无效的 --vlm 地址: \(value)\n".utf8))
                    }
                }
            case "--vlm-model":
                if let value = nextValue(arg), !value.isEmpty {
                    options.vlmModel = value
                }
            case "--vlm-pairs":
                options.vlmPairs = true
            case "--vlm-review":
                options.vlmReview = true
            case "--dump-pairs":
                if let value = nextValue(arg) {
                    options.dumpPairsPath = (value as NSString).expandingTildeInPath
                }
            case "--profile":
                if let value = nextValue(arg) {
                    options.profilePath = (value as NSString).expandingTildeInPath
                }
            case "--video":
                if let value = nextValue(arg) {
                    options.videoPath = (value as NSString).expandingTildeInPath
                }
            case "--fps":
                if let value = nextValue(arg), let number = Double(value), number >= 0 {
                    options.videoFPS = number
                }
            case "--video-json":
                options.videoJSON = true
            case "--video-note":
                if let value = nextValue(arg) {
                    options.videoNote = value
                }
            case "--no-people":
                options.noPeople = true
            case "--backend":
                options.backend = true
            case "--backend-endpoint":
                if let value = nextValue(arg) {
                    options.backendEndpoint = value
                }
            case "--gui":
                options.gui = true
            case "--clear-cache":
                options.clearCache = true
            case "--export-xmp":
                options.exportXMP = true
            case "--stats":
                options.statistics = true
            case "-h", "--help":
                options.showHelp = true
            default:
                if !arg.hasPrefix("-"), options.folder == nil {
                    options.folder = URL(
                        fileURLWithPath: (arg as NSString).expandingTildeInPath
                    ).standardizedFileURL
                } else {
                    FileHandle.standardError.write(Data("未知参数: \(arg)\n".utf8))
                }
            }
            index += 1
        }
        return options
    }
}

final class ImageRecord: @unchecked Sendable {
    let url: URL
    let originalName: String

    var featurePrint: FeaturePrintObservation?
    /// 内容近似判定的像素级签名：缩略亮度 + 梯度图。
    var signature: ThumbnailSignature?
    var dHash: UInt64?
    /// V10 后端（筛图魔方方案）完成视觉分析的标记：后端路径不产生 Apple Vision
    /// 的 featurePrint，用该标记让记录同样通过 `isAnalyzed` 门槛，聚类回退到 dHash。
    var backendAnalyzed = false
    var aesthetics: Double?
    var isUtility = false
    var sharpness = 0.0
    var sharpnessRaw = 0.0
    var exposure = 0.5
    var meanLuma = 0.5
    var luminanceStd = 0.0
    var clippedFraction = 0.0
    var shadowClippedFraction = 0.0
    var highlightClippedFraction = 0.0
    var faceQuality: Double?
    var faceCount = 0
    var iso: Int?
    var isJPG = false
    var isRaw = false
    var camera: String?
    var lens: String?
    var shutterSeconds: Double?
    var aperture: Double?
    var focalLength: Double?
    var exposureBiasEV: Double?
    var pixelWidth = 0
    var pixelHeight = 0
    var aspectRatio: Double = 4.0 / 3.0
    /// 与 RAW 同名的 JPG：不单独分析，跟随 RAW 一起改名。
    var companionOf: ImageRecord?
    /// 彩色通道签名，用于补充灰度结构比对。
    var colorSignature: ColorSignature?
    var isBlurry = false
    var captureDate: Date?
    var sequenceKey: String?
    var sequenceNumber: Int?
    var eyesClosed = false
    var headCutoff = false
    var eyesClosedScore: Double?
    var horizonAngle: Double?
    var isDocument = false
    /// `DetectLensSmudgeRequest` 给出的镜片污渍置信度；旧系统上为 nil。
    var smudgeConfidence: Double?
    /// 新版文档识别里文字覆盖画面的比例；旧系统上为 nil。
    var documentTextArea: Double?
    var redReasons: [String] = []
    var yellowReasons: [String] = []
    var score = 0.0
    /// 最终排序分（0…1）；由 `breakdown.final` 归一化而来。
    var groupID: Int?
    /// 人像分组编号（同一类主体为同一个号）；只用于审阅展示，不参与重命名。
    var personID: Int?
    /// 这张照片里检测到的人脸数量（已剔除误检）。
    var personFaceCount: Int?
    var targetName: String?
    var distanceToBest: Double?
    var blackClippedFraction = 0.0
    var whiteClippedFraction = 0.0
    /// 局部死黑/死白：过曝或欠曝后仍无结构的大片区域。
    var isDeadBlack = false
    var isDeadWhite = false
    /// RAW 高光/阴影在 -3 EV / +3 EV 下仍有结构，说明还有可恢复空间。
    var highlightRecoverable = false
    var shadowRecoverable = false
    /// 色彩统计：饱和度、色彩丰富度、通道裁切与灰世界白平衡偏差。
    var saturation = 0.0
    var colorfulness = 0.0
    var colorCast = 0.0
    var redClippedFraction = 0.0
    var greenClippedFraction = 0.0
    var blueClippedFraction = 0.0
    /// 低梯度区域的高频残差估计；高 ISO 或暗部提亮后更容易升高。
    var noiseEstimate = 0.0
    /// 主体/人脸归一化矩形（原点左下角，Vision 约定）。
    var salientRect: NormalizedRect?
    var primaryFaceRect: NormalizedRect?
    /// 场景与构图分析。
    var scene: SceneKind = .unknown
    var composition: CompositionAdvice?
    /// 连拍中的动作阶段与瞬间分。
    var burstPhase: BurstPhase?
    var momentScore: Double?
    /// 动作强度（0…1）：主体区域梯度与运动模糊的折中，由连拍时序进一步校准。
    var actionScore = 0.5
    /// 三层评分：客观质量、场景适配、个人偏好；`score` 是最终排序分。
    var breakdown: QualityBreakdown?
    var objectiveScore = 0.0
    var sceneFitScore = 0.0
    var personalScore: Double?
    var selectionScore = 0.0
    var scoreExplanation: ScoreExplanation?
    /// 审阅阶段手动排除：不参与重命名，也不写入任何标签。
    var isUserExcluded = false
    /// 用户明确保留照片时，略过红/黄标与虚焦自动处理。
    var isUserKept = false
    /// 审阅阶段手动指定为组内最佳。
    var isUserWinner = false
    /// 人工星级 0…5；0 表示未评星。星级不参与自动分组和选优。
    var rating = 0
    /// 本地视觉模型在审阅阶段给出的组内建议；只供手动采纳，不参与初筛分组。
    var visionSuggestion: String?
    /// 同名的另一个文件（异目录或异格式），用于提示跨目录/RAW-JPG 关联。
    var relatedFileName: String?
    var error: String?
    var relativeDirectory = ""

    init(url: URL) {
        self.url = url
        self.originalName = url.lastPathComponent
        self.isRaw = Self.rawExtensions.contains(url.pathExtension.lowercased())
        self.isJPG = Self.jpegExtensions.contains(url.pathExtension.lowercased())
    }

    static let rawExtensions: Set<String> = [
        "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "pef", "srw", "nrw", "rwl", "3fr", "erf"
    ]
    static let jpegExtensions: Set<String> = ["jpg", "jpeg", "jpe"]

    var isAnalyzed: Bool {
        featurePrint != nil || backendAnalyzed
    }

    var isHighISOJPG: Bool {
        isJPG && (iso ?? 0) > Preprocess.isoLimit
    }

    var hasYellowFlag: Bool {
        eyesClosed || headCutoff
    }

    /// 红标照片不参与重复检测和选片；黄标照片照常参与。
    var isExcludedFromPicking: Bool {
        isHighISOJPG || !redReasons.isEmpty || isDeadWhite || isDeadBlack
    }

    var redReasonText: String {
        redReasons.joined(separator: "、")
    }

    var yellowReasonText: String {
        yellowReasons.joined(separator: "、")
    }

    /// 虚焦校准分组：同一机型、同一镜头的照片亮度与锐度口径一致。
    var calibrationGroup: String {
        let body = camera ?? "unknown"
        let optic = lens ?? "unknown"
        return "\(body)|\(optic)|\(isRaw ? "raw" : "8bit")"
    }

    /// RAW+JPG 同名配对里的 JPG：不单独分析，跟随 RAW 一起改名。
    var isCompanion: Bool { companionOf != nil }

    /// 相对根目录的原始路径，例如 `2026-11-11/Day2/DSC3345.jpg`
    var sortKey: String {
        relativeDirectory.isEmpty ? originalName : "\(relativeDirectory)/\(originalName)"
    }

    /// 重命名后相对根目录的路径，用于界面和报告展示
    var plannedDisplayPath: String {
        let name = targetName ?? originalName
        return relativeDirectory.isEmpty ? name : "\(relativeDirectory)/\(name)"
    }
}

struct PhotoGroup: @unchecked Sendable {
    var id: Int
    var records: [ImageRecord]
    var winner: ImageRecord
    /// 组内相对最佳；人工改选后 `winner` 变了，这里仍保留原始推荐。
    var recommendedWinner: ImageRecord?
    /// 分组时冻结的所有成员，用于判断组是否已处理；与审阅中隐藏的成员无关。
    var originalRecords: [ImageRecord] = []
    /// 无重复照片的审阅批次，不属于像素重复组。
    var isReviewBatch: Bool = false
    /// 连拍时序分析结果；只在真正像连拍的组上计算。
    var burstAnalysis: BurstAnalysis?
    /// 分组完成时的成员顺序；审阅阶段的排除/恢复不改动版面。
    var layoutOrder: [ObjectIdentifier] = []

    init(id: Int, records: [ImageRecord], winner: ImageRecord) {
        self.id = id
        self.records = records
        self.winner = winner
        self.recommendedWinner = winner
        self.originalRecords = records
        self.layoutOrder = records.map(ObjectIdentifier.init)
    }

    var sortedRecords: [ImageRecord] {
        guard !layoutOrder.isEmpty else {
            return records.sorted { naturalCompare($0.originalName, $1.originalName) }
        }
        let positions = Dictionary(uniqueKeysWithValues: layoutOrder.enumerated().map { ($1, $0) })
        return records.sorted {
            let lhs = positions[ObjectIdentifier($0)] ?? Int.max
            let rhs = positions[ObjectIdentifier($1)] ?? Int.max
            return lhs == rhs
                ? naturalCompare($0.originalName, $1.originalName)
                : lhs < rhs
        }
    }

    /// 组内成员是否来自同一目录、同一文件名前缀，且编号连续（允许少量缺号）。
    var isBurst: Bool {
        guard records.count > 1,
              let key = records.first?.sequenceKey,
              records.allSatisfy({ $0.sequenceKey == key }) else {
            return false
        }
        let numbers = records.compactMap(\.sequenceNumber).sorted()
        guard numbers.count == records.count, let first = numbers.first, let last = numbers.last else {
            return false
        }
        return (last - first) <= max(2, (numbers.count - 1) * 3)
    }
}

/// 用于像素级复核的小图签名。特征指纹只能判断“同一个场景”，
/// 这里的亮度/梯度相关性才能区分“同一个瞬间”。
struct ThumbnailSignature: Codable, Sendable {
    static let side = 96
    static let coarseSide = 24

    let luma: [UInt8]
    let edge: [UInt8]
    /// 粗对齐用小图：比 96×96 快 16 倍，先把平移量找出来。
    let coarse: [UInt8]
}

/// 小尺寸的彩色通道签名；只在最终像素复核阶段参与比较。
struct ColorSignature: Codable, Sendable {
    static let side = 48
    let red: [UInt8]
    let green: [UInt8]
    let blue: [UInt8]
}

struct AnalysisSummary {
    var totalFound: Int = 0
    var analyzed: Int = 0
    var skipped: Int = 0
    var isoFlagged: Int = 0
    var redFlagged: Int = 0
    var yellowFlagged: Int = 0
    var people: Int = 0
    var deadBlack: Int = 0
    var deadWhite: Int = 0
    var rawCompanions: Int = 0
    var blurry: Int = 0
    var pickable: Int = 0
    var groups: Int = 0
    var groupedPhotos: Int = 0
}

enum Preprocess {
    static var isoLimit = 16_000
    static let blurryFolderName = "虚焦"
    static var blurRelativeCutoff = 0.50
    static let blurRawCap = 6.0
    static let blurMinimumDetail = 0.10
    static let blurMinimumRaw = 0.5
    static var eyeClosedRatio = 0.20
    static let eyeClosedMinimumFaceHeight = 0.06
    static let headCutoffMargin = 0.08
    static let horizonMaxAngle = 35.0
    static let eyeMaxYawDegrees = 25.0
    static let extremeOverexposureLuma = 0.92
    static let extremeUnderexposureLuma = 0.08
    static let extremeExposureClipped = 0.62
    /// 文字覆盖画面的比例达到这里才判“文档/截图”，避免把招牌、路牌当文档。
    static let documentTextArea = 0.05
    /// 镜片污渍置信度阈值。偏保守：拿真实数据校准后再调。
    static let smudgeConfidence = 0.70
}

enum Stage: Equatable {
    case menu
    case scanning
    case analyzing
    case grouping
    case reviewing
    case applying
    case finished
    case failed(String)
}

func naturalCompare(_ lhs: String, _ rhs: String) -> Bool {
    lhs.compare(rhs, options: [.numeric, .caseInsensitive, .widthInsensitive]) == .orderedAscending
}

func clamp(_ value: Double, _ lower: Double = 0, _ upper: Double = 1) -> Double {
    min(upper, max(lower, value))
}

func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let middle = sorted.count / 2
    if sorted.count % 2 == 0 {
        return (sorted[middle - 1] + sorted[middle]) / 2
    }
    return sorted[middle]
}

func parseFilenameSequence(_ filename: String) -> (prefix: String, number: Int)? {
    var name = (filename as NSString).deletingPathExtension
    // 忽略上一次运行写入的组号前缀，例如 "12-DSC3345"
    if let dash = name.firstIndex(of: "-") {
        let prefix = name[..<dash]
        if !prefix.isEmpty, prefix.allSatisfy(\.isNumber) {
            name = String(name[name.index(after: dash)...])
        }
    }

    let characters = Array(name)
    var runs: [(start: Int, end: Int, value: Int)] = []
    var index = 0
    while index < characters.count {
        guard characters[index].isNumber else {
            index += 1
            continue
        }
        let start = index
        while index < characters.count, characters[index].isNumber {
            index += 1
        }
        if index - start >= 3, let value = Int(String(characters[start..<index])) {
            runs.append((start, index, value))
        }
    }
    guard let run = runs.last else { return nil }

    var prefix = String(characters[..<run.start])
    while let last = prefix.last, "-_. ".contains(last) {
        prefix.removeLast()
    }
    return (prefix.lowercased(), run.value)
}
