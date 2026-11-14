import AVFoundation
import XCTest

@testable import PicPicker

final class VideoAnalysisTests: XCTestCase {
    /// 30 fps、6 秒：0–1.5 s 有细节，1.5–3 s 是类录屏的浅色界面，3–4.5 s 接近全黑，其余恢复。
    private func makeClip(at url: URL, seconds: Int = 6) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let width = 320
        let height = 240
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height
            ]
        )
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        writer.add(input)
        XCTAssertTrue(writer.startWriting(), "\(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)

        for index in 0..<(seconds * 30) {
            let buffer = try XCTUnwrap(pixelBuffer(width: width, height: height, index: index))
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.002)
            }
            XCTAssertTrue(
                adaptor.append(
                    buffer,
                    withPresentationTime: CMTime(value: Int64(index), timescale: 30)
                )
            )
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
    }

    private func pixelBuffer(width: Int, height: Int, index: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(
            kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer
        ) == kCVReturnSuccess, let pixelBuffer = buffer else { return nil }
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer),
              let context = CGContext(
                data: base,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
              ) else {
            return nil
        }

        let second = Double(index) / 30
        if second < 1.5 || second >= 4.5 {
            context.setFillColor(CGColor(red: 0.25, green: 0.4, blue: 0.55, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            for blob in 0..<60 {
                let x = Double((blob * 37 + index) % width)
                let y = Double((blob * 23) % height)
                context.setFillColor(CGColor(gray: Double(blob % 4) / 5 + 0.2, alpha: 1))
                context.fill(CGRect(x: x, y: y, width: 12, height: 10))
            }
        } else if second < 3 {
            context.setFillColor(CGColor(red: 0.93, green: 0.94, blue: 0.97, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
            context.fill(CGRect(x: 20, y: 190, width: 200, height: 20))
        } else {
            context.setFillColor(CGColor(red: 0.03, green: 0.03, blue: 0.04, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixelBuffer
    }

    func testVideoReportsFramesScoreAndFrameRate() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("clip-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeClip(at: url)

        let report = await VideoAnalyzer.analyze(url: url, cadence: nil)
        XCTAssertNil(report.failure)
        XCTAssertEqual(report.duration, 6, accuracy: 0.2)
        XCTAssertEqual(report.frames, 12, "默认每 2 秒一帧")
        XCTAssertEqual(report.framesPerSecond ?? 0, 30, accuracy: 1)

        let cover = try XCTUnwrap(report.coverFrame)
        let isDarkOrUtility = (1.5..<4.5).contains(cover.seconds)
        XCTAssertFalse(isDarkOrUtility, "封面帧不该落在全黑/录屏段，实际 \(cover.seconds)s")
    }

    func testSparseCadenceSkipsFrameRateMeasurement() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("clip-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try makeClip(at: url, seconds: 3)

        let report = await VideoAnalyzer.analyze(url: url, cadence: 4)
        XCTAssertNil(report.failure)
        XCTAssertEqual(report.frames, 12, "3 秒 × 4 fps")
        XCTAssertNil(report.framesPerSecond)
        XCTAssertTrue(report.notes.contains { $0.contains("抽样") })
    }

    func testMissingAndUnsupportedFilesGetSpecificMessages() async {
        let missing = await VideoAnalyzer.analyze(
            url: URL(fileURLWithPath: "/tmp/picpicker-does-not-exist.mov"),
            cadence: nil
        )
        XCTAssertEqual(missing.failure, "找不到视频文件：/tmp/picpicker-does-not-exist.mov")

        let unsupported = await VideoAnalyzer.analyze(
            url: URL(fileURLWithPath: "/tmp/picpicker-does-not-exist.avi"),
            cadence: nil
        )
        XCTAssertEqual(unsupported.failure, "不支持的视频格式 .avi（支持 mov / mp4 / m4v）")

        let directory = await VideoAnalyzer.analyze(
            url: FileManager.default.temporaryDirectory,
            cadence: nil
        )
        XCTAssertEqual(
            directory.failure,
            "这是一个文件夹，不是视频：\(FileManager.default.temporaryDirectory.path)"
        )
    }
}
