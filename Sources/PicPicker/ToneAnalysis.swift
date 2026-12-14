import CoreGraphics
import CoreImage
import Foundation

/// 判断高光/阴影是“还能拉回来”，还是已经没有任何细节。
///
/// - 8 位图像（JPG/HEIC/PNG 等）：被写成 255 / 0 的像素本身就不含信息，
///   直接按面积判定。
/// - RAW：渲染到 255 只说明当前色调曲线到头了，未必没有数据。先按 0 EV
///   找出可疑区域，再在 -3 EV / +3 EV 各解码一次；如果该区域仍然一片平坦
///   （标准差接近 0），才是真的没有细节。
struct ToneClipping {
    var whiteFraction = 0.0
    var blackFraction = 0.0
    var isDeadWhite = false
    var isDeadBlack = false
    var highlightRecoverable = false
    var shadowRecoverable = false
}

enum ToneAnalyzer {
    /// 画面里超过这个比例没有高光/阴影细节，才视为“死白/死黑”并排除出选片。
    /// 面积小的高光/暗部（灯光、反光、夜景天空）是正常画面，不参与判定。
    static let deadAreaThreshold = 0.35
    /// 只对超过这个比例的区域做 RAW 二次解码，避免拖慢整批扫描。
    ///
    /// 与 `deadAreaThreshold` 对齐：面积不到这里时，`isDeadWhite` / `isDeadBlack`
    /// 一定是 false，多解码一次不会改变任何输出，纯属浪费。
    static let rawCandidateThreshold = deadAreaThreshold
    /// -3 EV 下区域标准差低于该值，说明拉回来依然没有结构。
    static let flatSigma = 3.0
    /// 8 位图像没法二次解码，改用“未裁切部分是否还有细节”来判断：
    /// 归一化标准差低于该值，说明画面剩下部分也是一片平坦。
    static let flatDetailSigma = 0.10

