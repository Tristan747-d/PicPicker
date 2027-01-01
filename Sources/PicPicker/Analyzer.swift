import CoreGraphics
import Foundation
import ImageIO
import Vision

enum AnalyzerError: LocalizedError {
    case cannotOpen(String)
    case cannotDecode(String)
    case cannotRender(String)

    var errorDescription: String? {
        switch self {
        case .cannotOpen(let name): return "无法读取 \(name)"
        case .cannotDecode(let name): return "无法解码 \(name)"
        case .cannotRender(let name): return "无法分析 \(name)"
        }
    }
}

private struct VisionMetrics {
    let featurePrint: FeaturePrintObservation?
    let aesthetics: Double?
    let isUtility: Bool
    let faceQuality: Double?
    let faceCount: Int
    let salientRect: CGRect?
    let primaryFaceRect: CGRect?
    let eyesClosed: Bool
    let eyeRatio: Double?
    let headCutoff: Bool
    /// 眼睛区域像素矩形，用于眼睛清晰度。后端路径用 SCRFD 5 点地标推出，
    /// 不受 Vision 姿态门控影响；纯 Vision 路径用地标 EAR 推出。
    let eyeRect: CGRect?
    let isDocument: Bool
    let horizonAngle: Double?
    let smudgeConfidence: Double?
    let documentTextArea: Double?
    let scene: SceneKind
}

/// 新版 Vision 文档识别（`RecognizeDocumentsRequest`）的摘要。
///
/// 画面里的文字覆盖面积是“整页文档/截图”最可靠的证据：整页 A4 扫描件里
/// 文字约占 15%–50%，而风景照里的招牌、路牌通常不到 2%。
struct DocumentReading: Sendable, Equatable {
    var textArea = 0.0
    var characters = 0
    var tables = 0
    var lists = 0
    var barcodes = 0
    var meanConfidence = 0.0
}

private struct DecodedImage {
    let image: CGImage
    let iso: Int?
    let captureDate: Date?
    let camera: String?
    let lens: String?
    let shutterSeconds: Double?
    let aperture: Double?
    let focalLength: Double?
    let exposureBiasEV: Double?
    let pixelWidth: Int
    let pixelHeight: Int
}

enum ImageAnalyzer {
    static var defaultConcurrency: Int {
        max(2, min(6, ProcessInfo.processInfo.activeProcessorCount))
    }

    static func analyzeAll(
        urls: [URL],
        concurrency: Int = defaultConcurrency,
        onProgress: @escaping @Sendable (_ completed: Int, _ name: String) -> Void
    ) async -> [ImageRecord] {
        guard !urls.isEmpty else { return [] }

        var results = [ImageRecord?](repeating: nil, count: urls.count)
        let limit = max(1, min(concurrency, urls.count))

        await withTaskGroup(of: (Int, ImageRecord).self) { group in
            var nextIndex = 0

            for _ in 0..<limit {
                let index = nextIndex
                nextIndex += 1
                group.addTask {
                    (index, await analyze(url: urls[index]))
                }
            }

            var completed = 0
            while let (index, record) = await group.next() {
                results[index] = record
                completed += 1
                onProgress(completed, record.originalName)

                if nextIndex < urls.count {
                    let index = nextIndex
                    nextIndex += 1
                    group.addTask {
                        (index, await analyze(url: urls[index]))
                    }
                }
            }
        }

        return results.compactMap { $0 }
    }

    /// 重扫时只对新增或改动过的照片做视觉分析；未改动照片沿用上次记录。
    /// 进度中的 completed 包含缓存命中，用户看到的是“整批完成情况”。
    static func analyzeAll(
        urls: [URL],
        cached: [ImageRecord],
        root: URL? = nil,
        progressCache: (@Sendable ([ImageRecord]) -> Void)? = nil,
        concurrency: Int = defaultConcurrency,
        onProgress: @escaping @Sendable (_ completed: Int, _ name: String) -> Void
    ) async -> [ImageRecord] {
        guard !urls.isEmpty else { return [] }
        let cachedByPath = Dictionary(uniqueKeysWithValues: cached.map {
            ($0.url.standardizedFileURL.path, $0)
        })
        let root = root ?? urls.first?.deletingLastPathComponent() ?? URL(fileURLWithPath: "/")
        let cachedByKey = Dictionary(cached.map { ($0.sortKey, $0) }, uniquingKeysWith: { first, _ in first })
        let reusedCount = urls.reduce(0) { partial, url in
            partial + (AnalysisCache.reusableRecord(
                cachedByPath[url.standardizedFileURL.path] ?? cachedByKey[relativePath(of: url, in: root)],
                for: url
            ) ? 1 : 0)
        }
        if reusedCount == urls.count {
            onProgress(urls.count, urls.last?.lastPathComponent ?? "")
            return urls.compactMap { url in
                let candidate = cachedByPath[url.standardizedFileURL.path]
                    ?? cachedByKey[relativePath(of: url, in: root)]
                return AnalysisCache.reusableRecord(candidate, for: url)
                    ? candidate
                    : nil
            }
        }

        var results = [ImageRecord?](repeating: nil, count: urls.count)
        var pending: [(index: Int, url: URL)] = []
        var reused = 0
        for (index, url) in urls.enumerated() {
            let candidate = cachedByPath[url.standardizedFileURL.path]
                ?? cachedByKey[relativePath(of: url, in: root)]
            if let record = AnalysisCache.reusable(candidate, for: url) {
                results[index] = record
                reused += 1
            } else {
                pending.append((index, url))
            }
        }
        if reused > 0 {
            onProgress(reused, "复用上次分析结果")
        }

        // RAW 的 RAW 解码是 CoreImage 的串行重任务，多个高像素文件并行会把
        // 内存推到数百 MB 并在 RawCamera 内部等待。普通 JPG 仍保持原并发。
        let jpegLimit = max(1, min(concurrency, pending.count))
        let rawLimit = 1
        var runningRaw = 0
        var rawQueue = pending.filter { ImageRecord.rawExtensions.contains($0.url.pathExtension.lowercased()) }
        var jpegQueue = pending.filter { !ImageRecord.rawExtensions.contains($0.url.pathExtension.lowercased()) }
        if !pending.isEmpty {
            await withTaskGroup(of: (Int, ImageRecord).self) { group in
                var running = 0
                func enqueueGroup() {
                    while running < jpegLimit {
                        if runningRaw < rawLimit, !rawQueue.isEmpty,
                           (jpegQueue.isEmpty || runningRaw == 0) {
                            let item = rawQueue.removeFirst()
                            running += 1
                            runningRaw += 1
                            group.addTask { (item.index, await analyze(url: item.url)) }
                        } else if !jpegQueue.isEmpty {
                            let item = jpegQueue.removeFirst()
                            running += 1
                            group.addTask { (item.index, await analyze(url: item.url)) }
                        } else if !rawQueue.isEmpty, runningRaw < rawLimit {
                            let item = rawQueue.removeFirst()
                            running += 1
                            runningRaw += 1
                            group.addTask { (item.index, await analyze(url: item.url)) }
                        } else {
                            break
                        }
                    }
                }
                enqueueGroup()
                var completed = reused
                while let (index, record) = await group.next() {
                    results[index] = record
                    completed += 1
                    onProgress(completed, record.originalName)
                    if completed % 24 == 0 {
                        progressCache?(results.compactMap { $0 })
                    }
                    running -= 1
                    if ImageRecord.rawExtensions.contains(record.url.pathExtension.lowercased()) {
                        runningRaw -= 1
                    }
                    enqueueGroup()
                }
            }
        }
        let final = results.compactMap { $0 }
        progressCache?(final)
        return final
    }

