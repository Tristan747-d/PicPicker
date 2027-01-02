import CryptoKit
import Vision
import Foundation

/// 单张照片可持久化的分析结果。只保存与选片有关的数据，
/// 不保存文件句柄、伴随关系等运行时状态。
struct CachedImageAnalysis: Codable, Sendable {
    var version = AnalysisCacheStore.schemaVersion
    var relativePath: String
    var size: Int64
    var modified: Double
    var featurePrint: FeaturePrintObservation?
    var signature: ThumbnailSignature?
    var colorSignature: ColorSignature?
    var dHash: UInt64?
    var backendAnalyzed = false
    var aesthetics: Double?
    var isUtility = false
    var sharpness = 0.0
    var sharpnessRaw = 0.0
    /// V11 摄影专项指标：主体/眼睛清晰度、运动模糊、高光/暗部细节、色彩偏移。
    var subjectSharpness = 0.0
    var subjectSharpnessRaw = 0.0
    var eyeSharpness = 0.0
    var motionBlurScore = 0.0
    var highlightDetail = 0.5
    var shadowDetail = 0.5
    var colorShift = 0.0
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
    var isBlurry = false
    var captureDate: Date?
    var eyesClosed = false
    var headCutoff = false
    var eyesClosedScore: Double?
    var horizonAngle: Double?
    var isDocument = false
    var smudgeConfidence: Double?
    var documentTextArea: Double?
    var redReasons: [String] = []
    var yellowReasons: [String] = []
    var score = 0.0
    var objectiveScore = 0.0
    var sceneFitScore = 0.0
    var selectionScore = 0.0
    var blackClippedFraction = 0.0
    var whiteClippedFraction = 0.0
    var isDeadBlack = false
    var isDeadWhite = false
    var highlightRecoverable = false
    var shadowRecoverable = false
    var saturation = 0.0
    var colorfulness = 0.0
    var colorCast = 0.0
    var redClippedFraction = 0.0
    var greenClippedFraction = 0.0
    var blueClippedFraction = 0.0
    var noiseEstimate = 0.0
    var salientRect: NormalizedRect?
    var primaryFaceRect: NormalizedRect?
    var scene: SceneKind = .unknown
    var composition: CompositionAdvice?
    var burstPhase: BurstPhase?
    var momentScore: Double?
    var actionScore = 0.5
    var breakdown: QualityBreakdown?
    var scoreExplanation: ScoreExplanation?
}

extension ImageRecord {
    func cacheSnapshot(relativeTo folder: URL? = nil) -> CachedImageAnalysis? {
        guard isAnalyzed else { return nil }
        // 后端路径没有 featurePrint，但只要有签名/dHash 或 backendAnalyzed 即可持久化。
        guard backendAnalyzed || (featurePrint != nil && signature != nil) else { return nil }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        guard size > 0, modified > 0 else { return nil }
        return CachedImageAnalysis(
            relativePath: folder.map { relativePath(of: url, in: $0) } ?? sortKey,
            size: size,
            modified: modified,
            featurePrint: featurePrint,
            signature: signature,
            colorSignature: colorSignature,
            dHash: dHash,
            backendAnalyzed: backendAnalyzed,
            aesthetics: aesthetics,
            isUtility: isUtility,
            sharpness: sharpness,
            sharpnessRaw: sharpnessRaw,
            subjectSharpness: subjectSharpness,
            subjectSharpnessRaw: subjectSharpnessRaw,
            eyeSharpness: eyeSharpness,
            motionBlurScore: motionBlurScore,
            highlightDetail: highlightDetail,
            shadowDetail: shadowDetail,
            colorShift: colorShift,
            exposure: exposure,
            meanLuma: meanLuma,
            luminanceStd: luminanceStd,
            clippedFraction: clippedFraction,
            shadowClippedFraction: shadowClippedFraction,
            highlightClippedFraction: highlightClippedFraction,
            faceQuality: faceQuality,
            faceCount: faceCount,
            iso: iso,
            isJPG: isJPG,
            isRaw: isRaw,
            camera: camera,
            lens: lens,
            shutterSeconds: shutterSeconds,
            aperture: aperture,
            focalLength: focalLength,
            exposureBiasEV: exposureBiasEV,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            aspectRatio: aspectRatio,
            isBlurry: isBlurry,
            captureDate: captureDate,
            eyesClosed: eyesClosed,
            headCutoff: headCutoff,
            eyesClosedScore: eyesClosedScore,
            horizonAngle: horizonAngle,
            isDocument: isDocument,
            smudgeConfidence: smudgeConfidence,
            documentTextArea: documentTextArea,
            redReasons: redReasons,
            yellowReasons: yellowReasons,
            score: score,
            objectiveScore: objectiveScore,
            sceneFitScore: sceneFitScore,
            selectionScore: selectionScore,
            blackClippedFraction: blackClippedFraction,
            whiteClippedFraction: whiteClippedFraction,
            isDeadBlack: isDeadBlack,
            isDeadWhite: isDeadWhite,
            highlightRecoverable: highlightRecoverable,
            shadowRecoverable: shadowRecoverable,
            saturation: saturation,
            colorfulness: colorfulness,
            colorCast: colorCast,
            redClippedFraction: redClippedFraction,
            greenClippedFraction: greenClippedFraction,
            blueClippedFraction: blueClippedFraction,
            noiseEstimate: noiseEstimate,
            salientRect: salientRect,
            primaryFaceRect: primaryFaceRect,
            scene: scene,
            composition: composition,
            burstPhase: burstPhase,
            momentScore: momentScore,
            actionScore: actionScore,
            breakdown: breakdown,
            scoreExplanation: scoreExplanation
        )
    }