    private static let whiteLevel: UInt8 = 254
    private static let blackLevel: UInt8 = 2
    private static let context = CIContext(
        options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!]
    )

    static func analyze(url: URL, isRaw: Bool, image: CGImage) -> ToneClipping {
        let width = min(512, image.width)
        let height = max(1, Int(Double(image.height) * Double(width) / Double(max(1, image.width))))

        guard let tone = grayPixels(from: image, width: width, height: height) else {
            return ToneClipping()
        }
        return analyze(
            url: url,
            isRaw: isRaw,
            toneMap: tone,
            width: width,
            height: height
        )
    }

    private static func analyze(
        url: URL,
        isRaw: Bool,
        toneMap: [UInt8],
        width: Int,
        height: Int
    ) -> ToneClipping {
        let pixelCount = Double(width * height)
        guard pixelCount > 0 else { return ToneClipping() }

        // 面积比例和“是否还有细节”都能从一张直方图里读出来，不必多次遍历像素。
        let histogram = PixelMath.histogram(toneMap, width: width, height: height)
        var result = ToneClipping()
        result.whiteFraction = Double(
            histogram[Int(whiteLevel)...].reduce(0, +)
        ) / pixelCount
        result.blackFraction = Double(
            histogram[...Int(blackLevel)].reduce(0, +)
        ) / pixelCount
        let isFlat = detailSigma(histogram) < flatDetailSigma

        let hasCandidate = max(result.whiteFraction, result.blackFraction) >= rawCandidateThreshold
        guard isRaw, hasCandidate else {
            result.isDeadWhite = isFlat && result.whiteFraction >= deadAreaThreshold
            result.isDeadBlack = isFlat && result.blackFraction >= deadAreaThreshold
            return result
        }

        let highlightNeeded = result.whiteFraction >= rawCandidateThreshold
        let shadowNeeded = result.blackFraction >= rawCandidateThreshold
        // 高光和阴影共用一次 0 EV 渲染。CIRAWFilter 的创建和 base 渲染都很贵，
        // 分开算等于把同一张 RAW 解两遍。
        let rawSigmas = rawStructure(
            url: url,
            highlight: highlightNeeded,
            shadow: shadowNeeded
        )
        let whiteSigma = rawSigmas?.highlight
        let blackSigma = rawSigmas?.shadow
        guard (!highlightNeeded || whiteSigma != nil),
              (!shadowNeeded || blackSigma != nil) else {
            // RAW 解码失败时退回保守判断：只按面积标记，不声称可恢复。
            result.isDeadWhite = isFlat && result.whiteFraction >= deadAreaThreshold
            result.isDeadBlack = isFlat && result.blackFraction >= deadAreaThreshold
            return result
        }

        result.isDeadWhite = result.whiteFraction >= deadAreaThreshold
            && (whiteSigma ?? flatSigma) < flatSigma
        result.isDeadBlack = result.blackFraction >= deadAreaThreshold
            && (blackSigma ?? flatSigma) < flatSigma
        result.highlightRecoverable = !result.isDeadWhite
            && result.whiteFraction >= rawCandidateThreshold
            && (whiteSigma ?? 0) >= flatSigma
        result.shadowRecoverable = !result.isDeadBlack
            && result.blackFraction >= rawCandidateThreshold
            && (blackSigma ?? 0) >= flatSigma
        return result
    }

    private struct RawStructure {
        var highlight: Double?
        var shadow: Double?
    }

    /// 一次创建 CIRAWFilter、一次渲染 0 EV 底图，再按需渲染 −3 EV / +3 EV。
    /// 返回 nil 表示 RAW 整体解码失败。
    private static func rawStructure(
        url: URL,
        highlight: Bool,
        shadow: Bool
    ) -> RawStructure? {
        guard let filter = CIRAWFilter(imageURL: url.standardizedFileURL) else { return nil }
        if #available(macOS 26.0, *) {
            filter.isHighlightRecoveryEnabled = true
        }
        guard let base = filter.outputImage,
              let size = nativeSize(of: base),
              // 0 EV 底图只渲染一次：它既是掩码来源，也是高光/阴影共用的参照。
              let basePixels = nativePixels(from: base, size: size) else {
            return nil
        }

        var result = RawStructure()
        if highlight {
            result.highlight = structureSigma(
                base: base,
                basePixels: basePixels,
                size: size,
                exposure: -3.0,
                isCandidate: { $0 >= whiteLevel }
            )
        }
        if shadow {
            result.shadow = structureSigma(
                base: base,
                basePixels: basePixels,
                size: size,
                exposure: 3.0,
                isCandidate: { $0 <= blackLevel }
            )
        }
        return result
    }

    /// 在指定的曝光偏移下，检查可疑区域是否出现结构。
    private static func structureSigma(
        base: CIImage,
        basePixels: [UInt8],
        size: (width: Int, height: Int),
        exposure: Double,
        isCandidate: (UInt8) -> Bool
    ) -> Double? {
        // 掩码来自 0 EV 底图，移位图在同一坐标系下渲染，两者天然对齐。
        let shifted = base.applyingFilter(
            "CIExposureAdjust",
            parameters: [kCIInputEVKey: exposure]
        )
        guard let shiftedPixels = nativePixels(from: shifted, size: size) else {
            return nil
        }
        return PixelMath.maskedStandardDeviation(
            shiftedPixels,
            mask: basePixels.map { isCandidate($0) ? 1 : 0 }
        )
    }

    private static func grayPixels(from image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress, let context = CGContext(
                data: base,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return false
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? pixels : nil
    }

    private static func nativeSize(of image: CIImage) -> (width: Int, height: Int)? {
        let extent = image.extent.integral
        let width = Int(extent.width.rounded())
        let height = Int(extent.height.rounded())
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }

    /// 按 RAW 原生分辨率渲染成 8 位灰度。
    ///
    /// 这里刻意不做任何缩放。`flatSigma` 是在原生分辨率上标定的，实测把同一张
    /// 图降到 512 px 会让 σ 从 1.7 抬到 3.0、从 4.3 压到 2.9，直接翻转
    /// “死黑 / 可保留”的判定。也不裁中心区域：死黑常贴在画面边缘，裁掉后掩码
    /// 变空，`maskedStandardDeviation` 会返回 0 而误标死黑。
    /// 代价是每次约 1–2 秒，所以只在裁切面积真正超过 `deadAreaThreshold` 时才调用。
    private static func nativePixels(
        from image: CIImage,
        size: (width: Int, height: Int)
    ) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: size.width * size.height)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let base = buffer.baseAddress else { return false }
            context.render(
                image,
                toBitmap: base,
                rowBytes: size.width,
                bounds: CGRect(x: 0, y: 0, width: size.width, height: size.height),
                format: .L8,
                colorSpace: CGColorSpaceCreateDeviceGray()
            )
            return true
        }
        return rendered ? pixels : nil
    }

    /// 去掉已经写到 255 / 0 的像素之后，剩下区域的归一化标准差。
    ///
    /// 夜景照片大片黑、逆光照片大片白都是正常画面；只有“剩下部分也没有细节”
    /// 才说明这张确实拍废了。
    private static func detailSigma(_ histogram: [Int]) -> Double {
        var count = 0.0
        var sum = 0.0
        var sumSquares = 0.0
        for value in (Int(blackLevel) + 1)..<Int(whiteLevel) {
            let repeats = Double(histogram[value])
            guard repeats > 0 else { continue }
            let normalized = Double(value) / 255
            count += repeats
            sum += normalized * repeats
            sumSquares += normalized * normalized * repeats
        }
        guard count > 0 else { return 0 }
        let mean = sum / count
        return max(0, sumSquares / count - mean * mean).squareRoot()
    }
}
