import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import Vision
import XCTest

@testable import PicPicker

/// macOS 26 新增的 `DetectLensSmudgeRequest` / `RecognizeDocumentsRequest` 的接入判定。
final class VisionExtrasTests: XCTestCase {
    private func image(width: Int, height: Int, draw: (CGContext) -> Void) -> CGImage {
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        return buffer.withUnsafeMutableBytes { raw -> CGImage in
            let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            draw(context)
            return context.makeImage()!
        }
    }

    /// 一整页文字反白（PDF 导出图 / 截图常见形态）。
    private func textPage() -> CGImage {
        image(width: 1000, height: 1400) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 1000, height: 1400))
            let body = String(
                repeating: "The quick brown fox jumps over the lazy dog. 文档识别测试。",
                count: 40
            )
            let attributes: [NSAttributedString.Key: Any] = [
                .font: CTFontCreateWithName("Helvetica" as CFString, 18, nil),
                .foregroundColor: CGColor(gray: 0, alpha: 1)
            ]
            let attributed = NSAttributedString(string: body, attributes: attributes)
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            let path = CGPath(
                rect: CGRect(x: 60, y: 60, width: 880, height: 1280),
                transform: nil
            )
            let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, nil)
            CTFrameDraw(frame, context)
        }
    }

    /// 场景里只有一块招牌：有少量文字，但不是文档。
    private func signScene() -> CGImage {
        image(width: 1000, height: 700) { context in
            context.setFillColor(CGColor(red: 0.4, green: 0.45, blue: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 1000, height: 700))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 620, y: 520, width: 320, height: 90))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: CTFontCreateWithName("Helvetica-Bold" as CFString, 34, nil),
                .foregroundColor: CGColor(gray: 0, alpha: 1)
            ]
            let attributed = NSAttributedString(string: "EXIT 出口", attributes: attributes)
            let framesetter = CTFramesetterCreateWithAttributedString(attributed)
            let path = CGPath(rect: CGRect(x: 640, y: 540, width: 280, height: 60), transform: nil)
            let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, nil)
            CTFrameDraw(frame, context)
        }
    }

    func testDocumentTextAreaSeparatesPagesFromSigns() async throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip("RecognizeDocumentsRequest 需要 macOS 26")
        }
        let page = try await RecognizeDocumentsRequest().perform(on: textPage())
        let sign = try await RecognizeDocumentsRequest().perform(on: signScene())

        let pageArea = page.reduce(0) { total, observation in
            total + observation.document.text.lines.reduce(0.0) { sum, line in
                let box = line.boundingBox.cgRect
                return sum + Double(box.width * box.height)
            }
        }
        let signArea = sign.reduce(0) { total, observation in
            total + observation.document.text.lines.reduce(0.0) { sum, line in
                let box = line.boundingBox.cgRect
                return sum + Double(box.width * box.height)
            }
        }

        XCTAssertGreaterThanOrEqual(pageArea, Preprocess.documentTextArea, "整页文档应超过阈值")
        XCTAssertLessThan(signArea, Preprocess.documentTextArea, "招牌不该被当成文档")
        XCTAssertGreaterThan(pageArea, signArea * 4)
    }

    func testVerifyOnDiskClassifiesDocumentPage() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("verify-doc-\(UUID().uuidString).png")
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            )
        )
        CGImageDestinationAddImage(destination, textPage(), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        defer { try? FileManager.default.removeItem(at: url) }

        let record = await ImageAnalyzer.analyze(url: url)
        XCTAssertNil(record.error)
        XCTAssertTrue(
            record.redReasons.contains { $0.hasPrefix("文档/截图") },
            "整页文档应判红标，实际理由：\(record.redReasonText)"
        )
    }
}
