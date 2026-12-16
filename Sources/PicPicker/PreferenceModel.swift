import Foundation

/// 个人偏好特征。所有值归一化到 0…1，缺失项用中性值。
struct PreferenceFeatures: Codable, Sendable, Equatable {
    var aesthetics = 0.5
    var sharpness = 0.5
    var exposure = 0.5
    var face = 0.5
    var moment = 0.5
    var composition = 0.5
    var color = 0.5
    var noise = 0.5
    var contrast = 0.5
    var brightness = 0.5
    var subjectCenter = 0.5
    var headroom = 0.5
    var hasFace = 0.0
    var isRaw = 0.0
    var sceneSports = 0.0
    var scenePortrait = 0.0
    var sceneEvent = 0.0
    var sceneLandscape = 0.0

    init() {}

    init(record: ImageRecord) {
        aesthetics = record.aesthetics ?? 0.5
        sharpness = record.sharpness
        exposure = record.exposure
        face = record.faceQuality ?? 0.5
        moment = (record.momentScore ?? 50) / 100
        let breakdown = record.breakdown ?? Scoring.evaluate(record, scene: record.scene)
        composition = breakdown.composition / 100
        color = breakdown.color / 100
        noise = breakdown.noise / 100
        contrast = clamp(record.luminanceStd / 0.30)
        brightness = record.meanLuma
        if let subject = record.primaryFaceRect ?? record.salientRect {
            subjectCenter = clamp(1 - abs(subject.centerX - 0.5) * 2)
            headroom = clamp(subject.headroom / 0.35)
        }
        hasFace = record.faceCount > 0 ? 1 : 0
        isRaw = record.isRaw ? 1 : 0
        sceneSports = record.scene == .sports ? 1 : 0
        scenePortrait = record.scene == .portrait || record.scene == .groupPortrait ? 1 : 0
        sceneEvent = record.scene == .event ? 1 : 0
        sceneLandscape = record.scene == .landscape ? 1 : 0
    }

    var vector: [Double] {
        [aesthetics, sharpness, exposure, face, moment, composition, color, noise,
         contrast, brightness, subjectCenter, headroom, hasFace, isRaw,
         sceneSports, scenePortrait, sceneEvent, sceneLandscape]
    }
}

struct PreferenceComparison: Codable, Sendable {
    var winner: PreferenceFeatures
    var loser: PreferenceFeatures
    var winnerPath: String
    var loserPath: String
    var scene: SceneKind
    var createdAt: Date
}

/// 轻量成对排序模型：逻辑回归 + 少量 L2。
/// 不训练大网络，也不改客观分；只在有足够比较后给出独立的个人偏好分。
final class PreferenceModel {
    static let shared = PreferenceModel()

    private struct Payload: Codable {
        var version = 1
        var comparisons: [PreferenceComparison] = []
        var weights: [Double]?
        var bias = 0.0
        var updatedAt: Date?
    }

    private let lock = NSLock()
    private var payload = Payload()
    private var loaded = false

    /// 少于这个比较数时，个人分不参与排序，避免几张图就“学歪”。
    static let minimumComparisons = 6

    private let url: URL

    private init() {
        url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PicPicker/preferences.json")
    }

    /// 测试与离线实验用：把模型保存到指定文件，不碰真实偏好。
    init(storageURL: URL) {
        url = storageURL
    }

    var comparisonCount: Int {
        lock.lock()
        defer { lock.unlock() }
        loadIfNeeded()
        return payload.comparisons.count
    }

    var isTrained: Bool {
        lock.lock()
        defer { lock.unlock() }
        loadIfNeeded()
        return payload.weights != nil && payload.comparisons.count >= Self.minimumComparisons
    }

    func record(winner: ImageRecord, loser: ImageRecord) {
        let comparison = PreferenceComparison(
            winner: PreferenceFeatures(record: winner),
            loser: PreferenceFeatures(record: loser),
            winnerPath: winner.sortKey,
            loserPath: loser.sortKey,
            scene: winner.scene,
            createdAt: Date()
        )
        lock.lock()
        loadIfNeeded()
        payload.comparisons.append(comparison)
        if payload.comparisons.count > 2000 {
            payload.comparisons.removeFirst(payload.comparisons.count - 2000)
        }
        let comparisons = payload.comparisons
        lock.unlock()

        // 训练要跑几百轮梯度下降；放在锁外，避免打分线程被卡住。
        let trained = train(comparisons)

        lock.lock()
        // 训练期间可能有新的比较写入；只在样本数没变时采纳这次权重，
        // 否则保留下一次训练的更新结果。
        if payload.comparisons.count == comparisons.count, let trained {
            payload.weights = trained.weights
            payload.bias = trained.bias
        }
        payload.updatedAt = Date()
        persist()
        lock.unlock()
    }

    /// 返回 0…100 的个人偏好分；模型未训练时为 nil。
    func score(for record: ImageRecord) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        loadIfNeeded()
        guard let weights = payload.weights,
              payload.comparisons.count >= Self.minimumComparisons else { return nil }
        let features = PreferenceFeatures(record: record).vector
        var value = payload.bias
        for index in weights.indices where index < features.count {
            value += weights[index] * features[index]
        }
        return sigmoid(value) * 100
    }

    func reset() {
        lock.lock()
        payload = Payload()
        persist()
        lock.unlock()
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(Payload.self, from: data), decoded.version == 1 {
            payload = decoded
        }
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(payload).write(to: url, options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("偏好模型保存失败: \(error.localizedDescription)\n".utf8))
        }
    }

    /// 批量梯度下降；样本很少，训练时间可忽略。
    private func train(_ comparisons: [PreferenceComparison]) -> (weights: [Double], bias: Double)? {
        guard comparisons.count >= Self.minimumComparisons else { return nil }
        var weights = [Double](repeating: 0, count: 18)
        var bias = 0.0
        let learningRate = 0.08
        let regularization = 0.002
        for _ in 0..<320 {
            var gradient = [Double](repeating: 0, count: weights.count)
            var biasGradient = 0.0
            for comparison in comparisons {
                let winner = comparison.winner.vector
                let loser = comparison.loser.vector
                var difference = 0.0
                for index in weights.indices {
                    difference += weights[index] * (winner[index] - loser[index])
                }
                let probability = sigmoid(difference)
                let error = 1 - probability
                for index in weights.indices {
                    gradient[index] += error * (winner[index] - loser[index])
                }
                biasGradient += error
            }
            let count = Double(comparisons.count)
            for index in weights.indices {
                weights[index] += learningRate * (gradient[index] / count - regularization * weights[index])
            }
            bias += learningRate * biasGradient / count
        }
        return (weights, bias)
    }

    private func sigmoid(_ value: Double) -> Double {
        1 / (1 + exp(-max(-30, min(30, value))))
    }
}

enum PreferencePairing {
    /// 在一组里挑一对“都还值得比较”的照片，优先不同动作阶段/相近质量。
    static func pair(in group: PhotoGroup) -> (ImageRecord, ImageRecord)? {
        let candidates = group.sortedRecords.filter {
            !$0.isCompanion && !$0.isUserExcluded && $0.isAnalyzed
        }
        guard candidates.count >= 2 else { return nil }
        let sorted = candidates.sorted { $0.score > $1.score }
        // 头两张通常是最难取舍的；偶尔换一对避免总比同一组。
        let top = Array(sorted.prefix(min(4, sorted.count)))
        if top.count >= 2 {
            let first = top[0]
            let second = top.first { $0.burstPhase != first.burstPhase } ?? top[1]
            return (first, second)
        }
        return (sorted[0], sorted[1])
    }
}