    func restore(from cached: CachedImageAnalysis) {
        featurePrint = cached.featurePrint
        signature = cached.signature
        colorSignature = cached.colorSignature
        dHash = cached.dHash
        backendAnalyzed = cached.backendAnalyzed
        aesthetics = cached.aesthetics
        isUtility = cached.isUtility
        sharpness = cached.sharpness
        sharpnessRaw = cached.sharpnessRaw
        subjectSharpness = cached.subjectSharpness
        subjectSharpnessRaw = cached.subjectSharpnessRaw
        eyeSharpness = cached.eyeSharpness
        motionBlurScore = cached.motionBlurScore
        highlightDetail = cached.highlightDetail
        shadowDetail = cached.shadowDetail
        colorShift = cached.colorShift
        exposure = cached.exposure
        meanLuma = cached.meanLuma
        luminanceStd = cached.luminanceStd
        clippedFraction = cached.clippedFraction
        shadowClippedFraction = cached.shadowClippedFraction
        highlightClippedFraction = cached.highlightClippedFraction
        faceQuality = cached.faceQuality
        faceCount = cached.faceCount
        iso = cached.iso
        isJPG = cached.isJPG
        isRaw = cached.isRaw
        camera = cached.camera
        lens = cached.lens
        shutterSeconds = cached.shutterSeconds
        aperture = cached.aperture
        focalLength = cached.focalLength
        exposureBiasEV = cached.exposureBiasEV
        pixelWidth = cached.pixelWidth
        pixelHeight = cached.pixelHeight
        aspectRatio = cached.aspectRatio
        isBlurry = cached.isBlurry
        captureDate = cached.captureDate
        eyesClosed = cached.eyesClosed
        headCutoff = cached.headCutoff
        eyesClosedScore = cached.eyesClosedScore
        horizonAngle = cached.horizonAngle
        isDocument = cached.isDocument
        smudgeConfidence = cached.smudgeConfidence
        documentTextArea = cached.documentTextArea
        redReasons = cached.redReasons
        yellowReasons = cached.yellowReasons
        score = cached.score
        objectiveScore = cached.objectiveScore
        sceneFitScore = cached.sceneFitScore
        selectionScore = cached.selectionScore
        blackClippedFraction = cached.blackClippedFraction
        whiteClippedFraction = cached.whiteClippedFraction
        isDeadBlack = cached.isDeadBlack
        isDeadWhite = cached.isDeadWhite
        highlightRecoverable = cached.highlightRecoverable
        shadowRecoverable = cached.shadowRecoverable
        saturation = cached.saturation
        colorfulness = cached.colorfulness
        colorCast = cached.colorCast
        redClippedFraction = cached.redClippedFraction
        greenClippedFraction = cached.greenClippedFraction
        blueClippedFraction = cached.blueClippedFraction
        noiseEstimate = cached.noiseEstimate
        salientRect = cached.salientRect
        primaryFaceRect = cached.primaryFaceRect
        scene = cached.scene
        composition = cached.composition
        burstPhase = cached.burstPhase
        momentScore = cached.momentScore
        actionScore = cached.actionScore
        breakdown = cached.breakdown
        scoreExplanation = cached.scoreExplanation
        relativeDirectory = (cached.relativePath as NSString).deletingLastPathComponent
        if relativeDirectory == "." { relativeDirectory = "" }
    }
}

