import SwiftUI

/// 右侧栏：跟随鼠标悬停实时显示该照片的 EXIF。
struct InspectorPanel: View {
    @EnvironmentObject private var model: AppViewModel

    @State private var exif: PhotoEXIF?
    @State private var loadedURL: URL?

    private var record: ImageRecord? {
        model.hoveredRecord ?? model.inspectedRecord ?? model.keyboardTargetRecord
    }

    private var isHovering: Bool { model.hoveredRecord != nil }
    private var isLocked: Bool {
        model.hoveredRecord == nil && (model.inspectedRecord ?? model.keyboardTargetRecord) != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: isHovering ? "cursorarrow.rays" : "info.circle")
                    .foregroundStyle(.secondary)
                if isHovering {
                    Text("悬停照片信息")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                } else if isLocked {
                    Text("已锁定 · 可移入侧栏操作")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)

            Divider()

            if let record {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.originalName)
                            .font(.callout.weight(.semibold))
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if let target = record.targetName, target != record.originalName {
                            Text(target)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    if let exif {
                        ShoulderInfoCard(exif: exif)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    StatusSection(record: record)

                    Divider()

                    GeometryReader { geometry in
                        // 评分面板按剩余高度缩放字号，保证一屏看全、不出现滚动。
                        let scale = min(1.22, max(0.80, geometry.size.height / 400))
                        ScoreCard(record: record, scale: scale)
                            .frame(width: geometry.size.width, alignment: .topLeading)
                    }
                    .frame(maxHeight: .infinity)

                    HStack(spacing: 6) {
                        Button {
                            model.open(record)
                        } label: {
                            Label("打开", systemImage: "arrow.up.forward.app")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(14)
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.regularMaterial)
                    .blur(radius: 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(14)
                    .accessibilityHidden(true)
            }
        }
        .background(.regularMaterial)
        .task(id: record?.url) {
            guard let url = record?.url else {
                exif = nil
                loadedURL = nil
                return
            }
            if loadedURL == url, exif?.camera != nil { return }
            let value = await EXIFStore.shared.load(url)
            guard record?.url == url else { return }
            exif = value
            loadedURL = url
        }
    }

    fileprivate static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
}

private struct ShoulderInfoCard: View {
    let exif: PhotoEXIF

    private var captureTime: String? {
        exif.captureDate.map { InspectorPanel.dateFormatter.string(from: $0) }
    }

    private var whiteBalanceValue: String? {
        if let whiteBalance = exif.whiteBalance, whiteBalance.hasPrefix("手动") {
            return whiteBalance
        }
        return exif.lightSource ?? exif.whiteBalance
    }

