import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import PicPicker

/// 像素级热路径的耗时基线。改 `GrayImage` / `SimilarityIndex` 里的实现时，
/// 用 `swift test -c release --filter PixelPerformanceTests` 对比前后数字。
final class PixelPerformanceTests: XCTestCase {
    override func setUpWithError() throws {
        // 这些用例只为看数字，而且必须在 release 下才有意义，默认跳过。
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["PICPICKER_PERF"] == "1",
            "设置 PICPICKER_PERF=1 并用 -c release 运行才会执行耗时用例"
        )
    }

    private static let photoWidth = 2048
    private static let photoHeight = 1365

    private static func photoImage() -> CGImage {
        makeGrayImage(width: photoWidth, height: photoHeight) { x, y in
            let coarse = sin(Double(x) / 37.0) * cos(Double(y) / 29.0) * 45
            let texture = sin(Double(x + y) / 3.3) * cos(Double(x - y) / 4.1) * 18
            let blob = exp(
                -(pow(Double(x) - 900, 2) + pow(Double(y) - 700, 2)) / 220_000
            ) * 70
            return 120 + coarse + texture + blob
        }
    }

    private static func signatureImage(offset: Double) -> ThumbnailSignature {
        let image = makeGrayImage(width: 512, height: 512) { x, y in
            let base = sin(Double(x) / 9.0) * cos(Double(y) / 11.0)
            let detail = sin(Double(x + y) / 3.5) * cos(Double(x - y) / 4.5)
            let blob = exp(-(pow(Double(x) - 180, 2) + pow(Double(y) - 320, 2)) / 8000)
            return 128 + base * 55 + detail * 25 + blob * 90 + offset
        }
        return GrayImage(cgImage: image)!.thumbnailSignature()
    }

    private static func makeGrayImage(
        width: Int,
        height: Int,
        _ value: (Int, Int) -> Double
    ) -> CGImage {
        var buffer = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                buffer[y * width + x] = UInt8(min(255, max(0, value(x, y).rounded())))
            }
        }
        return buffer.withUnsafeMutableBytes { raw -> CGImage in
            let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )!
            return context.makeImage()!
        }
    }

    func testPerfGrayImageDecode() {
        let image = Self.photoImage()
        measure {
            _ = GrayImage(cgImage: image)
        }
    }

    func testPerfExposureMetrics() {
        let gray = GrayImage(cgImage: Self.photoImage())!
        measure {
            _ = gray.exposureMetrics()
        }
    }

    func testPerfSharpness() {
        let gray = GrayImage(cgImage: Self.photoImage())!
        let rect = CGRect(
            x: Double(gray.width) * 0.2,
            y: Double(gray.height) * 0.2,
            width: Double(gray.width) * 0.6,
            height: Double(gray.height) * 0.6
        )
        measure {
            _ = gray.sharpness(in: rect)
        }
    }

    func testPerfDHash() {
        let gray = GrayImage(cgImage: Self.photoImage())!
        measure {
            _ = gray.dHash()
        }
    }

    func testPerfThumbnailSignature() {
        let gray = GrayImage(cgImage: Self.photoImage())!
        measure {
            _ = gray.thumbnailSignature()
        }
    }

    func testPerfStructuralCompare() {
        let base = Self.signatureImage(offset: 0)
        let variant = Self.signatureImage(offset: 14)
        measure {
            _ = SimilarityIndex.compare(base, variant)
        }
    }

    /// 整张照片（解码 + Vision + 像素分析）的端到端耗时，用来看像素部分占多大比例。
    func testAnalyzeRealSizeJPEG() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("perf-\(UUID().uuidString).jpg")
        let image = Self.makeJPEGSource(width: 4032, height: 3024)
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        )
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        defer { try? FileManager.default.removeItem(at: url) }

        // 先把库和分析路径热起来，measure 里只算稳态。
        _ = Self.analyze(url)

        // 单次 analyze 要几十毫秒，少跑几轮，别拖慢整套单测。
        let options = XCTMeasureOptions()
        options.iterationCount = 3
        measure(metrics: [XCTClockMetric()], options: options) {
            _ = Self.analyze(url)
        }
    }

    private static func analyze(_ url: URL) -> ImageRecord {
        let semaphore = DispatchSemaphore(value: 0)
        var record: ImageRecord?
        Task {
            record = await ImageAnalyzer.analyze(url: url)
            semaphore.signal()
        }
        semaphore.wait()
        return record ?? ImageRecord(url: url)
    }

    private static func makeJPEGSource(width: Int, height: Int) -> CGImage {
        makeGrayImage(width: width, height: height) { x, y in
            let coarse = sin(Double(x) / 61.0) * cos(Double(y) / 47.0) * 40
            let texture = sin(Double(x + y) / 4.7) * cos(Double(x - y) / 5.3) * 22
            let blob = exp(
                -(pow(Double(x) - Double(width) * 0.4, 2)
                    + pow(Double(y) - Double(height) * 0.5, 2)) / 400_000
            ) * 80
            return 118 + coarse + texture + blob
        }
    }
}