    static func analyze(url: URL) async -> ImageRecord {
        let record = ImageRecord(url: url)

        do {
            let decoded = try loadImage(url: url, maxPixel: 2048)
            let image = decoded.image
            record.iso = decoded.iso
            record.isJPG = ["jpg", "jpeg", "jpe"].contains(url.pathExtension.lowercased())
            record.captureDate = decoded.captureDate
            record.camera = decoded.camera
            record.lens = decoded.lens
            record.shutterSeconds = decoded.shutterSeconds
            record.aperture = decoded.aperture
            record.focalLength = decoded.focalLength
            record.exposureBiasEV = decoded.exposureBiasEV
            record.pixelWidth = decoded.pixelWidth
            record.pixelHeight = decoded.pixelHeight
            record.aspectRatio = Double(decoded.pixelWidth) / Double(max(1, decoded.pixelHeight))
            guard let gray = GrayImage(cgImage: image) else {
                throw AnalyzerError.cannotRender(url.lastPathComponent)
            }

            // V10 后端（本地视觉加速：SCRFD + ArcFace + phash，ONNX CoreML EP）
            // 可用时用其结果替代 Apple Vision 的多个串行请求，视觉层从秒级降到几十毫秒。
            // 后端不可用或失败时回退原有 Vision 路径，功能不变。
            let backend = await BackendClient.analyze(image, name: record.originalName, isRaw: record.isRaw)
            let metrics: VisionMetrics
            if let backend, backend.faceCount >= 0 {
                // 后端路径补齐 V8 细节：闭眼/断头（Vision 地标 EAR）+ 显著性区域
                // （清晰度采样窗口）。两个轻量请求，与纯 Vision 路径语义一致。
                let (eye, salientRect) = await visionEyeAndSaliency(for: image)
                metrics = VisionMetrics(
                    featurePrint: nil,
                    aesthetics: nil,
                    isUtility: false,
                    faceQuality: backend.faceQuality,
                    faceCount: backend.faceCount,
                    salientRect: salientRect,
                    // 后端已按 Vision 约定返回归一化矩形（左下原点 + 宽高），直接用。
                    primaryFaceRect: backend.primaryFaceRect.map { r in
                        CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
                    },
                    eyesClosed: eye.eyesClosed,
                    eyeRatio: eye.ratio,
                    headCutoff: eye.headCutoff,
                    // 后端的 SCRFD 5 点地标更稳：Vision 的 EAR 判定会因 yaw/roll
                    // 超限整张跳过，导致眼睛清晰度恒为 0。
                    eyeRect: backend.eyeRect ?? eye.eyeRect,
                    isDocument: false,
                    horizonAngle: nil,
                    smudgeConfidence: nil,
                    documentTextArea: nil,
                    scene: .unknown
                )
                // 像素指标（清晰度/曝光/色调/色彩/噪声/dHash/签名）仍由 Swift 在
                // 2048px 原图上用 vImage/Accelerate 计算——与 V8.0.2 完全一致。
                // 后端只替代慢的 Apple Vision 视觉层；448px 缩图会让拉普拉斯方差
                // 等分辨率敏感指标失真，不能用于选优评分。
                // V11：保存主脸嵌入，供跨照片人物身份聚类。
                if let embedding = backend.embedding {
                    record.faceEmbedding = embedding
                }
                record.backendAnalyzed = true
            } else {
                metrics = await visionMetrics(for: image)
            }
            let labels = await ImageAnalyzer.sceneLabels(for: image)
            record.featurePrint = metrics.featurePrint
            record.aesthetics = metrics.aesthetics
            record.isUtility = metrics.isUtility
            record.faceQuality = metrics.faceQuality
            record.faceCount = metrics.faceCount
            record.primaryFaceRect = metrics.primaryFaceRect.map { NormalizedRect($0) }
            record.salientRect = metrics.salientRect.map { NormalizedRect($0) }
            record.eyesClosed = metrics.eyesClosed
            record.eyesClosedScore = metrics.eyeRatio
            record.headCutoff = metrics.headCutoff
            record.isDocument = metrics.isDocument
            record.horizonAngle = metrics.horizonAngle
            record.smudgeConfidence = metrics.smudgeConfidence
            record.documentTextArea = metrics.documentTextArea
            record.scene = metrics.scene

            if metrics.eyesClosed {
                record.yellowReasons.append("闭眼")
            }
            if metrics.headCutoff {
                record.yellowReasons.append("断头")
            }
            if metrics.isDocument, metrics.faceCount == 0 {
                record.redReasons.append("文档/截图")
                record.isDocument = true
            } else if let textArea = metrics.documentTextArea,
                      textArea >= Preprocess.documentTextArea,
                      metrics.faceCount == 0 {
                // 几乎没有轮廓、但整页都是文字：PDF 导出图、软件截图这类。
                record.redReasons.append("文档/截图（文字 \(Int((textArea * 100).rounded()))%）")
                record.isDocument = true
            } else {
                // 有人脸的画面即使触发文档分割，也只是背景里的屏幕/横幅。
                record.isDocument = false
            }
            if let smudge = metrics.smudgeConfidence,
               smudge >= Preprocess.smudgeConfidence {
                // 镜片油污/水雾：几乎整幅画面糊成一片，和“对焦虚”叠在一起时最容易误留。
                record.redReasons.append("镜头污渍")
            }
            if let angle = metrics.horizonAngle,
               abs(angle) > Preprocess.horizonMaxAngle {
                record.redReasons.append("地平倾斜 \(Int(angle.rounded()))°")
            }

            // 像素指标一律在 2048px 原图上由 Swift 计算（vImage/Accelerate），
            // 无论走后端还是 Vision，与 V8.0.2 数值完全一致。
            let exposure = gray.exposureMetrics()
            record.meanLuma = exposure.mean
            record.luminanceStd = exposure.standardDeviation
            record.clippedFraction = exposure.clippedFraction
            record.shadowClippedFraction = exposure.shadowClipped
            record.highlightClippedFraction = exposure.highlightClipped
            record.exposure = exposure.score

            if exposure.mean >= Preprocess.extremeOverexposureLuma,
               exposure.highlightClipped >= Preprocess.extremeExposureClipped {
                record.redReasons.append("极端过曝")
            }
            if exposure.mean <= Preprocess.extremeUnderexposureLuma,
               exposure.shadowClipped >= Preprocess.extremeExposureClipped {
                record.redReasons.append("极端欠曝")
            }

            let tone = ToneAnalyzer.analyze(url: url, isRaw: record.isRaw, image: image)
            record.whiteClippedFraction = tone.whiteFraction
            record.blackClippedFraction = tone.blackFraction
            record.isDeadWhite = tone.isDeadWhite
            record.isDeadBlack = tone.isDeadBlack
            record.highlightRecoverable = tone.highlightRecoverable
            record.shadowRecoverable = tone.shadowRecoverable
            if tone.isDeadWhite {
                record.redReasons.append(
                    "死白 \(Int((tone.whiteFraction * 100).rounded()))%"
                )
            }
            if tone.isDeadBlack {
                record.redReasons.append(
                    "死黑 \(Int((tone.blackFraction * 100).rounded()))%"
                )
            }

            let salientRect = metrics.salientRect.flatMap {
                gray.expandedPixelRect(fromNormalized: $0, padding: 0.18)
            }
            let sharpness = gray.sharpness(in: salientRect)
            record.sharpnessRaw = sharpness
            record.sharpness = normalizeSharpness(sharpness)

            // V11 摄影专项质量分析：主体/眼睛区域清晰度、运动模糊、高光/阴影细节、色彩偏移。
            let subjectRect = metrics.primaryFaceRect.flatMap {
                gray.expandedPixelRect(fromNormalized: $0, padding: 0.08)
            }
            if let subjectRect {
                record.subjectSharpnessRaw = gray.sharpness(in: subjectRect)
                record.subjectSharpness = normalizeSharpness(record.subjectSharpnessRaw)
            }
            if let eyeRect = metrics.eyeRect {
                record.eyeSharpness = normalizeSharpness(gray.sharpness(in: eyeRect))
            }
            record.motionBlurScore = gray.motionBlurScore()
            record.highlightDetail = highlightDetailScore(
                highlight: record.highlightClippedFraction,
                deadWhite: record.isDeadWhite,
                recoverable: record.highlightRecoverable
            )
            record.shadowDetail = shadowDetailScore(
                shadow: record.shadowClippedFraction,
                deadBlack: record.isDeadBlack,
                recoverable: record.shadowRecoverable
            )
            record.colorShift = clamp(record.colorCast * 1.4)

            let color = GrayImage.colorMetrics(from: image)
            record.saturation = color.saturation
            record.colorfulness = color.colorfulness
            record.colorCast = color.cast
            record.redClippedFraction = color.redClipped
            record.greenClippedFraction = color.greenClipped
            record.blueClippedFraction = color.blueClipped
            record.noiseEstimate = gray.noiseEstimate()
            record.dHash = gray.dHash()
            record.signature = gray.thumbnailSignature()
            record.colorSignature = ColorSignature(cgImage: image)
            record.actionScore = ActionMeter.score(sharpness: record.sharpness, record: record)
            record.composition = CompositionAnalyzer.advice(for: record)
            record.scene = SceneClassifier.apply(
                labels: labels,
                to: SceneClassifier.refine(metrics.scene, for: record),
                record: record
            )
            record.breakdown = Scoring.evaluate(record, scene: record.scene)
            record.objectiveScore = record.breakdown?.objective ?? 0
            record.sceneFitScore = record.breakdown?.sceneFit ?? 0
            record.score = (record.breakdown?.final ?? 0) / 100
            record.selectionScore = record.score
            record.scoreExplanation = Scoring.explanation(for: record, scene: record.scene)
        } catch {
            record.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }

        return record
    }

