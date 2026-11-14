import CoreVideo
import Foundation
import Vision

/// 人像分组（“选片里出现了几类主体、每张照片主要拍的是谁”）。
///
/// 这里**不依赖** macOS 27 的 `MediaIntelligence`：那个库在同进程里第二次
/// 开库就会报 `MIManagedFace` 实体冲突、没脸的目录也答不出“没脸”，缓存和结果都不可信。
/// 改用两个稳定的 Vision 能力：
/// - `DetectFaceRectanglesRequest`：每个脸框（含角度）；
/// - `GeneratePersonInstanceMaskRequest`：整幅画面的人像分割，用来剔除误检的“假脸”
///   （窗口、花纹、海报上的脸）—— 真实照片上假脸框内的人像占比通常是 0。
///
/// 然后按脸框大小和角度做轻量聚类。不做“跨照片认人”，只回答
/// “这张照片的主体像哪一类”。所有耗时都在人脸/人像检测上，所以只对
/// 参与选片的照片做，并把检测结果缓存起来，照片没变就完全跳过。
final class PeopleGrouper {
    struct Outcome {
        /// 每张照片的主组编号；没有人脸的记录不出现。
        var peopleByRecord: [ObjectIdentifier: Int] = [:]
        var faceCountByRecord: [ObjectIdentifier: Int] = [:]
        var people = 0
        /// 被判定为误检、不计入人物的脸框数量。
        var rejectedFaces = 0
    }

    /// 人脸框的轻量描述，缓存 JSON 也用这个结构。
    struct FaceBox: Codable, Equatable, Sendable {
        /// 归一化坐标，Vision 约定原点在左下角。
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        /// 滚转角（度），竖直人脸接近 0。
        var roll: Double
        /// 脸框内“属于人像”的像素比例；低于阈值视为误检。
        var personRatio: Double

        var area: Double { width * height }
        var centerY: Double { y + height / 2 }
    }

    /// 缓存里的一张照片：人脸列表 + 文件签名。
    struct Entry: Codable {
        var signature: String
        var faces: [FaceBox]
    }

    private struct Cache: Codable {
        var version = 1
        var entries: [String: Entry] = [:]
    }

    enum Availability {
        case ready
        case unsupported(String)
    }

    /// 低于这个比例的脸框视为误检（窗口、海报、花纹）。
    static let minimumPersonRatio = 0.25
    /// 太小的脸（小于画面高度的 4%）不参与，通常只是远处路人。
    static let minimumFaceHeight = 0.04
    /// 聚类阈值：脸在画面里的大小和角度，比“具体是谁”更稳定。
    static let clusterSizeTolerance = 0.35
    static let clusterAngleTolerance = 20.0

    static var availability: Availability {
        if #available(macOS 15.0, *) { return .ready }
        return .unsupported("人像分组需要 macOS 15 或更新版本（图片照样选片）")
    }

    private let home: URL

    init(home: URL) {
        self.home = home
    }

    // MARK: - 入口

