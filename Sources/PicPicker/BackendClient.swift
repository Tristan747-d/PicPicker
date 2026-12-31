import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 筛图魔方方案后端客户端（V10）。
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
    static func analyze(_ image: CGImage, name: String = "") async -> Result? {
        guard enabled, isAvailable() else { return nil }
        guard let data = encodeJPEG(image) else { return nil }
        let b64 = data.base64EncodedString()
        let body = ["images": [["name": name, "image_b64": b64]]]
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
        if let ph = json["phash"] as? UInt64 { r.phash = ph }
        if let dh = json["dHash"] as? UInt64 { r.dHash = dh }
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
}