    private static func loadImage(url: URL, maxPixel: Int) throws -> DecodedImage {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            throw AnalyzerError.cannotOpen(url.lastPathComponent)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw AnalyzerError.cannotDecode(url.lastPathComponent)
        }
        // 属性字典只读一次：每次 CopyProperties 都要重新解析 RAW 容器，实测 1.7 ms，
        // 以前相机/镜头/ISO/时间各读一遍，一张照片白花 5 ms。
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? image.width
        let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? image.height
        return DecodedImage(
            image: image,
            iso: readISO(from: properties),
            captureDate: readCaptureDate(from: properties),
            camera: readCamera(from: properties),
            lens: readLens(from: properties),
            shutterSeconds: (exif?[kCGImagePropertyExifExposureTime] as? NSNumber)?.doubleValue,
            aperture: (exif?[kCGImagePropertyExifFNumber] as? NSNumber)?.doubleValue,
            focalLength: (exif?[kCGImagePropertyExifFocalLength] as? NSNumber)?.doubleValue,
            exposureBiasEV: (exif?[kCGImagePropertyExifExposureBiasValue] as? NSNumber)?.doubleValue,
            pixelWidth: width,
            pixelHeight: height
        )
    }

    private static func readCamera(from properties: [CFString: Any]?) -> String? {
        guard let tiff = properties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any] else {
            return nil
        }
        let make = (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces)
        let model = (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces)
        let parts = [make, model].compactMap { $0 }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ")
    }

    private static func readLens(from properties: [CFString: Any]?) -> String? {
        guard let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let lens = exif[kCGImagePropertyExifLensModel] as? String else {
            return nil
        }
        let trimmed = lens.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func readISO(from properties: [CFString: Any]?) -> Int? {
        guard let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any] else {
            return nil
        }

        if let ratings = exif[kCGImagePropertyExifISOSpeedRatings] as? [Any],
           let first = ratings.first as? NSNumber {
            return first.intValue
        }
        if let index = exif[kCGImagePropertyExifRecommendedExposureIndex] as? NSNumber {
            return index.intValue
        }
        return nil
    }

    private static func readCaptureDate(from properties: [CFString: Any]?) -> Date? {
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        guard
            let dateString = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
                ?? (tiff?[kCGImagePropertyTIFFDateTime] as? String)
        else {
            return nil
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = formatter.date(from: dateString) else { return nil }

        if let subsecond = exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String,
           let value = Double("0." + subsecond.filter(\.isNumber)) {
            return date.addingTimeInterval(value)
        }
        return date
    }

    private static func visionMetrics(for image: CGImage) async -> VisionMetrics {
        // 并行批次里偶发的请求失败单张重试一次：
        // 失败时 faces 会变成空数组，图里有人脸的照片会被误判成“文档/截图”，
        // 而这类误判不会抛错，只会静默改变红标结果。
        if let metrics = await visionMetricsOnce(for: image) {
            return metrics
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        return await visionMetricsOnce(for: image) ?? failedVisionMetrics(for: image)
    }

    /// 系统图像分类标签；失败时返回空数组，不改变已有场景判断。
    static func sceneLabels(for image: CGImage) async -> [String] {
        let request = ClassifyImageRequest()
        guard let observations = try? await ImageRequestHandler(image).perform(request) else {
            return []
        }
        return observations
            .filter { $0.confidence >= 0.35 }
            .sorted { $0.confidence > $1.confidence }
            .prefix(8)
            .map(\.identifier)
    }

    private static func visionMetricsOnce(for image: CGImage) async -> VisionMetrics? {
        let featureRequest = GenerateImageFeaturePrintRequest()
        let aestheticsRequest = CalculateImageAestheticsScoresRequest()
        let faceRequest = DetectFaceCaptureQualityRequest()
        let landmarkRequest = DetectFaceLandmarksRequest()
        let saliencyRequest = GenerateAttentionBasedSaliencyImageRequest()
        let documentRequest = DetectDocumentSegmentationRequest()
        let horizonRequest = DetectHorizonRequest()

        let handler = ImageRequestHandler(image)

        do {
            let (feature, aesthetics, faces, salient, landmarks, document, horizon) = try await handler.perform(
                featureRequest,
                aestheticsRequest,
                faceRequest,
                saliencyRequest,
                landmarkRequest,
                documentRequest,
                horizonRequest
            )
            let extra = await extraMetrics(for: image, hasFaces: !faces.isEmpty)
            if extra.document != nil {
                recordVisionFailure(image, stage: "extra", faces: faces.count)
            }
            return assembleVisionMetrics(
                feature: feature,
                aesthetics: aesthetics,
                faces: faces,
                saliency: salient,
                landmarks: landmarks,
                document: document,
                horizon: horizon,
                imageSize: CGSize(width: image.width, height: image.height),
                extra: extra
            )
        } catch {
            recordVisionFailure(image, stage: "main", faces: nil)
            return nil
        }
    }

    private static let failureLogLock = NSLock()
    private static var failureLogURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/picpicker/vision-failures.log")
    }

    private static func recordVisionFailure(_ image: CGImage, stage: String, faces: Int?) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "\(stamp)\t\(stage)\t\(image.width)x\(image.height)\tfaces=\(faces.map(String.init) ?? "?")\n"
        failureLogLock.lock()
        defer { failureLogLock.unlock() }
        let url = failureLogURL
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    /// 重试仍然失败时的保守结果：不凭“没检测到人脸”给文档红标。
    private static func failedVisionMetrics(for image: CGImage) -> VisionMetrics {
        VisionMetrics(
            featurePrint: nil,
            aesthetics: nil,
            isUtility: false,
            faceQuality: nil,
            faceCount: 1,
            salientRect: nil,
            primaryFaceRect: nil,
            eyesClosed: false,
            eyeRatio: nil,
            headCutoff: false,
            eyeRect: nil,
            isDocument: false,
            horizonAngle: nil,
            smudgeConfidence: nil,
            documentTextArea: nil,
            scene: .unknown
        )
    }

    private static func assembleVisionMetrics(
        feature: FeaturePrintObservation?,
        aesthetics: ImageAestheticsScoresObservation?,
        faces: [FaceObservation],
        saliency: SaliencyImageObservation?,
        landmarks: [FaceObservation],
        document: DetectedDocumentObservation?,
        horizon: HorizonObservation?,
        imageSize: CGSize,
        extra: ExtraMetrics
    ) -> VisionMetrics {
        let faceQualities = faces.compactMap { face -> (Double, Double)? in
            guard let quality = face.captureQuality?.score else { return nil }
            let box = face.boundingBox.cgRect
            let area = Double(box.width * box.height)
            return (Double(quality), area)
        }

        var faceQuality: Double?
        if !faceQualities.isEmpty {
            let areaSum = faceQualities.reduce(0) { $0 + $1.1 }
            if areaSum > 0 {
                faceQuality = faceQualities.reduce(0) { $0 + $1.0 * $1.1 } / areaSum
            } else {
                faceQuality = faceQualities.reduce(0) { $0 + $1.0 } / Double(faceQualities.count)
            }
        }

        let salientRect = saliency?.salientObjects.max { lhs, rhs in
            let left = lhs.boundingBox.cgRect.width * lhs.boundingBox.cgRect.height * CGFloat(lhs.confidence)
            let right = rhs.boundingBox.cgRect.width * rhs.boundingBox.cgRect.height * CGFloat(rhs.confidence)
            return left < right
        }?.boundingBox.cgRect

        let primaryFaceRect = faces.max {
            $0.boundingBox.cgRect.width * $0.boundingBox.cgRect.height
                < $1.boundingBox.cgRect.width * $1.boundingBox.cgRect.height
        }?.boundingBox.cgRect

        let aestheticsScore = aesthetics.map { clamp((Double($0.overallScore) + 1) / 2) }

        let eyeAnalysis = analyzeEyes(landmarks.isEmpty ? faces : landmarks, imageSize: imageSize)
        let detectedDocument = isDocumentLike(document, isUtility: aesthetics?.isUtility ?? false)
        let horizonAngle = horizon.map {
            $0.angle.converted(to: .degrees).value
        }

        return VisionMetrics(
            featurePrint: feature,
            aesthetics: aestheticsScore,
            isUtility: aesthetics?.isUtility ?? false,
            faceQuality: faceQuality,
            faceCount: faces.count,
            salientRect: salientRect,
            primaryFaceRect: primaryFaceRect,
            eyesClosed: eyeAnalysis.eyesClosed,
            eyeRatio: eyeAnalysis.ratio,
            headCutoff: eyeAnalysis.headCutoff,
            eyeRect: eyeAnalysis.eyeRect,
            isDocument: detectedDocument,
            horizonAngle: horizonAngle.map { ($0 * 10).rounded() / 10 },
            smudgeConfidence: extra.smudge,
            documentTextArea: extra.document.map { ($0.textArea * 10_000).rounded() / 10_000 },
            scene: SceneClassifier.classify(
                faceCount: faces.count,
                faceQuality: faceQuality,
                isDocument: detectedDocument,
                horizonAngle: horizonAngle
            )
        )
    }

    /// 进程级开关：`--no-people` 时连镜片污渍/文档文字识别也一起跳过，
    /// 这两项是每张照片的固定成本（热态约 30 ms），不需要时就不该付。
    nonisolated(unsafe) static var skipsExtraMetrics = false

    /// macOS 26 起新增的两个请求，旧系统上返回 nil，判定逻辑完全不变。
    private struct ExtraMetrics {
        var smudge: Double?
        var document: DocumentReading?
    }

    /// 有 face 检测到时跳过 `RecognizeDocumentsRequest`：
    /// 文档 / 截图不会有人脸，faceCount > 0 的照片已经不会被判文档红标；
    /// 跳过可以把每张照片的 OCR 文档识别从 26–33ms 省掉（Sport-Day 91/114 张有 face）。
    private static func extraMetrics(
        for image: CGImage, hasFaces: Bool
    ) async -> ExtraMetrics {
        guard #available(macOS 26.0, *), !skipsExtraMetrics else { return ExtraMetrics() }
        async let smudge = try? DetectLensSmudgeRequest().perform(on: image)
        async let document: RecognizeDocumentsRequest.Result? = hasFaces
            ? nil
            : (try? await RecognizeDocumentsRequest().perform(on: image))
        return ExtraMetrics(
            smudge: await smudge.map { Double($0.confidence) },
            document: await document.map(summarizeDocuments)
        )
    }

    /// 把文档识别的结果压成几个能直接参与判定的数字：文字覆盖面积、字数、
    /// 表格/列表/条码数量、平均置信度。
    @available(macOS 26.0, *)
    private static func summarizeDocuments(_ observations: [DocumentObservation]) -> DocumentReading {
        var reading = DocumentReading()
        var confidenceSum = 0.0
        var confidenceCount = 0

        for observation in observations {
            let container = observation.document
            reading.characters += container.text.transcript.count
            reading.tables += container.tables.count
            reading.lists += container.lists.count
            reading.barcodes += container.barcodes.count

            for line in container.text.lines {
                let box = line.boundingBox.cgRect
                reading.textArea += Double(box.width * box.height)
                if let candidate = line.topCandidates(1).first {
                    confidenceSum += Double(candidate.confidence)
                    confidenceCount += 1
                }
            }
        }

        reading.textArea = min(1, reading.textArea)
        if confidenceCount > 0 {
            reading.meanConfidence = confidenceSum / Double(confidenceCount)
        }
        return reading
    }

    private struct EyeAnalysis {
        let eyesClosed: Bool
        let ratio: Double?
        let headCutoff: Bool
        /// 主眼（平均左/右眼框并集）的像素矩形；用于眼睛区域清晰度。
        let eyeRect: CGRect?
    }

    private static func analyzeEyes(_ faces: [FaceObservation], imageSize: CGSize) -> EyeAnalysis {
        var ratios: [Double] = []
        var closed = false
        var headCutoff = false
        var eyeRects: [CGRect] = []

        for face in faces {
            let box = face.boundingBox.cgRect
            guard box.height >= Preprocess.eyeClosedMinimumFaceHeight else { continue }

            if box.maxY >= 1 - Preprocess.headCutoffMargin {
                headCutoff = true
            }

            let yaw = abs(face.yaw.converted(to: .degrees).value)
            let roll = abs(face.roll.converted(to: .degrees).value)
            guard yaw <= Preprocess.eyeMaxYawDegrees,
                  roll <= Preprocess.eyeMaxYawDegrees else {
                continue
            }

            guard let faceLandmarks = face.landmarks else { continue }
            for eye in [faceLandmarks.leftEye, faceLandmarks.rightEye] {
                let points = eye.pointsInImageCoordinates(imageSize)
                let ratio = eyeAspectRatio(points)
                guard let ratio else { continue }
                ratios.append(ratio)
                if let rect = boundingRect(points) { eyeRects.append(rect) }
                if ratio < Preprocess.eyeClosedRatio {
                    closed = true
                }
            }
        }

        let average = ratios.isEmpty ? nil : ratios.reduce(0, +) / Double(ratios.count)
        var eyeRect: CGRect?
        if let first = eyeRects.first {
            eyeRect = eyeRects.reduce(first) { $0.union($1) }
        }
        return EyeAnalysis(
            eyesClosed: closed, ratio: average, headCutoff: headCutoff,
            eyeRect: eyeRect.map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
        )
    }

    /// 由一组点计算最小外接矩形（像素坐标）。
    private static func boundingRect(_ points: [CGPoint]) -> CGRect? {
        guard !points.isEmpty else { return nil }
        let x = points.map(\.x)
        let y = points.map(\.y)
        return CGRect(
            x: x.min() ?? 0,
            y: y.min() ?? 0,
            width: (x.max() ?? 0) - (x.min() ?? 0),
            height: (y.max() ?? 0) - (y.min() ?? 0)
        )
    }

    /// 标准 EAR：上下眼睑距离与眼角水平距离之比。
    private static func eyeAspectRatio(_ points: [CGPoint]) -> Double? {
        guard points.count >= 6 else { return nil }
        func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
            sqrt(pow(Double(a.x - b.x), 2) + pow(Double(a.y - b.y), 2))
        }
        let horizontal = distance(points[0], points[3])
        guard horizontal > 0 else { return nil }
        let upperLowerA = distance(points[1], points[5])
        let upperLowerB = distance(points[2], points[4])
        return (upperLowerA + upperLowerB) / (2 * horizontal)
    }

    /// 文档 / 截图只在证据充分时才判红标：
    /// - 文档分割很确信且面积够大（明显的纸张/屏幕轮廓）；
    /// - 或者文档分割 + Vision 的“工具类图片”判定同时成立。
    /// 单独一个 `isUtility` 会在普通照片上误报，所以不再单独使用。
    private static func isDocumentLike(
        _ observation: DetectedDocumentObservation?,
        isUtility: Bool
    ) -> Bool {
        guard let observation else { return false }
        let confidence = Double(observation.confidence)
        let area = documentArea(observation)
        if confidence >= 0.90, area >= 0.15 { return true }
        return confidence >= 0.50 && area >= 0.05 && isUtility
    }

    private static func documentArea(_ observation: DetectedDocumentObservation) -> Double {
        let corners = [
            observation.topLeft.cgPoint,
            observation.topRight.cgPoint,
            observation.bottomRight.cgPoint,
            observation.bottomLeft.cgPoint
        ]
        var area = 0.0
        for index in corners.indices {
            let current = corners[index]
            let next = corners[(index + 1) % corners.count]
            area += Double(current.x * next.y - next.x * current.y)
        }
        return abs(area) / 2
    }

    private static func rotationDeviation(_ angle: Double) -> Double {
        var value = angle.truncatingRemainder(dividingBy: 90)
        if value > 45 { value -= 90 }
        if value < -45 { value += 90 }
        return value
    }

    private static func normalizeSharpness(_ raw: Double) -> Double {
        clamp(log1p(max(0, raw)) / log1p(1400))
    }

    /// 高光细节保留度：0 = 严重过曝无细节，1 = 高光充足。
    private static func highlightDetailScore(
        highlight: Double, deadWhite: Bool, recoverable: Bool
    ) -> Double {
        if deadWhite { return 0 }
        if highlight <= 0.02 { return 1 }
        // 可恢复高光（RAW 有数据）算中等；8 位被裁掉就是丢细节
        var value = 1 - clamp(highlight / 0.30)
        if recoverable { value = max(value, 0.55) }
        return clamp(value)
    }

    /// 暗部细节保留度：0 = 死黑无细节，1 = 暗部充足。
    private static func shadowDetailScore(
        shadow: Double, deadBlack: Bool, recoverable: Bool
    ) -> Double {
        if deadBlack { return 0 }
        if shadow <= 0.02 { return 1 }
        var value = 1 - clamp(shadow / 0.30)
        if recoverable { value = max(value, 0.55) }
        return clamp(value)
    }

    /// 后端路径专用：补齐后端替代不了的 V8 细节——闭眼/断头（Vision 人脸地标 EAR）
    /// 与显著性区域（清晰度采样窗口）。各只跑一个轻量请求；
    /// 结果与 V8 纯 Vision 路径语义一致，避免能力回归。
    private static func visionEyeAndSaliency(for image: CGImage) async -> (EyeAnalysis, CGRect?) {
        let faceRequest = DetectFaceLandmarksRequest()
        let saliencyRequest = GenerateAttentionBasedSaliencyImageRequest()
        let handler = ImageRequestHandler(image)
        do {
            let (landmarks, saliency) = try await handler.perform(faceRequest, saliencyRequest)
            let eye = analyzeEyes(landmarks, imageSize: CGSize(width: image.width, height: image.height))
            let salientRect = saliency.salientObjects.max { lhs, rhs in
                let left = lhs.boundingBox.cgRect.width * lhs.boundingBox.cgRect.height * CGFloat(lhs.confidence)
                let right = rhs.boundingBox.cgRect.width * rhs.boundingBox.cgRect.height * CGFloat(rhs.confidence)
                return left < right
            }?.boundingBox.cgRect
            return (eye, salientRect)
        } catch {
            return (EyeAnalysis(eyesClosed: false, ratio: nil, headCutoff: false, eyeRect: nil), nil)
        }
    }

}