    func analyze(
        _ records: [ImageRecord],
        onProgress: (@Sendable (_ completed: Int, _ total: Int) -> Void)? = nil
    ) async -> (outcome: Outcome, note: String?) {
        #if canImport(Vision)
        if #available(macOS 15.0, *) {
            return await analyzeModern(records, onProgress: onProgress)
        }
        #endif
        return (Outcome(), "人像分组不可用")
    }

    @available(macOS 15.0, *)
    private func analyzeModern(
        _ records: [ImageRecord],
        onProgress: (@Sendable (_ completed: Int, _ total: Int) -> Void)?
    ) async -> (outcome: Outcome, note: String?) {
        var cache = loadCache()
        var changed: [ImageRecord] = []
        for record in records {
            let signature = Self.signature(of: record)
            if cache.entries[record.url.path]?.signature != signature {
                changed.append(record)
            }
        }

        // 只对新增/改动过的照片跑检测；其余直接读缓存。
        if !changed.isEmpty {
            let total = changed.count
            let batchSize = 4
            for start in stride(from: 0, to: total, by: batchSize) {
                let batch = Array(changed[start..<min(start + batchSize, total)])
                let results = await withTaskGroup(of: (String, Entry?).self) { group in
                    for record in batch {
                        let url = record.url
                        let signature = Self.signature(of: record)
                        let minRatio = Self.minimumPersonRatio
                        let minHeight = Self.minimumFaceHeight
                        group.addTask {
                            let faces = await Self.detectFaces(
                                in: url,
                                minimumPersonRatio: minRatio,
                                minimumFaceHeight: minHeight
                            )
                            guard let faces else { return (url.path, nil) }
                            return (url.path, Entry(signature: signature, faces: faces))
                        }
                    }
                    var output: [(String, Entry?)] = []
                    for await result in group { output.append(result) }
                    return output
                }
                for (path, entry) in results where entry != nil {
                    cache.entries[path] = entry
                }
                onProgress?(min(start + batchSize, total), total)
            }
            saveCache(cache)
        }

        // 编号按“照片数从多到少”排：最常出现的那一组永远是 #1。
        let groups = PersonGrouping.groups(
            for: records.map { record in
                let faces = cache.entries[record.url.path]?.faces ?? []
                return (ObjectIdentifier(record), faces)
            }
        )
        let ranked = PersonGrouping.ranked(groups.person)

        // 只保留本次范围内的条目，避免缓存无限增长。
        let inScope = Dictionary(uniqueKeysWithValues: records.map { ($0.url.path, $0) })
        let stale = cache.entries.keys.filter { inScope[$0] == nil }
        if !stale.isEmpty {
            for path in stale { cache.entries[path] = nil }
            saveCache(cache)
        }

        var outcome = Outcome()
        for record in records {
            let key = ObjectIdentifier(record)
            guard let faces = groups.faces[key], !faces.isEmpty else { continue }
            outcome.faceCountByRecord[key] = faces.count
            if let person = groups.person[key] {
                outcome.peopleByRecord[key] = ranked[person]
            }
        }
        outcome.people = ranked.values.max() ?? 0
        outcome.rejectedFaces = groups.rejected
        for record in records {
            let key = ObjectIdentifier(record)
            record.personID = outcome.peopleByRecord[key]
            record.personFaceCount = outcome.faceCountByRecord[key]
        }
        return (outcome, nil)
    }

    // MARK: - 检测

    /// 返回 nil 表示这张图读不出来（缓存里不写，下次再试）。
    static func detectFaces(
        in url: URL,
        minimumPersonRatio: Double,
        minimumFaceHeight: Double
    ) async -> [FaceBox]? {
        guard let handler = makeHandler(url) else { return nil }
        guard let faces = await detectFaceBoxes(handler) else {
            return nil
        }
        guard !faces.isEmpty else { return [] }

        let mask: InstanceMaskObservation?
        if #available(macOS 15.0, *) {
            mask = await performPersonMask(handler)
        } else {
            mask = nil
        }
        let coverage = mask.flatMap { Coverages(observation: $0, handler: handler) }

        var result: [FaceBox] = []
        for face in faces {
            let box = face.boundingBox.cgRect
            guard Double(box.height) >= minimumFaceHeight else { continue }
            let ratio = coverage?.ratio(in: box) ?? 1
            guard ratio >= minimumPersonRatio else { continue }
            result.append(
                FaceBox(
                    x: Double(box.minX),
                    y: Double(box.minY),
                    width: Double(box.width),
                    height: Double(box.height),
                    roll: face.roll.converted(to: .degrees).value,
                    personRatio: ratio
                )
            )
        }
        return result
    }

    @available(macOS 15.0, *)
    private static func performPersonMask(_ handler: ImageRequestHandler) async -> InstanceMaskObservation? {
        try? await handler.perform(GeneratePersonInstanceMaskRequest())
    }

    /// `ImageRequestHandler(url)` 在新 SDK 里不再抛错；读不出图时请求会失败，这里统一兜住。
    private static func makeHandler(_ url: URL) -> ImageRequestHandler? {
        ImageRequestHandler(url)
    }

    private static func detectFaceBoxes(_ handler: ImageRequestHandler) async -> [FaceObservation]? {
        try? await handler.perform(DetectFaceRectanglesRequest())
    }

    // MARK: - 缓存

    static func signature(of record: ImageRecord) -> String {
        var parts = [record.url.path, record.originalName]
        if let attributes = try? FileManager.default.attributesOfItem(atPath: record.url.path) {
            parts.append("\(attributes[.size] ?? 0)")
            parts.append("\(attributes[.modificationDate] as? Date ?? .distantPast)")
        } else {
            parts.append("-")
            parts.append("-")
        }
        return parts.joined(separator: "|")
    }

    private var cacheURL: URL {
        home.appendingPathComponent("people.json")
    }

    private func loadCache() -> Cache {
        guard let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(Cache.self, from: data) else {
            return Cache()
        }
        return cache
    }

    private func saveCache(_ cache: Cache) {
        guard let data = try? JSONEncoder().encode(cache) else { return }
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
    }
}

/// 人像分割掩码的按脸框覆盖率查询。
@available(macOS 15.0, *)
final class Coverages {
    private let pixels: [UInt8]
    private let width: Int
    private let height: Int

