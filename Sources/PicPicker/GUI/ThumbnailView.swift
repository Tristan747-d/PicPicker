import AppKit
import ImageIO
import SwiftUI

/// 从原文件解码的缩略图，带内存缓存；滚动时不会重复解码。
///
/// - `side == nil`：按 `aspectRatio` 填满父容器宽度。
/// - `side != nil`：固定边长，用于侧栏列表。
struct ThumbnailView: View {
    let record: ImageRecord
    var side: CGFloat?
    var aspectRatio: CGFloat?
    var fitWithinFrame = false
    /// 审阅图格按实际显示尺寸请求的预览长边；总览忽略。
    var targetPixel = 1600
    var onAspectRatioChange: ((CGFloat) -> Void)?

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: fitWithinFrame ? .fit : .fill)
            } else {
                ZStack {
                    Rectangle().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.22))
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .modifier(ThumbnailShape(side: side, aspectRatio: aspectRatio, image: image, fitWithinFrame: fitWithinFrame))
        .task(id: "\(record.url.path)|\(targetPixel)") {
            if let cached = ThumbnailStore.shared.image(for: record.url) {
                image = cached
                reportAspectRatio(cached)
            } else {
                let loaded = await ThumbnailStore.shared.load(record.url)
                image = loaded
                if let loaded { reportAspectRatio(loaded) }
            }
            // 每个可见图格自己按需升级到清晰预览，不依赖后台整批队列。
            guard ThumbnailStore.shared.needsUpgrade(record.url, to: targetPixel) else { return }
            guard let sharp = await ThumbnailStore.shared.preview(record.url, maxPixel: targetPixel) else { return }
            guard !Task.isCancelled else { return }
            image = sharp
            reportAspectRatio(sharp)
        }
    }

    private func reportAspectRatio(_ image: NSImage) {
        let ratio = image.size.width / max(1, image.size.height)
        if ratio.isFinite, ratio > 0 { onAspectRatioChange?(ratio) }
    }
}

/// 总览专用：固定用 640 px 缩略图，避免上百个格子同时解高清。
struct ThumbnailTile: View {
    let record: ImageRecord

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    Rectangle().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.22))
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: record.url) {
            if let cached = ThumbnailStore.shared.thumbnail(for: record.url) {
                image = cached
                return
            }
            image = await ThumbnailStore.shared.loadThumbnail(record.url)
        }
    }
}

private struct ThumbnailShape: ViewModifier {
    let side: CGFloat?
    let aspectRatio: CGFloat?
    let image: NSImage?
    let fitWithinFrame: Bool