/// 照片文件大小与修改时间都没变，就认为上次分析结果仍有效。
/// 不做哈希，代价是极端情况下可能错过不改变 mtime 的回滚；收益是重扫接近零成本。
enum AnalysisCache {
    static func reusableRecord(_ record: ImageRecord?, for url: URL) -> Bool {
        guard let record, record.isAnalyzed else { return false }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return values?.fileSize != nil && values?.contentModificationDate != nil
    }

    static func reusable(_ record: ImageRecord?, for url: URL) -> ImageRecord? {
        reusableRecord(record, for: url) ? record : nil
    }
}

struct GrayImage {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init?(cgImage: CGImage) {
        let imageWidth = cgImage.width
        let imageHeight = cgImage.height
        guard imageWidth > 0, imageHeight > 0 else { return nil }
        width = imageWidth
        height = imageHeight

        var buffer = [UInt8](repeating: 0, count: imageWidth * imageHeight)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let created = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: imageWidth,
                height: imageHeight,
                bitsPerComponent: 8,
                bytesPerRow: imageWidth,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
            return true
        }
        guard created else { return nil }
        pixels = buffer
    }

    struct ExposureMetrics {
        let mean: Double
        let standardDeviation: Double
        let clippedFraction: Double
        let shadowClipped: Double
        let highlightClipped: Double
        let score: Double
    }

    func exposureMetrics() -> ExposureMetrics {
        // 直方图由 vImage 一次扫描得出，逐像素的均值/方差改成 256 次定点统计。
        let histogram = PixelMath.histogram(pixels, width: width, height: height)
        let count = Double(width * height)
        guard count > 0 else {
            return ExposureMetrics(
                mean: 0,
                standardDeviation: 0,
                clippedFraction: 0,
                shadowClipped: 0,
                highlightClipped: 0,
                score: 0
            )
        }

        var sum = 0.0
        var sumSquares = 0.0
        for value in 0..<histogram.count {
            let repeats = Double(histogram[value])
            guard repeats > 0 else { continue }
            let normalized = Double(value) / 255
            sum += normalized * repeats
            sumSquares += normalized * normalized * repeats
        }

        let mean = sum / count
        let variance = max(0, sumSquares / count - mean * mean)
        let std = sqrt(variance)

        let low = histogram[0...2].reduce(0, +)
        let high = histogram[253...255].reduce(0, +)
        let clipped = Double(low + high) / count

        let meanScore = exp(-pow(mean - 0.55, 2) / (2 * pow(0.23, 2)))
        let clipScore = 1 - clamp(clipped / 0.06)
        let contrastScore = clamp(std / 0.24)
        let score = clamp(meanScore * 0.45 + clipScore * 0.35 + contrastScore * 0.20)

        return ExposureMetrics(
            mean: mean,
            standardDeviation: std,
            clippedFraction: clipped,
            shadowClipped: Double(low) / count,
            highlightClipped: Double(high) / count,
            score: score
        )
    }

    func sharpness(in rect: CGRect?) -> Double {
        var region = rect ?? CGRect(x: 0, y: 0, width: width, height: height)
        region = region.intersection(CGRect(x: 0, y: 0, width: width, height: height))
        if region.width < 3 || region.height < 3 {
            region = CGRect(x: 0, y: 0, width: width, height: height)
        }

        let x0 = max(1, Int(region.minX.rounded(.down)))
        let y0 = max(1, Int(region.minY.rounded(.down)))
        let x1 = min(width - 1, Int(region.maxX.rounded(.up)))
        let y1 = min(height - 1, Int(region.maxY.rounded(.up)))
        guard x1 - x0 > 2, y1 - y0 > 2 else { return 0 }

        return PixelMath.laplacianVariance(
            pixels,
            width: width,
            height: height,
            xStart: x0,
            yStart: y0,
            xEnd: x1,
            yEnd: y1
        )
    }

    struct ColorMetrics {
        let saturation: Double
        let colorfulness: Double
        let cast: Double
        let redClipped: Double
        let greenClipped: Double
        let blueClipped: Double
    }

    /// 色彩统计基于 256 px 缩略图，不参与查重；只用于评分可解释性和白平衡/裁切提示。
    static func colorMetrics(from image: CGImage) -> ColorMetrics {
        let targetWidth = min(256, image.width)
        let targetHeight = max(1, Int(Double(image.height) * Double(targetWidth) / Double(max(1, image.width))))
        guard let sample = rgbPixels(image, width: targetWidth, height: targetHeight) else {
            return ColorMetrics(saturation: 0, colorfulness: 0, cast: 0,
                                redClipped: 0, greenClipped: 0, blueClipped: 0)
        }

        let count = Double(sample.width * sample.height)
        var saturationSum = 0.0
        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var sumRG = 0.0
        var sumYB = 0.0
        var redClipped = 0
        var greenClipped = 0
        var blueClipped = 0
        let stride = 4
        var index = 0
        while index + 2 < sample.pixels.count {
            let r = Double(sample.pixels[index]) / 255
            let g = Double(sample.pixels[index + 1]) / 255
            let b = Double(sample.pixels[index + 2]) / 255
            let maxChannel = max(r, max(g, b))
            let minChannel = min(r, min(g, b))
            if maxChannel > 0.0001 {
                saturationSum += (maxChannel - minChannel) / maxChannel
            }
            sumR += r; sumG += g; sumB += b
            sumRG += r - g
            sumYB += 0.5 * (r + g) - b
            if r >= 0.996 { redClipped += 1 }
            if g >= 0.996 { greenClipped += 1 }
            if b >= 0.996 { blueClipped += 1 }
            index += stride
        }

        let meanR = sumR / count
        let meanG = sumG / count
        let meanB = sumB / count
        let mean = max(0.0001, (meanR + meanG + meanB) / 3)
        let cast = (abs(meanR - mean) + abs(meanG - mean) + abs(meanB - mean)) / (3 * mean)
        let varianceRG = max(0, sample.varianceRG)
        let varianceYB = max(0, sample.varianceYB)
        let colorfulness = sqrt(varianceRG + varianceYB)

        return ColorMetrics(
            saturation: saturationSum / count,
            colorfulness: colorfulness,
            cast: clamp(cast),
            redClipped: Double(redClipped) / count,
            greenClipped: Double(greenClipped) / count,
            blueClipped: Double(blueClipped) / count
        )
    }

    /// 高频残差的中位数：平坦天空/墙面上的颗粒会把噪声估计抬高，
    /// 用中位数而不是均值可以避开少量强边缘。
    func noiseEstimate() -> Double {
        guard width > 8, height > 8 else { return 0 }
        var residuals: [Double] = []
        residuals.reserveCapacity(4096)
        let stepX = max(1, width / 64)
        let stepY = max(1, height / 64)
        var y = 1
        while y < height - 1 {
            var x = 1
            while x < width - 1 {
                let center = Double(pixels[y * width + x])
                let neighbors = Double(pixels[y * width + x - 1])
                    + Double(pixels[y * width + x + 1])
                    + Double(pixels[(y - 1) * width + x])
                    + Double(pixels[(y + 1) * width + x])
                residuals.append(abs(center * 4 - neighbors) / 4)
                x += stepX
            }
            y += stepY
        }
        guard !residuals.isEmpty else { return 0 }
        let sorted = residuals.sorted()
        return clamp(sorted[sorted.count / 2] / 18)
    }

    /// 运动模糊强度，0…1。
    ///
    /// 方向性梯度比 + 整体清晰度联合估计：运动模糊沿运动方向抹平边缘，
    /// 使水平/垂直梯度能量明显失衡；纯失焦则各方向均匀衰减。
    /// 只在整体偏软（清晰度不高）时才报告运动模糊，避免把锐利照片的
    /// 正常方向性纹理（如栅栏、条纹）误判为运动模糊。
    func motionBlurScore() -> Double {
        guard width > 16, height > 16 else { return 0 }
        var horizontalEnergy = 0.0
        var verticalEnergy = 0.0
        let stepX = max(1, width / 128)
        let stepY = max(1, height / 128)
        var y = 1
        while y < height - 1 {
            var x = 1
            while x < width - 1 {
                let left = Double(pixels[y * width + x - 1])
                let right = Double(pixels[y * width + x + 1])
                let up = Double(pixels[(y - 1) * width + x])
                let down = Double(pixels[(y + 1) * width + x])
                horizontalEnergy += abs(right - left)
                verticalEnergy += abs(down - up)
                x += stepX
            }
            y += stepY
        }
        let total = horizontalEnergy + verticalEnergy
        guard total > 1 else { return 0 }
        // 方向失衡度：0 = 各向同性（失焦），1 = 完全单向（强运动模糊）
        let imbalance = abs(horizontalEnergy - verticalEnergy) / total
        // 整体清晰度低才归因于运动模糊；用拉普拉斯方差做门控
        let overall = sharpness(in: nil)
        let softness = 1 - clamp(log1p(overall) / log1p(1400))
        return clamp(imbalance * 2 * softness)
    }

    private struct RGBSample {
        let pixels: [UInt8]
        let width: Int
        let height: Int
        let varianceRG: Double
        let varianceYB: Double
    }

    private static func rgbPixels(_ image: CGImage, width: Int, height: Int) -> RGBSample? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return nil }

        let count = Double(width * height)
        var sumRG = 0.0
        var sumRG2 = 0.0
        var sumYB = 0.0
        var sumYB2 = 0.0
        var index = 0
        while index + 2 < pixels.count {
            let r = Double(pixels[index]) / 255
            let g = Double(pixels[index + 1]) / 255
            let b = Double(pixels[index + 2]) / 255
            let rg = r - g
            let yb = 0.5 * (r + g) - b
            sumRG += rg; sumRG2 += rg * rg
            sumYB += yb; sumYB2 += yb * yb
            index += 4
        }
        let meanRG = sumRG / count
        let meanYB = sumYB / count
        return RGBSample(
            pixels: pixels,
            width: width,
            height: height,
            varianceRG: sumRG2 / count - meanRG * meanRG,
            varianceYB: sumYB2 / count - meanYB * meanYB
        )
    }

    func expandedPixelRect(fromNormalized rect: CGRect, padding: CGFloat) -> CGRect? {
        guard rect.width > 0, rect.height > 0 else { return nil }
        return normalizedRect(rect, padding: padding)
    }

    private func normalizedRect(_ rect: CGRect, padding: CGFloat) -> CGRect? {
        let expanded = rect.insetBy(
            dx: -rect.width * padding,
            dy: -rect.height * padding
        )
        let normalized = expanded.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard normalized.width > 0.02, normalized.height > 0.02 else { return nil }

        // Vision uses a lower-left origin; the grayscale buffer uses top-left rows.
        let pixelRect = CGRect(
            x: normalized.minX * CGFloat(width),
            y: (1 - normalized.maxY) * CGFloat(height),
            width: normalized.width * CGFloat(width),
            height: normalized.height * CGFloat(height)
        )
        return pixelRect
    }

    func dHash() -> UInt64 {
        let targetWidth = 9
        let targetHeight = 8
        let blocks = PixelMath.blockSums(
            pixels,
            width: width,
            height: height,
            columns: targetWidth,
            rows: targetHeight
        )

        var hash: UInt64 = 0
        var bit = 0
        for row in 0..<targetHeight {
            for column in 0..<(targetWidth - 1) {
                let cell = row * targetWidth + column
                if blockMean(blocks, index: cell) < blockMean(blocks, index: cell + 1) {
                    hash |= (1 << UInt64(bit))
                }
                bit += 1
            }
        }
        return hash
    }

    /// 缩到 96×96 的亮度图，并额外算一张梯度图。
    /// 只用一张小图就能把“同场景不同瞬间”和“同一张照片”区分开。
    func thumbnailSignature() -> ThumbnailSignature {
        let side = ThumbnailSignature.side
        let blocks = PixelMath.blockSums(
            pixels,
            width: width,
            height: height,
            columns: side,
            rows: side
        )
        var luma = [UInt8](repeating: 0, count: side * side)
        for index in 0..<luma.count {
            let count = blocks.counts[index]
            luma[index] = count > 0
                ? UInt8(blocks.sums[index] / Double(count))
                : 0
        }

        var edge = [UInt8](repeating: 0, count: side * side)
        for y in 1..<(side - 1) {
            let row = y * side
            for x in 1..<(side - 1) {
                let gx = Int(luma[row + x + 1]) - Int(luma[row + x - 1])
                let gy = Int(luma[row + side + x]) - Int(luma[row - side + x])
                edge[row + x] = UInt8(min(255, abs(gx) + abs(gy)))
            }
        }

        let coarseSide = ThumbnailSignature.coarseSide
        let factor = side / coarseSide
        var coarse = [UInt8](repeating: 0, count: coarseSide * coarseSide)
        for cellY in 0..<coarseSide {
            for cellX in 0..<coarseSide {
                var sum = 0
                for y in 0..<factor {
                    let row = (cellY * factor + y) * side
                    for x in 0..<factor {
                        sum += Int(luma[row + cellX * factor + x])
                    }
                }
                coarse[cellY * coarseSide + cellX] = UInt8(sum / (factor * factor))
            }
        }

        return ThumbnailSignature(luma: luma, edge: edge, coarse: coarse)
    }

    /// 块平均；空块（图像比网格还小时会出现）按 0 处理，与原实现一致。
    private func blockMean(_ blocks: PixelMath.BlockSums, index: Int) -> Double {
        let count = blocks.counts[index]
        guard count > 0 else { return 0 }
        return blocks.sums[index] / Double(count)
    }
}

extension ColorSignature {
    init?(cgImage: CGImage) {
        let side = ColorSignature.side
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        var buffer = [UInt8](repeating: 0, count: side * side * 4)
        let created = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard created else { return nil }

        var red = [UInt8](repeating: 0, count: side * side)
        var green = [UInt8](repeating: 0, count: side * side)
        var blue = [UInt8](repeating: 0, count: side * side)
        for index in 0..<(side * side) {
            red[index] = buffer[index * 4]
            green[index] = buffer[index * 4 + 1]
            blue[index] = buffer[index * 4 + 2]
        }
        self.init(red: red, green: green, blue: blue)
    }
}