    init?(observation: InstanceMaskObservation, handler: ImageRequestHandler) {
        guard let buffer = try? observation.generateScaledMask(
            for: observation.allInstances,
            scaledToImageFrom: handler
        ) else {
            return nil
        }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let w = CVPixelBufferGetWidth(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), w > 0, h > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in 0..<w {
                pixels[y * w + x] = row[x] > 0 ? 1 : 0
            }
        }
        self.pixels = pixels
        self.width = w
        self.height = h
    }

    func ratio(in rect: CGRect) -> Double {
        let x0 = max(0, Int(Double(rect.minX) * Double(width)))
        let x1 = min(width, Int(Double(rect.maxX) * Double(width)))
        let y0 = max(0, Int(Double(rect.minY) * Double(height)))
        let y1 = min(height, Int(Double(rect.maxY) * Double(height)))
        guard x1 > x0, y1 > y0 else { return 0 }
        var hit = 0
        for y in y0..<y1 {
            let row = y * width
            for x in x0..<x1 where pixels[row + x] == 1 {
                hit += 1
            }
        }
        return Double(hit) / Double((x1 - x0) * (y1 - y0))
    }
}

/// 把每张照片的人脸列表聚成“人物”。
enum PersonGrouping {
    struct Result {
        var faces: [ObjectIdentifier: [PeopleGrouper.FaceBox]]
        var person: [ObjectIdentifier: Int]
        /// 照片里出现过的不同“人物”数量。
        var count: Int
        /// 因为脸框太偏 / 角度太怪被排除的脸。
        var rejected: Int
    }

    private struct Cluster {
        var size: Double
        var centerY: Double
        var roll: Double
        var samples: Int
    }

    static func groups(
        for input: [(ObjectIdentifier, [PeopleGrouper.FaceBox])]
    ) -> Result {
        var faces: [ObjectIdentifier: [PeopleGrouper.FaceBox]] = [:]
        for (key, boxes) in input {
            faces[key] = boxes
        }

        var clusters: [Cluster] = []
        var rejected = 0
        // 大脸优先入组：主体人物先占住簇，远处的路人再往上靠。
        let ordered = input
            .flatMap { key, boxes in boxes.map { (key, $0) } }
            .sorted { $0.1.area > $1.1.area }
        for (_, box) in ordered {
            guard abs(box.roll) <= 45, box.width <= 0.9 else {
                rejected += 1
                continue
            }
            let size = box.area.squareRoot()
            if let index = clusters.firstIndex(where: { cluster in
                sizeNear(size, cluster.size) && rollNear(box.roll, cluster.roll)
            }) {
                let cluster = clusters[index]
                let weight = Double(cluster.samples)
                clusters[index] = Cluster(
                    size: (cluster.size * weight + size) / (weight + 1),
                    centerY: (cluster.centerY * weight + box.centerY) / (weight + 1),
                    roll: (cluster.roll * weight + box.roll) / (weight + 1),
                    samples: cluster.samples + 1
                )
            } else {
                clusters.append(
                    Cluster(size: size, centerY: box.centerY, roll: box.roll, samples: 1)
                )
            }
        }

        // 保留所有簇：小脸簇往往就是另一个人的一组照片，不应合并进主体簇。
        let merged = clusters
        var person: [ObjectIdentifier: Int] = [:]
        for (key, boxes) in faces {
            // 取面积最大的脸作为主标签；脸框大小要能被某个簇接受才算“人像”。
            let valid = boxes
                .filter { abs($0.roll) <= 45 && $0.width <= 0.9 }
                .max { $0.area < $1.area }
            guard let valid,
                  let index = merged.firstIndex(where: {
                      sizeNear(valid.area.squareRoot(), $0.size) && rollNear(valid.roll, $0.roll)
                  }) else {
                continue
            }
            person[key] = index + 1
        }
        let used = Set(person.values)
        return Result(faces: faces, person: person, count: used.count, rejected: rejected)
    }

    /// 按“拥有照片数”给簇重新编号：人数最多的那类排第一。
    static func ranked(_ person: [ObjectIdentifier: Int]) -> [Int: Int] {
        var counts: [Int: Int] = [:]
        for value in person.values {
            counts[value, default: 0] += 1
        }
        let order = counts
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map(\.key)
        var result: [Int: Int] = [:]
        for (index, cluster) in order.enumerated() {
            result[cluster] = index + 1
        }
        return result
    }

    private static func sizeNear(_ lhs: Double, _ rhs: Double) -> Bool {
        rhs > 0 && abs(lhs - rhs) / rhs <= PeopleGrouper.clusterSizeTolerance
    }

    private static func rollNear(_ lhs: Double, _ rhs: Double) -> Bool {
        abs(lhs - rhs) <= PeopleGrouper.clusterAngleTolerance
    }

}