    func body(content: Content) -> some View {
        if let side {
            content
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else if fitWithinFrame {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let ratio = image.map { $0.size.width / max(1, $0.size.height) } ?? aspectRatio ?? 4.0 / 3.0
            content
                .aspectRatio(ratio, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipped()
        }
    }
}

/// 缩略图解码与缓存。
final class ThumbnailStore: ObservableObject {
    static let shared = ThumbnailStore()

    /// 快速铺满整批用的 640 px 缩略图。
    private let thumbCache = NSCache<NSURL, NSImage>()
    /// 审阅阶段从前往后逐张替换的 1600 px 预览。
    private let previewCache = NSCache<NSURL, NSImage>()
    /// 记录每张预览的实际长边，避免用 NSImage.size 判断（RAW 的 size 可能是原图尺寸）。
    private let pixelCache = NSCache<NSURL, NSNumber>()
    private init() {
        thumbCache.countLimit = 400
        thumbCache.totalCostLimit = 300 * 1024 * 1024
        previewCache.countLimit = 300
        previewCache.totalCostLimit = 900 * 1024 * 1024
    }

    func image(for url: URL) -> NSImage? {
        previewCache.object(forKey: url as NSURL)
            ?? thumbCache.object(forKey: url as NSURL)
    }

    func thumbnail(for url: URL) -> NSImage? {
        thumbCache.object(forKey: url as NSURL)
    }

    /// 缓存里的图是否已经达到目标长边。
    func needsUpgrade(_ url: URL, to maxPixel: Int) -> Bool {
        guard previewCache.object(forKey: url as NSURL) != nil else { return true }
        let actual = pixelCache.object(forKey: url as NSURL)?.doubleValue ?? 0
        return actual < Double(maxPixel) * 0.95
    }

    /// 按需解码一张足够大的预览。不同目标尺寸会分别缓存，避免互相顶掉。
    func preview(
        _ url: URL,
        maxPixel: Int,
        priority: TaskPriority = .userInitiated
    ) async -> NSImage? {
        if !needsUpgrade(url, to: maxPixel),
           let cached = previewCache.object(forKey: url as NSURL) {
            return cached
        }
        // 请求足够大的长边，ImageIO 才会挑相机写入的大尺寸内嵌预览；
        // 只要 1200 px 时它会退回小预览，放大后发虚。
        guard let decoded = await decode(url, maxPixel: maxPixel, priority: priority) else { return nil }
        store(decoded, for: url, preview: true)
        return decoded
    }

    /// 审阅阶段后台预加载：按顺序低优先级解码，先填缓存，翻组时直接命中。
    func preload(_ urls: [URL]) async {
        // 让首屏和当前组先完成解码，预加载随后再占用空闲的解码槽。
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        for url in urls {
            guard !Task.isCancelled else { return }
            if thumbCache.object(forKey: url as NSURL) != nil { continue }
            if let decoded = await decode(url, maxPixel: 640, priority: .utility) {
                store(decoded, for: url, preview: false)
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    func load(_ url: URL) async -> NSImage? {
        if let cached = image(for: url) { return cached }
        guard let decoded = await decode(url, maxPixel: 640, priority: .userInitiated) else { return nil }
        store(decoded, for: url, preview: false)
        return decoded
    }

    /// 总览只读 640 px 缓存，绝不触发高清解码。
    func loadThumbnail(_ url: URL) async -> NSImage? {
        if let cached = thumbCache.object(forKey: url as NSURL) { return cached }
        guard let decoded = await decode(url, maxPixel: 640, priority: .utility) else { return nil }
        store(decoded, for: url, preview: false)
        return decoded
    }

    private func store(_ image: NSImage, for url: URL, preview: Bool) {
        let actualPixel = max(image.size.width, image.size.height)
        let cost = Int(image.size.width * image.size.height * 4)
        if preview {
            // 后台队列可能晚于可见图格完成；不要让 1600 px 顶掉已经解出的 2400 px。
            let existing = pixelCache.object(forKey: url as NSURL)?.doubleValue ?? 0
            guard actualPixel >= existing else { return }
            // 高分辨率预览就位后，640 px 缩略图不再需要，省下内存。
            thumbCache.removeObject(forKey: url as NSURL)
            previewCache.setObject(image, forKey: url as NSURL, cost: cost)
            pixelCache.setObject(NSNumber(value: Double(actualPixel)), forKey: url as NSURL)
        } else {
            thumbCache.setObject(image, forKey: url as NSURL, cost: cost)
        }
    }

    private func decode(
        _ url: URL,
        maxPixel: Int,
        priority: TaskPriority
    ) async -> NSImage? {
        // 高像素 RAW 的缩略图解码同样走 CoreImage，与分析任务争抢资源时
        // 会长时间不返回；限制同时解码数量，失败后再给一次机会。
        // 关键：并发名额按优先级排队，可见图格不会被后台队列饿死。
        // 清晰预览和 640 px 预加载使用两条独立通道：后台整批预加载
        // 不会占住可见图格的解码名额，否则首张高清要等十几秒。
        let gate = maxPixel >= 1200 ? Self.previewGate : Self.thumbGate
        return await gate.run(priority: priority) {
            var decoded: NSImage?
            for attempt in 0..<2 {
                decoded = await Self.decodeOffQueue(url, maxPixel: maxPixel)
                if decoded != nil { break }
                if attempt == 0 { try? await Task.sleep(nanoseconds: 400_000_000) }
            }
            return decoded
        }
    }

    /// 同时只让有限个 RAW 缩略图进入解码，避免 45 MP NEF 互相阻塞。
    private actor ConcurrencyGate {
        private let limit: Int
        private var running = 0
        private var waiting: [(priority: TaskPriority, id: UInt64, continuation: CheckedContinuation<Void, Never>)] = []
        private var nextID: UInt64 = 0

        init(limit: Int) { self.limit = limit }

        func acquire(priority: TaskPriority) async {
            if running < limit {
                running += 1
                return
            }
            let id = nextID
            nextID &+= 1
            await withCheckedContinuation { continuation in
                waiting.append((priority, id, continuation))
                // 高优先级插到队首，同优先级保持先进先出。
                waiting.sort {
                    if $0.priority.rawValue != $1.priority.rawValue {
                        return $0.priority.rawValue > $1.priority.rawValue
                    }
                    return $0.id < $1.id
                }
            }
        }

        func release() {
            if waiting.isEmpty {
                running -= 1
            } else {
                waiting.removeFirst().continuation.resume()
            }
        }

        func run<T>(priority: TaskPriority, _ body: @Sendable () async -> T) async -> T {
            await acquire(priority: priority)
            let value = await body()
            release()
            return value
        }
    }

    /// 640 px 预加载：并发 2，避免整批后台任务拖慢首屏。
    private static let thumbGate = ConcurrencyGate(limit: 2)
    /// 清晰预览：独立并发 2，只服务当前可见图格。
    private static let previewGate = ConcurrencyGate(limit: 2)

    private static let decodeQueue = DispatchQueue(
        label: "picpicker.thumbnail.decode",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private static func decodeOffQueue(
        _ url: URL,
        maxPixel: Int
    ) async -> NSImage? {
        await withCheckedContinuation { continuation in
            decodeQueue.async {
                continuation.resume(returning: decode(url, maxPixel: maxPixel))
            }
        }
    }

    private static func decode(_ url: URL, maxPixel: Int) -> NSImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) else {
            return nil
        }
        // 优先用相机写入的内嵌预览：45 MP NEF 从整幅 RAW 重解一张要 10–22 秒，
        // 内嵌预览只要 0.2–0.5 秒；只有文件没有预览时才回退到完整解码。
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        var cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
        // JPG 的 `IfAbsent` 会返回 EXIF 里 160×120 的缩略图，且不报错；
        // 只看 nil 会把它当成功，之后永远升不到高清。默认强制从原图生成，
        // 只有 RAW 整幅解码失败时才退回内嵌预览。
        let decodedMax = cgImage.map { max($0.width, $0.height) } ?? 0
        if cgImage == nil || decodedMax < Int(Double(maxPixel) * 0.75) {
            var fallback = thumbnailOptions
            fallback[kCGImageSourceCreateThumbnailFromImageAlways] = nil
            fallback[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
            cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, fallback as CFDictionary)
                ?? cgImage
        }
        guard let cgImage else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
