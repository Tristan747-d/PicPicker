import CoreGraphics
import Vision
import XCTest

@testable import PicPicker

final class IntelligenceTests: XCTestCase {
    /// 生成一张小图并跑真实的 Vision 特征指纹，让缓存/XMP 走与实际分析相同的路径。
    private func makeFeaturePrint() async throws -> FeaturePrintObservation {
        let width = 96
        let height = 96
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 4
                pixels[index] = UInt8((x * 3) % 255)
                pixels[index + 1] = UInt8((y * 5) % 255)
                pixels[index + 2] = UInt8(((x + y) * 2) % 255)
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
        let request = GenerateImageFeaturePrintRequest()
        return try await ImageRequestHandler(image).perform(request)
    }

    private func record(
        sharpness: Double = 0.6,
        exposure: Double = 0.7,
        faceQuality: Double? = nil,
        faceCount: Int = 0,
        moment: Double? = nil,
        action: Double = 0.5
    ) -> ImageRecord {
        let record = ImageRecord(url: URL(fileURLWithPath: "/tmp/test-\(UUID().uuidString).jpg"))
        record.aesthetics = 0.6
        record.sharpness = sharpness
        record.sharpnessRaw = sharpness * 1000
        record.exposure = exposure
        record.faceQuality = faceQuality
        record.faceCount = faceCount
        record.momentScore = moment
        record.actionScore = action
        return record
    }

    func testWeightsAreNormalizedAndDoNotExceedOne() {
        for scene in SceneKind.allCases {
            let weights = Scoring.weights(for: scene)
            XCTAssertEqual(weights.sum, 1.0, accuracy: 1e-9, "\(scene)")
        }
    }

    func testSportsSceneFavorsMomentOverStaticSharpness() {
        let sharpStatic = record(sharpness: 0.95, moment: 20, action: 0.2)
        let decisive = record(sharpness: 0.55, moment: 92, action: 0.9)
        let staticScore = Scoring.evaluate(sharpStatic, scene: .sports)
        let decisiveScore = Scoring.evaluate(decisive, scene: .sports)
        XCTAssertGreaterThan(decisiveScore.final, staticScore.final)
    }

    func testPersonalScoreIsSeparateFromObjectiveScore() {
        let item = record(sharpness: 0.7, exposure: 0.8)
        let neutral = Scoring.evaluate(item, scene: .unknown)
        let preferred = Scoring.evaluate(item, scene: .unknown, personal: 100)
        XCTAssertEqual(neutral.objective, preferred.objective, accuracy: 1e-9)
        XCTAssertEqual(neutral.sceneFit, preferred.sceneFit, accuracy: 1e-9)
        XCTAssertGreaterThan(preferred.final, neutral.final)
    }

    func testCompositionDetectsTiltAndEdgeSubject() {
        let item = record()
        item.horizonAngle = 12
        item.primaryFaceRect = NormalizedRect(x: 0.01, y: 0.4, width: 0.3, height: 0.3)
        let advice = CompositionAnalyzer.advice(for: item)
        XCTAssertTrue(advice.horizonTilted)
        XCTAssertLessThan(advice.edgeMargin, 0.02)
        XCTAssertFalse(advice.notes.isEmpty)
    }