enum ProjectPaths {
    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PicPicker", isDirectory: true)
    }

    static func key(for folder: URL) -> String {
        let path = folder.standardizedFileURL.path
        let digest = SHA256.hash(data: Data(path.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(24).description
    }

    static func cacheDirectory(for folder: URL) -> URL {
        root.appendingPathComponent("cache", isDirectory: true)
            .appendingPathComponent(key(for: folder), isDirectory: true)
    }

    static func projectURL(for folder: URL) -> URL {
        root.appendingPathComponent("projects", isDirectory: true)
            .appendingPathComponent("\(key(for: folder)).json")
    }
}

/// 分析结果缓存：目录级一份，按相对路径 + 大小 + 修改时间校验。
/// 使用二进制 plist，缩略签名不会膨胀成巨大的 JSON 数字数组。
final class AnalysisCacheStore {
    static let shared = AnalysisCacheStore()

    /// 判定逻辑变化时必须递增；否则旧缓存会绕过新规则。
    static let schemaVersion = 6

    private struct Payload: Codable {
        var version = AnalysisCacheStore.schemaVersion
        var folder: String
        var savedAt: Date
        var entries: [String: CachedImageAnalysis]
    }

    private let lock = NSLock()
    private var lastSavedAt: Date = .distantPast
    private var lastEntryCount = 0

    func load(folder: URL) -> [String: CachedImageAnalysis] {
        let url = ProjectPaths.cacheDirectory(for: folder).appendingPathComponent("analysis.plist")
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = PropertyListDecoder()
        do {
            let payload = try decoder.decode(Payload.self, from: data)
            guard payload.version == AnalysisCacheStore.schemaVersion else { return [:] }
            return payload.entries
        } catch {
            FileHandle.standardError.write(
                Data("分析缓存读取失败（将重新分析）: \(error)\n".utf8)
            )
            return [:]
        }
    }

    func loadRecords(folder: URL) -> [ImageRecord] {
        let entries = load(folder: folder)
        return entries.values.compactMap { cached in
            guard let url = PathSafety.resolve(cached.relativePath, in: folder) else { return nil }
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
            guard size == cached.size, abs(modified - cached.modified) < 0.001 else { return nil }
            let record = ImageRecord(url: url)
            record.restore(from: cached)
            return record
        }
        .sorted { naturalCompare($0.sortKey, $1.sortKey) }
    }

    /// 被改名的照片：路径变了但大小与修改时间唯一，仍可复用分析结果。


    func save(folder: URL, records: [ImageRecord], force: Bool = false) {
        let now = Date()
        lock.lock()
        let shouldSave = force
            || now.timeIntervalSince(lastSavedAt) > 6
            || abs(records.count - lastEntryCount) >= 24
        guard shouldSave else {
            lock.unlock()
            return
        }
        lastSavedAt = now
        lastEntryCount = records.count
        lock.unlock()

        var entries: [String: CachedImageAnalysis] = [:]
        for record in records {
            guard let cached = record.cacheSnapshot(relativeTo: folder),
                  PathSafety.safeRelativePath(cached.relativePath) != nil else { continue }
            entries[cached.relativePath] = cached
        }
        let payload = Payload(folder: folder.path, savedAt: now, entries: entries)
        let directory = ProjectPaths.cacheDirectory(for: folder)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(payload)
            try data.write(to: directory.appendingPathComponent("analysis.plist"), options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("分析缓存写入失败: \(error.localizedDescription)\n".utf8))
        }
    }

    func clear(folder: URL) {
        try? FileManager.default.removeItem(at: ProjectPaths.cacheDirectory(for: folder))
    }
}