    var body: some View {
        VStack(spacing: 0) {
            ShoulderRow(values: [exif.exposureMode, exif.shutter, exif.iso.map { "ISO \($0)" }, exif.aperture].compactMap { $0 }, size: 24)
            ShoulderRow(values: [exif.camera, exif.focalLength].compactMap { $0 }, size: 23)
            if let photographer = exif.photographer {
                HStack(spacing: 9) {
                    if let avatar = PhotographerAvatars.shared.image(named: photographer) {
                        Image(nsImage: avatar)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                            .frame(width: 30, height: 30)
                            .clipShape(Circle())
                            .overlay { Circle().strokeBorder(.white.opacity(0.65), lineWidth: 1) }
                    }
                    Text(photographer)
                        .font(.system(size: 18, weight: .medium, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.12)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 48)
            }
            ShoulderRow(values: [exif.megapixels, exif.bitDepth, exif.colorSpace].compactMap { $0 }, size: 21)
            ShoulderRow(values: [exif.pixelSize, whiteBalanceValue].compactMap { $0 }, size: 21)
            if exif.lens != nil || exif.aperture != nil {
                ShoulderRow(values: [exif.lens].compactMap { $0 }, size: 18)
            }
            if exif.exposureBias != nil || exif.flash != nil {
                ShoulderRow(values: [exif.exposureBias, exif.flash].compactMap { $0 }, size: 20, highlight: true)
            }
            if captureTime != nil {
                ShoulderRow(values: [captureTime].compactMap { $0 }, size: 18)
            }
            if let fileFormat = exif.fileFormat {
                ShoulderRow(values: [fileFormat], size: 17)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct ShoulderRow: View {
    let values: [String]
    let size: CGFloat
    var highlight = false

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                Text(value)
                    .font(.system(size: size, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(highlight ? Color(red: 1, green: 0.79, blue: 0.38) : .white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.12)
                    .allowsTightening(true)
                    .frame(maxWidth: .infinity, alignment: values.count >= 3 ? .center : (values.count == 1 || index == 0 ? .leading : .trailing))
                    .accessibilityLabel(value)
            }
        }
        .frame(minHeight: size > 22 ? 58 : 48)
        .textSelection(.enabled)
    }
}

/// 头像目录由本机配置决定，按姓名精确匹配；文件不存在时不占位。
final class PhotographerAvatars {
    static let shared = PhotographerAvatars()

    private let cache = NSCache<NSString, NSImage>()
    private var filesByStem: [String: URL]?
    private let directory: URL = {
        if let configured = UserDefaults.standard.string(forKey: "PicPicker.avatarDirectory"),
           !configured.isEmpty {
            return URL(fileURLWithPath: (configured as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PicPicker/avatars", isDirectory: true)
    }()

    private init() {
        cache.countLimit = 80
    }

    func image(named name: String) -> NSImage? {
        if let cached = cache.object(forKey: name as NSString) { return cached }
        guard let url = avatarURL(named: name) else { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 120
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.setObject(image, forKey: name as NSString)
        return image
    }

    /// 头像文件名可能带设备后缀，例如「姓名 Z7_2.png」。
    /// 先找完全同名文件，再找「姓名 + 空格」开头的文件。
    private func avatarURL(named name: String) -> URL? {
        let stem = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.isEmpty else { return nil }
        if filesByStem == nil {
            let keys: Set<URLResourceKey> = [.isRegularFileKey]
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            )) ?? []
            var map: [String: URL] = [:]
            for url in urls {
                let ext = url.pathExtension.lowercased()
                guard ["png", "jpg", "jpeg", "heic", "webp"].contains(ext) else { continue }
                let stem = url.deletingPathExtension().lastPathComponent
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                map[stem] = url
            }
            filesByStem = map
        }
        guard let files = filesByStem else { return nil }
        if let exact = files[stem] { return exact }
        let prefix = stem + " "
        return files
            .filter { $0.key.hasPrefix(prefix) }
            .sorted { $0.key < $1.key }
            .first?.value
    }
}

struct StatusSection: View {
    let record: ImageRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !record.redReasons.isEmpty {
                Label(record.redReasonText, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            if !record.yellowReasons.isEmpty {
                Label(record.yellowReasonText, systemImage: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            if record.isBlurry {
                Label("虚焦（将移入「虚焦」目录）", systemImage: "camera.filters")
                    .font(.caption)
                    .foregroundStyle(.brown)
            }
            if record.redReasons.isEmpty, record.yellowReasons.isEmpty, !record.isBlurry {
                Label("无明显问题", systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            HStack(spacing: 12) {
                if let score = Optional(record.score) {
                    Text("综合 \(String(format: "%.3f", score))")
                }
                if let distance = record.distanceToBest {
                    Text("与最佳距离 \(String(format: "%.3f", distance))")
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// EXIF 内存缓存：悬停切换时避免重复读盘。
final class EXIFStore {
    static let shared = EXIFStore()
    private let cache = NSCache<NSURL, EXIFBox>()
    private let queue = DispatchQueue(label: "picpicker.exif", qos: .userInitiated)

    private init() {
        cache.countLimit = 800
    }

    func load(_ url: URL) async -> PhotoEXIF {
        if let boxed = cache.object(forKey: url as NSURL) { return boxed.value }
        let value: PhotoEXIF = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: EXIFReader.read(url: url))
            }
        }
        cache.setObject(EXIFBox(value), forKey: url as NSURL)
        return value
    }
}

private final class EXIFBox: NSObject {
    let value: PhotoEXIF
    init(_ value: PhotoEXIF) { self.value = value }
}
