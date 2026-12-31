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

    /// 进程级开关，由命令行 `--backend` / 设置项打开；关闭或后端不可用时走 Vision。
    nonisolated(unsafe) static var enabled = false
    static var endpoint: String = defaultEndpoint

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
        guard enabled, isAvailable() else { return nil }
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
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let records = json["records"] as? [[String: Any]],
                  let first = records.first else { return nil }
            return parse(first)
        } catch {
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
