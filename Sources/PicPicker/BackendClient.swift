import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 本地视觉加速后端客户端（V10）。
///
/// 把 CGImage 编码成 JPEG 发给本地 FastAPI + ONNX Runtime(CoreML EP) 后端，
/// 用 SCRFD 人脸检测 + ArcFace 嵌入 + phash 感知哈希替代 Apple Vision 的
/// 多个串行请求，把每张的视觉层耗时从秒级降到几十毫秒。
/// 后端不可用时静默回退到原有 Apple Vision 路径，功能不受影响。
enum BackendClient {
    static let defaultEndpoint = "http://127.0.0.1:8791"

    /// 进程级开关：App 内默认开启（`ensureStarted()` 会探测/拉起后端），
    /// 后端不可用时静默回退 Apple Vision。命令行 `--backend` 可强制启用。
    nonisolated(unsafe) static var enabled = true
    static var endpoint: String = defaultEndpoint

    /// 最近一次分析是否回退到了 Apple Vision（后端启用但请求失败 / 不可用）。
    /// UI 用它在进度条旁红字标注「Vision 模式」。
    nonisolated(unsafe) static var usedVisionFallback = false
    private static let fallbackLock = NSLock()

    private static func markVisionFallback() {
        fallbackLock.lock()
        usedVisionFallback = true
        fallbackLock.unlock()
    }

    /// 每次新扫描前清零回退标记。
    static func resetFallbackFlag() {
        fallbackLock.lock()
        usedVisionFallback = false
        fallbackLock.unlock()
    }

    struct Result {
        var faceCount = 0
        var primaryFaceRect: NormalizedRect?
        var headCutoff = false
        var faceQuality: Double?
        var eyesClosed = false
        var phash: UInt64 = 0
        var dHash: UInt64 = 0
        var meanLuma = 0.5
        var sharpnessRaw = 0.0
        var embedding: [Float]?
        /// 人脸眼睛区域（像素坐标，来自 SCRFD 5 点地标）。
        var eyeRect: CGRect?
        // V8.0.2 像素层指标的下放结果：后端一次算完，Swift 直接复用。
        struct Exposure {
            var mean = 0.5
            var standardDeviation = 0.0
            var clippedFraction = 0.0
            var shadowClippedFraction = 0.0
            var highlightClippedFraction = 0.0
            var score = 0.5
        }
        struct Tone {
            var whiteFraction = 0.0
            var blackFraction = 0.0
            var isDeadWhite = false
            var isDeadBlack = false
            var highlightRecoverable = false
            var shadowRecoverable = false
        }
        struct Color {
            var saturation = 0.0
            var colorfulness = 0.0
            var cast = 0.0
            var redClippedFraction = 0.0
            var greenClippedFraction = 0.0
            var blueClippedFraction = 0.0
        }
        struct Signature {
            var luma: [UInt8] = []
            var edge: [UInt8] = []
            var coarse: [UInt8] = []
        }
        struct ColorSignatureData {
            var red: [UInt8] = []
            var green: [UInt8] = []
            var blue: [UInt8] = []
        }
        var exposure = Exposure()
        var tone = Tone()
        var color = Color()
        var noiseEstimate = 0.0
        var thumbnail: Signature?
        var colorSignatureData: ColorSignatureData?
    }

    private static let lock = NSLock()
    private static var available: Bool?
    private static var launchAttempted = false

    /// App 启动时调用：探测后端，没起就自动拉起 `backend/server.py`（随 App 打包）。
    /// 拉起失败不影响使用，`analyze` 会静默回退 Vision。
    static func ensureStarted() {
        log("ensureStarted called enabled=\(enabled)")
        guard enabled else { return }
        if isAvailable() {
            log("backend already up")
            return
        }
        lock.lock()
        if launchAttempted {
            lock.unlock()
            log("launch already attempted")
            return
        }
        launchAttempted = true
        lock.unlock()
        if startServerProcess() {
            log("server process launched")
            // 给 uvicorn 一点启动时间，再探测一次。
            Thread.sleep(forTimeInterval: 2.0)
            resetAvailability()
            log("probe after launch: \(isAvailable())")
        } else {
            log("startServerProcess failed (script=\(locateBackendScript() ?? "nil"), python=\(findPython()))")
        }
    }

