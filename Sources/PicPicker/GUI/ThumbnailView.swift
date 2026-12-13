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
    /// 总览里的小格子只需要 640 px，避免把 1600 px 预览也塞进去。
    var preferThumbnail = false
    var onAspectRatioChange: ((CGFloat) -> Void)?

    @State private var image: NSImage?
    @ObservedObject private var store = ThumbnailStore.shared

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.medium)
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
        .task(id: record.url) {
            if let cached = ThumbnailStore.shared.image(for: record.url, preferThumbnail: preferThumbnail) {
                image = cached
                reportAspectRatio(cached)
                return
            }
            let loaded = await ThumbnailStore.shared.load(record.url, preferThumbnail: preferThumbnail)
            image = loaded
            if let loaded { reportAspectRatio(loaded) }
        }
        .onChange(of: store.revision) { _, _ in
            // 后台把某张图升级成高分辨率预览后，只替换对应视图。
            guard !preferThumbnail,
                  let upgraded = store.image(for: record.url), upgraded !== image else { return }
            image = upgraded
        }
    }

    private func reportAspectRatio(_ image: NSImage) {
        let ratio = image.size.width / max(1, image.size.height)
        if ratio.isFinite, ratio > 0 { onAspectRatioChange?(ratio) }
    }
}

/// 总览专用：不订阅高分辨率升级通知，避免上百个格子随后台刷新反复重建。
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
            if let cached = ThumbnailStore.shared.image(for: record.url, preferThumbnail: true) {
                image = cached
                return
            }
            image = await ThumbnailStore.shared.load(record.url, preferThumbnail: true)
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
    /// 每升级一张图递增，供可见视图刷新。
    @Published private(set) var revision = 0
    private let queue = DispatchQueue(
        label: "picpicker.thumbnails",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private init() {
        thumbCache.countLimit = 400
        thumbCache.totalCostLimit = 300 * 1024 * 1024
        previewCache.countLimit = 300
        previewCache.totalCostLimit = 900 * 1024 * 1024
    }

    func image(for url: URL, preferThumbnail: Bool = false) -> NSImage? {
        if preferThumbnail {
            return thumbCache.object(forKey: url as NSURL)
                ?? previewCache.object(forKey: url as NSURL)
        }
        return previewCache.object(forKey: url as NSURL)
            ?? thumbCache.object(forKey: url as NSURL)
    }

    /// 审阅阶段后台预加载：按顺序低优先级解码，先填缓存，翻组时直接命中。
    func preload(_ urls: [URL]) async {
        // 让首屏和当前组先完成解码，预加载随后再占用空闲的解码槽。
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        for url in urls {
            guard !Task.isCancelled else { return }
            if thumbCache.object(forKey: url as NSURL) != nil { continue }
            if let decoded = await decode(url, maxPixel: 640) {
                store(decoded, for: url, preview: false)
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    /// 缩略图铺满后，从前往后逐张替换成更高分辨率的预览。
    /// 每张之间留一点间隔，避免和用户的翻组操作抢资源。
    func upgrade(_ urls: [URL]) async {
        for url in urls {
            guard !Task.isCancelled else { return }
            if previewCache.object(forKey: url as NSURL) != nil {
                // 已经升级过的图也要触发一次刷新，切组时才能立即显示高清。
                await MainActor.run { self.revision &+= 1 }
                continue
            }
            if let decoded = await decode(url, maxPixel: 1600) {
                store(decoded, for: url, preview: true)
                // 每张解码完立即刷新；可见组通常只有几张，不会造成总览抖动。
                await MainActor.run { self.revision &+= 1 }
            }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        await MainActor.run { self.revision &+= 1 }
    }

    func load(_ url: URL, preferThumbnail: Bool = false) async -> NSImage? {
        if preferThumbnail {
            if let cached = thumbCache.object(forKey: url as NSURL) { return cached }
            guard let decoded = await decode(url, maxPixel: 640) else { return nil }
            store(decoded, for: url, preview: false)
            return decoded
        }
        if let cached = image(for: url) { return cached }
        guard let decoded = await decode(url, maxPixel: 640) else { return nil }
        store(decoded, for: url, preview: false)
        return decoded
    }

    private func store(_ image: NSImage, for url: URL, preview: Bool) {
        let cost = Int(image.size.width * image.size.height * 4)
        if preview {
            // 高分辨率预览就位后，640 px 缩略图不再需要，省下内存。
            thumbCache.removeObject(forKey: url as NSURL)
            previewCache.setObject(image, forKey: url as NSURL, cost: cost)
        } else {
            thumbCache.setObject(image, forKey: url as NSURL, cost: cost)
        }
    }

    private func decode(_ url: URL, maxPixel: Int) async -> NSImage? {
        // 高像素 RAW 的缩略图解码同样走 CoreImage，与分析任务争抢资源时
        // 会长时间不返回；限制同时解码数量，失败后再给一次机会。
        await Self.rawGate.run {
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
        private var waiting: [CheckedContinuation<Void, Never>] = []

        init(limit: Int) { self.limit = limit }

        func acquire() async {
            if running < limit {
                running += 1
                return
            }
            await withCheckedContinuation { waiting.append($0) }
        }

        func release() {
            if waiting.isEmpty {
                running -= 1
            } else {
                waiting.removeFirst().resume()
            }
        }

        func run<T>(_ body: @Sendable () async -> T) async -> T {
            await acquire()
            let value = await body()
            release()
            return value
        }
    }

    private static let rawGate = ConcurrencyGate(limit: 2)

    private static let decodeQueue = DispatchQueue(
        label: "picpicker.thumbnail.decode",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private static func decodeOffQueue(_ url: URL, maxPixel: Int) async -> NSImage? {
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
        // 优先使用相机写入的内嵌预览：45 MP NEF 从整幅 RAW 重解一张要 10–22 秒，
        // 内嵌预览只要 0.2–0.5 秒；只有文件没有预览时才回退到完整解码。
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true
        ]
        var cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
        if cgImage == nil {
            var fallback = thumbnailOptions
            fallback[kCGImageSourceCreateThumbnailFromImageIfAbsent] = nil
            fallback[kCGImageSourceCreateThumbnailFromImageAlways] = true
            cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, fallback as CFDictionary)
        }
        guard let cgImage else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