    func testBurstAnalyzerFindsPeakAndAssignsPhases() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        var records: [ImageRecord] = []
        for index in 0..<5 {
            let item = record(sharpness: index == 2 ? 0.85 : 0.45, exposure: 0.7)
            item.captureDate = base.addingTimeInterval(Double(index) * 0.2)
            item.signature = ThumbnailSignature(
                luma: [UInt8](repeating: UInt8(index * 20), count: 96 * 96),
                edge: [UInt8](repeating: 0, count: 96 * 96),
                coarse: [UInt8](repeating: 0, count: 24 * 24)
            )
            records.append(item)
        }
        let analysis = BurstAnalyzer.analyze(records: records) { _, _ in nil }
        XCTAssertNotNil(analysis)
        XCTAssertEqual(analysis?.frames.count, 5)
        XCTAssertNotNil(analysis?.peak)
        XCTAssertFalse(analysis?.recommended.isEmpty ?? true)
        XCTAssertTrue(records.allSatisfy { $0.momentScore != nil })
    }

    func testPreferenceModelTrainsOnSyntheticComparisons() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("picpicker-preferences-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let model = PreferenceModel(storageURL: url)

        let sharp = record(sharpness: 0.9, exposure: 0.8)
        let soft = record(sharpness: 0.2, exposure: 0.4)
        for _ in 0..<8 {
            model.record(winner: sharp, loser: soft)
        }
        XCTAssertTrue(model.isTrained)
        XCTAssertEqual(model.comparisonCount, 8)
        XCTAssertGreaterThan(model.score(for: sharp) ?? 0, model.score(for: soft) ?? 0)

        // 重新打开同一份文件，权重应当可恢复。
        let reloaded = PreferenceModel(storageURL: url)
        XCTAssertTrue(reloaded.isTrained)
        XCTAssertEqual(reloaded.comparisonCount, 8)
    }

    func testCropSuggestionsKeepSubjectInsideFrame() {
        let item = record()
        item.primaryFaceRect = NormalizedRect(x: 0.42, y: 0.45, width: 0.18, height: 0.22)
        let advice = CompositionAnalyzer.advice(for: item)
        XCTAssertFalse(advice.crops.isEmpty)
        for crop in advice.crops {
            XCTAssertGreaterThanOrEqual(crop.rect.x, 0)
            XCTAssertGreaterThanOrEqual(crop.rect.y, 0)
            XCTAssertLessThanOrEqual(crop.rect.x + crop.rect.width, 1.0001)
            XCTAssertLessThanOrEqual(crop.rect.y + crop.rect.height, 1.0001)
        }
    }

    func testXMPExportIsWellFormedAndDoesNotTouchOriginal() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("picpicker-xmp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let photo = folder.appendingPathComponent("DSC3345.jpg")
        FileManager.default.createFile(atPath: photo.path, contents: Data([0xFF, 0xD8, 0xFF, 0xD9]))
        let before = try Data(contentsOf: photo)
        let record = ImageRecord(url: photo)
        record.featurePrint = try await makeFeaturePrint()
        record.aesthetics = 0.6
        record.sharpness = 0.7
        record.exposure = 0.8
        record.score = 0.77
        let group = PhotoGroup(id: 1, records: [record], winner: record)

        let report = try XMPExporter.export(folder: folder, groups: [group], records: [record])
        XCTAssertEqual(report.written, 1)
        XCTAssertEqual(try Data(contentsOf: photo), before)

        let xmp = folder.appendingPathComponent("DSC3345.xmp")
        let data = try Data(contentsOf: xmp)
        let parser = XMLParser(data: data)
        XCTAssertTrue(parser.parse())
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("<xmp:Rating>5</xmp:Rating>"))
        XCTAssertTrue(text.contains("<xmp:Label>Green</xmp:Label>"))
        XCTAssertTrue(text.contains("<picpicker:Score>0.770</picpicker:Score>"))
    }

    func testAnalysisCacheRoundTripPreservesFeaturePrint() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("picpicker-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let photo = folder.appendingPathComponent("DSC3345.jpg")
        FileManager.default.createFile(atPath: photo.path, contents: Data(repeating: 1, count: 128))
        let record = ImageRecord(url: photo)
        record.featurePrint = try await makeFeaturePrint()
        record.signature = ThumbnailSignature(
            luma: [UInt8](repeating: 100, count: 96 * 96),
            edge: [UInt8](repeating: 20, count: 96 * 96),
            coarse: [UInt8](repeating: 5, count: 24 * 24)
        )
        record.scene = .sports
        record.objectiveScore = 71
        record.actionScore = 0.6
        XCTAssertNotNil(record.cacheSnapshot(relativeTo: folder))

        let store = AnalysisCacheStore()
        store.save(folder: folder, records: [record], force: true)
        let loaded = store.load(folder: folder)
        let entry = try XCTUnwrap(loaded["DSC3345.jpg"])
        XCTAssertEqual(entry.relativePath, "DSC3345.jpg")
        XCTAssertEqual(entry.scene, .sports)
        XCTAssertEqual(entry.objectiveScore, 71, accuracy: 1e-9)
        XCTAssertEqual(entry.signature?.luma.count, 96 * 96)
    }
}