struct ProjectManifest: Codable, Sendable {
    var version = 1
    /// 项目名（创建页填写）；空时回退到文件夹名。
    var name: String?
    var folder: String = ""
    var createdAt: Date = Date()
    var lastScanAt: Date = Date()
    var scanCount: Int = 0
    var analyzedCount: Int = 0
    var groupCount: Int = 0
    /// V11 任务元信息：模型/后端版本、分析耗时、审阅进度。
    var backendVersion: String?
    var analysisSeconds: Double?
    var reviewedCount: Int?
    var totalPhotos: Int?
    var formatCounts: [String: Int] = [:]
    var cameraCounts: [String: Int] = [:]
    var lensCounts: [String: Int] = [:]
    var stage: String = ""
}

enum ProjectStore {
    /// 多个分析任务可能同时写同一份项目记录；串行化避免读到半写状态。
    private static let lock = NSLock()

    static func all() -> [ProjectManifest] {
        let directory = ProjectPaths.root.appendingPathComponent("projects", isDirectory: true)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return urls
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return try? decoder.decode(ProjectManifest.self, from: data)
            }
            .filter { FileManager.default.fileExists(atPath: $0.folder) }
            .sorted { $0.lastScanAt > $1.lastScanAt }
    }

    static func load(folder: URL) -> ProjectManifest? {
        let url = ProjectPaths.projectURL(for: folder)
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ProjectManifest.self, from: data)
    }

    static func update(
        folder: URL,
        projectName: String? = nil,
        records: [ImageRecord],
        groups: [PhotoGroup],
        stage: String,
        backendVersion: String? = nil,
        analysisSeconds: Double? = nil,
        totalPhotos: Int? = nil
    ) {
        lock.lock()
        defer { lock.unlock() }
        let existing = load(folder: folder)
        var formats: [String: Int] = [:]
        var cameras: [String: Int] = [:]
        var lenses: [String: Int] = [:]
        for record in records where !record.isCompanion {
            let format = record.url.pathExtension.lowercased()
            formats[format, default: 0] += 1
            if let camera = record.camera, !camera.isEmpty {
                cameras[camera, default: 0] += 1
            }
            if let lens = record.lens, !lens.isEmpty {
                lenses[lens, default: 0] += 1
            }
        }
        // 逐项拆成局部变量：整个初始化器一次写太长会让类型检查超时。
        let resolvedName: String = {
            if let projectName, !projectName.isEmpty { return projectName }
            if let existingName = existing?.name, !existingName.isEmpty { return existingName }
            return folder.lastPathComponent
        }()
        let analyzedCount = records.filter { $0.isAnalyzed && !$0.isCompanion }.count
        let groupCount = groups.filter { $0.id != 0 && !$0.isReviewBatch }.count
        let reviewedCount = records.filter {
            $0.isUserExcluded || $0.isUserKept || $0.isUserWinner || $0.rating > 0
        }.count
        let scanCount = (existing?.scanCount ?? 0) + 1
        // 逐字段赋值而不是一次性初始化：参数一多，Swift 类型检查会超时。
        var manifest = ProjectManifest()
        manifest.folder = folder.standardizedFileURL.path
        manifest.name = resolvedName
        manifest.createdAt = existing?.createdAt ?? Date()
        manifest.lastScanAt = Date()
        manifest.scanCount = scanCount
        manifest.analyzedCount = analyzedCount
        manifest.groupCount = groupCount
        manifest.backendVersion = backendVersion ?? existing?.backendVersion
        manifest.analysisSeconds = analysisSeconds ?? existing?.analysisSeconds
        manifest.reviewedCount = reviewedCount
        manifest.totalPhotos = totalPhotos ?? existing?.totalPhotos
        manifest.formatCounts = formats
        manifest.cameraCounts = cameras
        manifest.lensCounts = lenses
        manifest.stage = stage
        let url = ProjectPaths.projectURL(for: folder)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(manifest).write(to: url, options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("项目记录写入失败: \(error.localizedDescription)\n".utf8))
        }
    }
}
