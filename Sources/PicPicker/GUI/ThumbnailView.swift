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
    var onAspectRatioChange: ((CGFloat) -> Void)?

    @State private var image: NSImage?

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
            if let cached = ThumbnailStore.shared.image(for: record.url) {
                image = cached
                reportAspectRatio(cached)
                return
            }
            let loaded = await ThumbnailStore.shared.load(record.url)
            image = loaded
            if let loaded { reportAspectRatio(loaded) }
        }
    }

    private func reportAspectRatio(_ image: NSImage) {
        let ratio = image.size.width / max(1, image.size.height)
        if ratio.isFinite, ratio > 0 { onAspectRatioChange?(ratio) }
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
final class ThumbnailStore {
    static let shared = ThumbnailStore()

    private let cache = NSCache<NSURL, NSImage>()
    private let queue = DispatchQueue(
        label: "picpicker.thumbnails",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private init() {
        cache.countLimit = 600
    }

    func image(for url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    func load(_ url: URL) async -> NSImage? {
        if let cached = image(for: url) { return cached }
        let image: NSImage? = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.decode(url))
            }
        }
        if let image {
            cache.setObject(image, forKey: url as NSURL)
        }
        return image
    }

    private static func decode(_ url: URL) -> NSImage? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
