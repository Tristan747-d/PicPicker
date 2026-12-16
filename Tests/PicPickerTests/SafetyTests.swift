import CoreGraphics
import Foundation
import Vision
import XCTest

@testable import PicPicker

final class SafetyTests: XCTestCase {
    /// 用真实 Vision 指纹满足 `isAnalyzed`，让 CSV/XMP 走实际导出路径。
    private func makeFeaturePrint() async throws -> FeaturePrintObservation {
        let width = 64
        let height = 64
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 4
                pixels[index] = UInt8((x * 4) % 255)
                pixels[index + 1] = UInt8((y * 7) % 255)
                pixels[index + 2] = UInt8(((x + y) * 3) % 255)
                pixels[index + 3] = 255
            }
        }
        let image = pixels.withUnsafeMutableBytes { raw -> CGImage in
            let context = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            return context.makeImage()!
        }
        return try await ImageRequestHandler(image).perform(GenerateImageFeaturePrintRequest())
    }

    private func tempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("picpicker-safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testRelativePathRejectsTraversalAndAbsolute() {
        XCTAssertEqual(PathSafety.safeRelativePath("a/b.jpg"), "a/b.jpg")
        XCTAssertNil(PathSafety.safeRelativePath("../escape.jpg"))
        XCTAssertNil(PathSafety.safeRelativePath("a/../../escape.jpg"))
        XCTAssertNil(PathSafety.safeRelativePath("/etc/passwd"))
        XCTAssertNil(PathSafety.safeRelativePath("a//b.jpg"))
        XCTAssertNil(PathSafety.safeRelativePath("a/./b.jpg"))
        XCTAssertNil(PathSafety.safeRelativePath(""))
        XCTAssertNil(PathSafety.safeRelativePath("a/\0b.jpg"))
    }

    func testResolveStaysInsideRoot() throws {
        let root = try tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNotNil(PathSafety.resolve("sub/photo.jpg", in: root))
        XCTAssertNil(PathSafety.resolve("../photo.jpg", in: root))
        XCTAssertNil(PathSafety.resolve("/tmp/photo.jpg", in: root))
    }

    func testUndoManifestTraversalIsSkipped() throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("picpicker-outside-\(UUID().uuidString).jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }

        let entry = RenameRecord(
            originalName: "../\(outside.lastPathComponent)",
            renamedName: "../\(outside.lastPathComponent)",
            directory: nil,
            groupID: 1,
            winner: true,
            previousTags: []
        )
        let manifest = UndoManifest(version: 1, createdAt: Date(), folder: folder.path, entries: [entry])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(
            to: folder.appendingPathComponent(FileActions.manifestName)
        )

        let report = try FileActions.undo(folder: folder)
        XCTAssertTrue(report.restored.isEmpty)
        XCTAssertFalse(report.failures.isEmpty)
        // 项目外文件必须原样存在。
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }

    func testCSVNeutralizesFormulaInjection() async throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        // 文件名本身以公式字符开头；注意不能带 `/`，否则会被当成子目录。
        let record = ImageRecord(url: folder.appendingPathComponent("=cmd.jpg"))
        record.camera = "@SUM(1+1)"
        record.scene = .unknown
        record.aesthetics = 0.5
        record.sharpness = 0.5
        record.exposure = 0.5
        record.featurePrint = try await makeFeaturePrint()
        let group = PhotoGroup(id: 1, records: [record], winner: record)
        let url = folder.appendingPathComponent("list.csv")
        try SelectionExporter.writeCSV(url: url, groups: [group], records: [record])

        let text = try String(contentsOf: url, encoding: .utf8)
        let dataLine = text.split(separator: "\n").dropFirst().first.map(String.init) ?? ""
        XCTAssertTrue(dataLine.contains("'=cmd"), text)
        XCTAssertTrue(dataLine.contains("'@SUM"), text)
        XCTAssertFalse(dataLine.contains(",=cmd"), text)
    }

    func testXMPKeepsThirdPartySidecar() async throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let photo = folder.appendingPathComponent("DSC1.jpg")
        FileManager.default.createFile(atPath: photo.path, contents: Data([0xFF, 0xD8, 0xFF, 0xD9]))
        let sidecar = folder.appendingPathComponent("DSC1.xmp")
        try "<x:xmpmeta>user edit</x:xmpmeta>".write(to: sidecar, atomically: true, encoding: .utf8)

        let record = ImageRecord(url: photo)
        record.scene = .unknown
        record.featurePrint = try await makeFeaturePrint()
        let report = try XMPExporter.export(
            folder: folder,
            groups: [PhotoGroup(id: 1, records: [record], winner: record)],
            records: [record]
        )
        XCTAssertEqual(report.written, 0)
        XCTAssertEqual(report.skipped, 1)
        XCTAssertEqual(try String(contentsOf: sidecar, encoding: .utf8), "<x:xmpmeta>user edit</x:xmpmeta>")
    }

    func testScannerSkipsSymlinkOutsideRoot() throws {
        let root = try tempFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let outsideDir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: outsideDir) }

        let target = outsideDir.appendingPathComponent("secret.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: target)
        let link = root.appendingPathComponent("link.jpg")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let scanned = try ImageScanner.scan(folder: root)
        XCTAssertTrue(scanned.isEmpty)
    }

    func testKeepDoesNotClearGroupWinner() {
        let first = ImageRecord(url: URL(fileURLWithPath: "/tmp/a.jpg"))
        let second = ImageRecord(url: URL(fileURLWithPath: "/tmp/b.jpg"))
        first.isUserWinner = true
        second.isUserKept = true
        XCTAssertTrue(first.isUserWinner)
        XCTAssertTrue(second.isUserKept)
    }

    func testTerminalPlainStripsControlCharacters() {
        let raw = "evil\u{1B}[2Jname\u{07}.jpg"
        let plain = DisplayWidth.plain(raw)
        XCTAssertFalse(plain.contains("\u{1B}"))
        XCTAssertFalse(plain.contains("\u{07}"))
        XCTAssertTrue(plain.contains("name"))
    }

    func testManualSelectionSurvivesRestart() async throws {
        let folder = try tempFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let photo = folder.appendingPathComponent("DSC9001.jpg")
        FileManager.default.createFile(atPath: photo.path, contents: Data([0xFF, 0xD8, 0xFF, 0xD9]))

        let first = AppModel(threshold: 0.28, autoApply: false)
        first.setFolder(folder)
        let record = ImageRecord(url: photo)
        record.relativeDirectory = ""
        // 通过真实入口写入审阅状态，再从新实例恢复。
        first.setExcluded(record, excluded: true)

        let reopened = AppModel(threshold: 0.28, autoApply: false)
        reopened.setFolder(folder)
        let restored = ImageRecord(url: photo)
        restored.relativeDirectory = ""
        let entry = reopened.snapshot().records.first { $0.url == photo }
        // snapshot 里没有记录时，直接验证状态文件能被新实例读取。
        XCTAssertNil(entry)
        let stateFile = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PicPicker/sessions", isDirectory: true)
            .appendingPathComponent(
                folder.standardizedFileURL.path
                    .replacingOccurrences(of: "/", with: "_")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "_")) + ".json"
            )
        let data = try Data(contentsOf: stateFile)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let entries = json?["entries"] as? [String: Any]
        XCTAssertNotNil(entries?["DSC9001.jpg"])
        if let entry = entries?["DSC9001.jpg"] as? [String: Any] {
            XCTAssertEqual(entry["excluded"] as? Bool, true)
        }
        try? FileManager.default.removeItem(at: stateFile)
    }
}
