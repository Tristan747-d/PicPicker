import Foundation
import ImageIO

/// 审阅时展示的完整 EXIF 信息。按需读取并缓存，不参与分析流程。
struct PhotoEXIF: Sendable {
    var fileName: String
    var camera: String?
    var lens: String?
    var aperture: String?
    var shutter: String?
    var iso: Int?
    var focalLength: String?
    var captureDate: Date?
    var flash: String?
    var pixelSize: String?
    var fileSize: String?
    var exposureBias: String?
    var whiteBalance: String?
    var exposureMode: String?
    var megapixels: String?
    var bitDepth: String?
    var colorSpace: String?
    var lightSource: String?
    var fileFormat: String?
    /// 由本机可选设备名单提供；默认不存在，也不在公开仓库里内置个人数据。
    var photographer: String?

    var isEmpty: Bool {
        camera == nil && lens == nil && aperture == nil && shutter == nil && iso == nil
            && focalLength == nil && captureDate == nil && flash == nil
    }
}

enum EXIFReader {
    static func read(url: URL) -> PhotoEXIF {
        var info = PhotoEXIF(fileName: url.lastPathComponent)
        info.fileSize = fileSizeString(url)
        info.fileFormat = url.pathExtension.uppercased()

        guard let source = CGImageSourceCreateWithURL(
            url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary
        ), let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return info
        }

        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]

        let make = (tiff?[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces)
        let model = (tiff?[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces)
        info.camera = cameraModelName(model: model, make: make)
        info.photographer = PhotographerDirectory.shared.photographer(forCamera: info.camera)

        if let lens = (exif?[kCGImagePropertyExifLensModel] as? String)?.trimmingCharacters(in: .whitespaces),
           !lens.isEmpty {
            info.lens = lens
        }

        if let value = exif?[kCGImagePropertyExifFNumber] as? NSNumber {
            info.aperture = "f/" + trimmedNumber(value.doubleValue)
        }

        if let program = exif?[kCGImagePropertyExifExposureProgram] as? NSNumber {
            switch program.intValue {
            case 1: info.exposureMode = "M"
            case 2: info.exposureMode = "P"
            case 3: info.exposureMode = "A"
            case 4: info.exposureMode = "S"
            default: break
            }
        }

        if let value = exif?[kCGImagePropertyExifExposureTime] as? NSNumber {
            info.shutter = shutterString(value.doubleValue)
        }

        if let ratings = exif?[kCGImagePropertyExifISOSpeedRatings] as? [Any],
           let first = ratings.first as? NSNumber {
            info.iso = first.intValue
        } else if let index = exif?[kCGImagePropertyExifRecommendedExposureIndex] as? NSNumber {
            info.iso = index.intValue
        }

        if let value = exif?[kCGImagePropertyExifFocalLength] as? NSNumber {
            info.focalLength = trimmedNumber(value.doubleValue) + " mm"
        }

        if let bias = exif?[kCGImagePropertyExifExposureBiasValue] as? NSNumber, bias.doubleValue != 0 {
            let sign = bias.doubleValue > 0 ? "+" : ""
            info.exposureBias = "\(sign)\(trimmedNumber(bias.doubleValue)) EV"
        }

        if let flashValue = exif?[kCGImagePropertyExifFlash] as? NSNumber {
            // EXIF Flash bit 0 indicates whether the flash fired. Omit the field
            // when it did not fire; this keeps the inspector focused on useful data.
            if flashValue.intValue & 0x1 != 0 {
                info.flash = flashString(flashValue.intValue)
            }
        }

        if let wb = exif?[kCGImagePropertyExifWhiteBalance] as? NSNumber {
            if wb.intValue == 1 {
                let temperature = findWhiteBalanceTemperature(in: properties)
                    ?? exif.flatMap(findWhiteBalanceTemperature(in:))
                info.whiteBalance = temperature.map { "\($0) K" } ?? "手动"
            } else {
                info.whiteBalance = "自动"
            }
        }
        if let light = exif?[kCGImagePropertyExifLightSource] as? NSNumber {
            info.lightSource = lightSourceString(light.intValue)
        }

        if let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
           let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
            info.pixelSize = "\(width.intValue) × \(height.intValue)"
            let megapixels = Double(width.intValue * height.intValue) / 1_000_000
            info.megapixels = String(format: "%.1f MP", megapixels)
        }
        if let depth = properties[kCGImagePropertyDepth] as? NSNumber {
            info.bitDepth = "\(depth.intValue) bit"
        }
        if let profile = properties["ProfileName" as CFString] as? String, !profile.isEmpty {
            info.colorSpace = profile.localizedCaseInsensitiveContains("srgb") ? "sRGB" : profile
        } else if let model = properties[kCGImagePropertyColorModel] as? String {
            info.colorSpace = model == "RGB" ? "RGB" : model
        }

        info.captureDate = captureDate(exif: exif, tiff: tiff)
        return info
    }

    private static func captureDate(exif: [CFString: Any]?, tiff: [CFString: Any]?) -> Date? {
        guard let raw = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String)
            ?? (tiff?[kCGImagePropertyTIFFDateTime] as? String) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        guard let date = formatter.date(from: raw) else { return nil }
        if let subsecond = exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String,
           let value = Double("0." + subsecond.filter(\.isNumber)) {
            return date.addingTimeInterval(value)
        }
        return date
    }

    private static func trimmedNumber(_ value: Double) -> String {
        if abs(value.rounded() - value) < 0.001 {
            return String(Int(value.rounded()))
        }
        return String(format: "%.1f", value)
    }

    private static func shutterString(_ seconds: Double) -> String {
        guard seconds > 0 else { return "—" }
        if seconds >= 0.5 {
            return trimmedNumber(seconds) + " s"
        }
        return "1/\(Int((1 / seconds).rounded())) s"
    }

    private static func flashString(_ value: Int) -> String {
        switch (value >> 3) & 0x3 {
        case 1: return "闪光（强制）"
        case 2: return "闪光（防红眼）"
        case 3: return "闪光（自动）"
        default: return "闪光"
        }
    }

    private static func lightSourceString(_ value: Int) -> String? {
        switch value {
        case 1: return "日光"
        case 2: return "荧光灯"
        case 3: return "白炽灯"
        case 4: return "闪光灯"
        case 10: return "阴天"
        case 11: return "阴影"
        default: return nil
        }
    }

    /// MakerNote 中的色温字段由相机厂商定义。只读取名称明确指向白平衡/色温的数值，
    /// 避免把传感器温度等其他温度字段误显示为白平衡色温。
    private static func findWhiteBalanceTemperature(in value: Any) -> Int? {
        if let dictionary = value as? [AnyHashable: Any] {
            for (rawKey, rawValue) in dictionary {
                let key = String(describing: rawKey)
                    .lowercased()
                    .filter { $0.isLetter || $0.isNumber }
                let isTemperatureKey = key.contains("colortemperature")
                    || key.contains("whitebalancetemperature")
                    || key.contains("wbtemperature")
                    || key.contains("kelvin")
                    || key == "wbk"
                if isTemperatureKey, let temperature = kelvinValue(rawValue) {
                    return temperature
                }
            }
            for nestedValue in dictionary.values {
                if let temperature = findWhiteBalanceTemperature(in: nestedValue) {
                    return temperature
                }
            }
        } else if let array = value as? [Any] {
            for nestedValue in array {
                if let temperature = findWhiteBalanceTemperature(in: nestedValue) {
                    return temperature
                }
            }
        }
        return nil
    }

    private static func kelvinValue(_ value: Any) -> Int? {
        let number: Double?
        if let value = value as? NSNumber {
            number = value.doubleValue
        } else if let value = value as? String {
            let digits = value.filter { $0.isNumber || $0 == "." }
            number = Double(digits)
        } else {
            number = nil
        }
        guard let number, (1_000...50_000).contains(number) else { return nil }
        return Int(number.rounded())
    }

    private static func cameraModelName(model: String?, make: String?) -> String? {
        let source = [model, make].compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard var name = source?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }

        // Camera make is already recorded separately in EXIF; keep the compact body/model name.
        let prefixes = [
            "Nikon Corporation", "Nikon", "Canon Inc.", "Canon", "FUJIFILM Corporation", "Fujifilm",
            "Fuji Photo Film Co., Ltd.", "Fuji Photo Film", "Sony Corporation", "Sony", "OLYMPUS IMAGING CORP.",
            "Olympus", "OM Digital Solutions", "Panasonic Corporation", "Panasonic", "LEICA CAMERA AG", "Leica",
            "RICOH IMAGING COMPANY, LTD.", "Pentax", "Ricoh", "Hasselblad", "SIGMA Corporation", "Sigma"
        ]
        var didStrip = true
        while didStrip {
            didStrip = false
            for prefix in prefixes where name.range(of: prefix, options: [.caseInsensitive, .anchored]) != nil {
                guard let range = name.range(of: prefix, options: [.caseInsensitive, .anchored]) else { continue }
                name = name[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " \t-_:"))
                didStrip = true
                break
            }
        }
        return name.isEmpty ? nil : name
    }

    private static func fileSizeString(_ url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let size = values.fileSize else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(size))
    }
}