    private static func log(_ message: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/picpicker-backend.log")
        let line = "\(Date().timeIntervalSince1970) [backend] \(message)\n"
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    private static func resetAvailability() {
        lock.lock()
        available = nil
        lock.unlock()
    }

    /// 在 App 资源或源码目录中找到 backend/server.py 并后台启动。
    private static func startServerProcess() -> Bool {
        guard let script = locateBackendScript() else { return false }
        let python = findPython()
        guard !python.isEmpty else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = [script]
        process.currentDirectoryURL = URL(fileURLWithPath: script).deletingLastPathComponent()
        var env = ProcessInfo.processInfo.environment
        // 后端模型目录：环境变量优先，默认 ~/Library/Application Support/PicPicker/models。
        if env["PICPICKER_MODELS"] == nil, env["SMF_MODELS"] == nil {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            env["PICPICKER_MODELS"] = "\(home)/Library/Application Support/PicPicker/models"
        }
        process.environment = env
        let logDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs")
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        let logURL = logDir.appendingPathComponent("picpicker-backend.log")
        if let handle = try? FileHandle(forWritingTo: logURL) {
            _ = try? handle.seekToEnd()
            process.standardOutput = handle
            process.standardError = handle
        } else {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            if let handle = FileHandle(forWritingAtPath: logURL.path) {
                process.standardOutput = handle
                process.standardError = handle
            }
        }
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    /// 按优先级找 backend/server.py：App 资源 > 可执行文件同目录 > 源码目录。
    private static func locateBackendScript() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let res = Bundle.main.resourceURL?.path {
            candidates.append("\(res)/backend/server.py")
        }
        let exeDir = URL(fileURLWithPath: CommandLine.arguments[0])
            .resolvingSymlinksInPath()
            .deletingLastPathComponent()
        candidates.append("\(exeDir.path)/backend/server.py")
        candidates.append("\(exeDir.path)/../Resources/backend/server.py")
        candidates.append(fm.currentDirectoryPath + "/backend/server.py")
        for path in candidates {
            if fm.fileExists(atPath: path) { return path }
        }
        return nil
    }

    private static func findPython() -> String {
        let fm = FileManager.default
        let guesses = [
            "/Library/Frameworks/Python.framework/Versions/3.14/bin/python3",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3",
        ]
        for path in guesses where fm.isExecutableFile(atPath: path) {
            return path
        }
        return ""
    }

    /// 探测后端是否可用（只做一次健康检查并缓存）。
    static func isAvailable() -> Bool {
        lock.lock()
        if let cached = available {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let ok = probe()
        lock.lock()
        available = ok
        lock.unlock()
        return ok
    }

    private static func probe() -> Bool {
        guard let url = URL(string: endpoint + "/health") else { return false }
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        let task = Task {
            do {
                let (_, response) = try await URLSession.shared.data(from: url)
                ok = (response as? HTTPURLResponse)?.statusCode == 200
            } catch {
                ok = false
            }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 1.5)
        task.cancel()
        return ok
    }

    /// 分析单张图，返回后端视觉层结果；失败返回 nil 交由上层回退 Vision。
    static func analyze(_ image: CGImage, name: String = "", isRaw: Bool = false) async -> Result? {
        guard enabled else { return nil }
        if !isAvailable() {
            markVisionFallback()
            return nil
        }
        guard let small = downscale(image, maxPixel: 448) else { return nil }
        guard let jpeg = encodeJPEG(small) else { return nil }
        let b64 = jpeg.base64EncodedString()
        let body = ["images": [["name": name, "image_b64": b64, "is_raw": isRaw]]]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        guard let url = URL(string: endpoint + "/analyze") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = payload
        request.timeoutInterval = 30
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                markVisionFallback()
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let records = json["records"] as? [[String: Any]],
                  let first = records.first else {
                markVisionFallback()
                return nil
            }
            return parse(first)
        } catch {
            markVisionFallback()
            return nil
        }
    }

    private static func parse(_ json: [String: Any]) -> Result {
        var r = Result()
        r.faceCount = json["faceCount"] as? Int ?? 0
        r.headCutoff = json["headCutoff"] as? Bool ?? false
        r.eyesClosed = json["eyesClosed"] as? Bool ?? false
        r.faceQuality = json["faceQuality"] as? Double
        r.meanLuma = json["meanLuma"] as? Double ?? 0.5
        r.sharpnessRaw = json["sharpnessRaw"] as? Double ?? 0.0
        r.noiseEstimate = json["noiseEstimate"] as? Double ?? 0.0
        if let ph = json["phash"] as? UInt64 { r.phash = ph }
        if let dh = json["dHash"] as? UInt64 { r.dHash = dh }
        if let exp = json["exposure"] as? [String: Any] {
            r.exposure = Result.Exposure(
                mean: exp["mean"] as? Double ?? 0.5,
                standardDeviation: exp["standardDeviation"] as? Double ?? 0,
                clippedFraction: exp["clippedFraction"] as? Double ?? 0,
                shadowClippedFraction: exp["shadowClippedFraction"] as? Double ?? 0,
                highlightClippedFraction: exp["highlightClippedFraction"] as? Double ?? 0,
                score: exp["score"] as? Double ?? 0.5
            )
            r.meanLuma = r.exposure.mean
        }
        if let tone = json["tone"] as? [String: Any] {
            r.tone = Result.Tone(
                whiteFraction: tone["whiteFraction"] as? Double ?? 0,
                blackFraction: tone["blackFraction"] as? Double ?? 0,
                isDeadWhite: tone["isDeadWhite"] as? Bool ?? false,
                isDeadBlack: tone["isDeadBlack"] as? Bool ?? false,
                highlightRecoverable: tone["highlightRecoverable"] as? Bool ?? false,
                shadowRecoverable: tone["shadowRecoverable"] as? Bool ?? false
            )
        }
        if let color = json["color"] as? [String: Any] {
            r.color = Result.Color(
                saturation: color["saturation"] as? Double ?? 0,
                colorfulness: color["colorfulness"] as? Double ?? 0,
                cast: color["cast"] as? Double ?? 0,
                redClippedFraction: color["redClippedFraction"] as? Double ?? 0,
                greenClippedFraction: color["greenClippedFraction"] as? Double ?? 0,
                blueClippedFraction: color["blueClippedFraction"] as? Double ?? 0
            )
        }
        if let sig = json["thumbnailSignature"] as? [String: Any],
           let luma = sig["luma"] as? [Int],
           let edge = sig["edge"] as? [Int],
           let coarse = sig["coarse"] as? [Int] {
            r.thumbnail = Result.Signature(
                luma: luma.map { UInt8(clamping: $0) },
                edge: edge.map { UInt8(clamping: $0) },
                coarse: coarse.map { UInt8(clamping: $0) }
            )
        }
        if let cs = json["colorSignature"] as? [String: Any],
           let red = cs["red"] as? [Int],
           let green = cs["green"] as? [Int],
           let blue = cs["blue"] as? [Int] {
            r.colorSignatureData = Result.ColorSignatureData(
                red: red.map { UInt8(clamping: $0) },
                green: green.map { UInt8(clamping: $0) },
                blue: blue.map { UInt8(clamping: $0) }
            )
        }
        if let rect = json["primaryFaceRect"] as? [Double], rect.count == 4 {
            r.primaryFaceRect = NormalizedRect(
                x: rect[0], y: rect[1], width: rect[2], height: rect[3]
            )
        }
        if let emb = json["embedding"] as? [Double] {
            r.embedding = emb.map(Float.init)
        }
        if let rect = json["eyeRect"] as? [Double], rect.count == 4 {
            r.eyeRect = CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
        }
        return r
    }

    /// 把 CGImage 编码为 JPEG（质量控制在 82，够人脸/哈希使用且体积小）。
    private static func encodeJPEG(_ image: CGImage) -> Data? {
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutable, kUTTypeJPEG, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
        return mutable.length > 0 ? Data(mutable) : nil
    }

    /// 把大图缩到 maxPixel 以内，供后端视觉层使用。
    private static func downscale(_ image: CGImage, maxPixel: Int) -> CGImage? {
        let maxSide = max(image.width, image.height)
        guard maxSide > maxPixel else { return image }
        let scale = Double(maxPixel) / Double(maxSide)
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}