/// 读取用户自己的设备名单。名单只保存在本机配置目录，不是公开仓库的一部分。
/// JSON 结构：{ "Nikon Z7_2": "姓名", "Canon EOS 6D Mark II": "姓名" }。
final class PhotographerDirectory {
    static let shared = PhotographerDirectory()

    private let queue = DispatchQueue(label: "picpicker.photographerdirectory", qos: .utility)
    private var cache: [String: String]?

    private init() {}

    func photographer(forCamera camera: String?) -> String? {
        guard let camera else { return nil }
        return queue.sync {
            if cache == nil {
                let url = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support/PicPicker/device-roster.json")
                cache = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))) ?? [:]
            }
            let key = Self.normalize(camera)
            if let exact = cache?[key] { return exact }
            let values = cache ?? [:]
            // 允许配置文件多写一个品牌或空格；长度相同才算精确型号匹配。
            return values.first { Self.normalize($0.key) == key }?.value
        }
    }

    private static func normalize(_ value: String) -> String {
        var result = value.uppercased()
        let prefixes = ["NIKON CORPORATION", "NIKON", "CANON INC.", "CANON", "SONY", "FUJIFILM"]
        var stripped = true
        while stripped {
            stripped = false
            for prefix in prefixes where result.hasPrefix(prefix) {
                result = String(result.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                stripped = true
                break
            }
        }
        return result
            .replacingOccurrences(of: "MARK", with: "")
            .replacingOccurrences(of: "EOS", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .filter { $0.isLetter || $0.isNumber }
    }
}
