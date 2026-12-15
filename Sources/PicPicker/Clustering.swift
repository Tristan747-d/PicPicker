import Foundation
import Vision

struct StructuralScore {
    let luma: Double
    let edge: Double
    let color: Double
    let local: Double
}

/// 像素复核结果缓存：同一对照片只算一次，来回调阈值不重复计算。
private final class StructuralCache: @unchecked Sendable {
    private let lock = NSLock()
    private var scores: [Int: StructuralScore] = [:]

    func score(for key: Int, _ compute: () -> StructuralScore) -> StructuralScore {
        lock.lock()
        if let cached = scores[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let value = compute()
        lock.lock()
        scores[key] = value
        lock.unlock()
        return value
    }
}

/// 缩放采样的坐标/权重只跟尺寸和缩放系数有关，按需缓存一次即可。
private final class ResamplePlanCache: @unchecked Sendable {
    struct Plan {
        let x0: [Int]
        let x1: [Int]
        let wx: [Double]
        let y0: [Int]
        let y1: [Int]
        let wy: [Double]
    }

    private let lock = NSLock()
    private var plans: [Int: Plan] = [:]

    func plan(side: Int, zoom: Double) -> Plan {
        let key = side * 10_000 + Int((zoom * 1000).rounded())
        lock.lock()
        defer { lock.unlock() }
        if let existing = plans[key] { return existing }

        let center = (Double(side) - 1) / 2
        func axis() -> (indices: [Int], neighbours: [Int], weights: [Double]) {
            var indices = [Int](repeating: 0, count: side)
            var neighbours = [Int](repeating: 0, count: side)
            var weights = [Double](repeating: 0, count: side)
            for index in 0..<side {
                let source = center + (Double(index) - center) * zoom
                let clamped = min(Double(side - 1), max(0, source))
                let lower = Int(clamped.rounded(.down))
                indices[index] = lower
                neighbours[index] = min(side - 1, lower + 1)
                weights[index] = clamped - Double(lower)
            }
            return (indices, neighbours, weights)
        }
        let x = axis()
        let y = axis()
        let plan = Plan(
            x0: x.indices,
            x1: x.neighbours,
            wx: x.weights,
            y0: y.indices,
            y1: y.neighbours,
            wy: y.weights
        )
        plans[key] = plan
        return plan
    }
}

struct SimilarityIndex {
    let records: [ImageRecord]
    private let count: Int
    private let distances: [Float]?
    private static let eagerMatrixLimit = 2500

    /// 全部阈值来自可重新标定的 profile，代码里不写死事件相关的数字。
    let profile: GroupingProfile
    private let structuralCache = StructuralCache()

    init(records: [ImageRecord], profile: GroupingProfile = .default) {
        self.records = records
        self.profile = profile
        self.count = records.count

        guard count <= Self.eagerMatrixLimit else {
            self.distances = nil
            return
        }

        var matrix = [Float](repeating: .greatestFiniteMagnitude, count: count * count)
        for i in 0..<count {
            matrix[i * count + i] = 0
            guard let lhs = records[i].featurePrint else { continue }
            for j in (i + 1)..<count {
                guard let rhs = records[j].featurePrint else { continue }
                if let distance = try? lhs.distance(to: rhs) {
                    matrix[i * count + j] = Float(distance)
                    matrix[j * count + i] = Float(distance)
                }
            }
        }
        self.distances = matrix
    }

    func distance(_ i: Int, _ j: Int) -> Double {
        if let distances {
            return Double(distances[i * count + j])
        }
        guard let lhs = records[i].featurePrint, let rhs = records[j].featurePrint else {
            return 1
        }
        return (try? lhs.distance(to: rhs)) ?? 1
    }

    func distance(between lhs: ImageRecord, and rhs: ImageRecord) -> Double? {
        guard let left = records.firstIndex(where: { $0 === lhs }),
              let right = records.firstIndex(where: { $0 === rhs }) else {
            return nil
        }
        return distance(left, right)
    }

    func groups(threshold: Double, verdicts: [Int: Bool] = [:]) -> [PhotoGroup] {
        guard count > 0 else { return [] }

        // 小规模使用预计算矩阵；大规模不建矩阵，但保留 complete-link 语义，内存更低。
        let clusters = completeLinkClusters(threshold: threshold, verdicts: verdicts)

        var rawGroups = clusters
            .filter { $0.count > 1 }
            .map { indices in indices.map { records[$0] } }

        var burstByGroup: [String: BurstAnalysis] = [:]
        for members in rawGroups {
            rescoreGroup(members)
            let key = members.map(\.sortKey).sorted(by: naturalCompare).first ?? ""
            let hasTimeGap = members.compactMap(\.captureDate).sorted().first.map { first in
                members.compactMap(\.captureDate).contains { $0.timeIntervalSince(first) <= 20 }
            } ?? false
            let sameSequence = members.compactMap(\.sequenceKey).first.map { key in
                members.allSatisfy { $0.sequenceKey == key }
            } ?? false
            guard hasTimeGap || sameSequence else { continue }
            if let analysis = BurstAnalyzer.analyze(
                records: members,
                distance: { lhs, rhs in self.distance(between: lhs, and: rhs) }
            ) {
                burstByGroup[key] = analysis
                rescoreGroup(members)
            }
        }

        rawGroups.sort { lhs, rhs in
            let left = lhs.map(\.sortKey).sorted(by: naturalCompare).first ?? ""
            let right = rhs.map(\.sortKey).sorted(by: naturalCompare).first ?? ""
            return naturalCompare(left, right)
        }

        return rawGroups.enumerated().map { offset, members in
            let winner = members.max { lhs, rhs in
                if abs(lhs.score - rhs.score) > 0.0001 {
                    return lhs.score < rhs.score
                }
                if abs(lhs.sharpness - rhs.sharpness) > 0.0001 {
                    return lhs.sharpness < rhs.sharpness
                }
                return naturalCompare(rhs.sortKey, lhs.sortKey)
            } ?? members[0]

            for member in members {
                member.groupID = offset + 1
                if member === winner {
                    member.distanceToBest = 0
                } else if let winnerIndex = records.firstIndex(where: { $0 === winner }),
                          let memberIndex = records.firstIndex(where: { $0 === member }) {
                    member.distanceToBest = distance(memberIndex, winnerIndex)
                }
            }
            var group = PhotoGroup(id: offset + 1, records: members, winner: winner)
            let key = members.map(\.sortKey).sorted(by: naturalCompare).first ?? ""
            group.burstAnalysis = burstByGroup[key]
            return group
        }
    }

    /// Small and typical folders: a photo joins a group only when it is similar to
    /// every existing member. This keeps unrelated scenes from chaining together.
    private func completeLinkClusters(threshold: Double, verdicts: [Int: Bool]) -> [[Int]] {
        var clusters: [[Int]] = []

        for index in 0..<count where records[index].signature != nil {
            var bestCluster: Int?
            var bestDistance = Double.greatestFiniteMagnitude

            for (clusterIndex, members) in clusters.enumerated() {
                var maximumDistance = 0.0
                var compatible = true
                for member in members {
                    guard isSimilar(index, member, threshold: threshold, verdicts: verdicts) else {
                        compatible = false
                        break
                    }
                    maximumDistance = max(maximumDistance, distance(index, member))
                }
                if compatible, maximumDistance < bestDistance {
                    bestDistance = maximumDistance
                    bestCluster = clusterIndex
                }
            }

            if let bestCluster {
                clusters[bestCluster].append(index)
            } else {
                clusters.append([index])
            }
        }
        return clusters
    }

    private func hammingDistance(_ lhs: UInt64, _ rhs: UInt64) -> Int {
        (lhs ^ rhs).nonzeroBitCount
    }

    /// 低于任何可用阈值都救不回来的相关度，直接判负（省掉细化搜索）。
    private static let earlyExitFloor = 0.65
    private static let resamplePlans = ResamplePlanCache()

    /// 把 `source` 的中心 `zoom` 区域双线性放大到整幅，用来对齐被裁剪/缩放过的副本。
    private static func resample(
        _ source: [UInt8],
        side: Int,
        zoom: Double
    ) -> [UInt8] {
        if zoom >= 0.999 { return source }
        let plan = resamplePlans.plan(side: side, zoom: zoom)
        var output = [UInt8](repeating: 0, count: side * side)
        for y in 0..<side {
            let rowA = plan.y0[y] * side
            let rowB = plan.y1[y] * side
            let wy = plan.wy[y]
            let outRow = y * side
            for x in 0..<side {
                let x0 = plan.x0[x]
                let x1 = plan.x1[x]
                let wx = plan.wx[x]
                let top = Double(source[rowA + x0])
                    + (Double(source[rowA + x1]) - Double(source[rowA + x0])) * wx
                let bottom = Double(source[rowB + x0])
                    + (Double(source[rowB + x1]) - Double(source[rowB + x0])) * wx
                output[outRow + x] = UInt8(
                    clamping: Int((top + (bottom - top) * wy).rounded())
                )
            }
        }
        return output
    }

    /// 像素比对拿不准的照片对（灰区），需要视觉模型给结论。
    func grayBandPairs(threshold: Double) -> [(key: Int, lhs: ImageRecord, rhs: ImageRecord)] {
        guard count > 1 else { return [] }
        var result: [(key: Int, lhs: ImageRecord, rhs: ImageRecord)] = []
        for lhs in 0..<count where records[lhs].signature != nil {
            for rhs in (lhs + 1)..<count where records[rhs].signature != nil {
                guard isCoarseCandidate(lhs, rhs) else { continue }
                guard let left = records[lhs].signature,
                      let right = records[rhs].signature else { continue }
                let requirement = profile.adjustedRequirement(
                    threshold: threshold,
                    burstRelaxation: burstRelaxation(lhs, rhs),
                    lhs: records[lhs],
                    rhs: records[rhs]
                )
                let score = structuralScore(lhs, rhs, left: left, right: right)
                guard needsModel(score, requirement: requirement) else { continue }
                result.append((Self.pairKey(lhs, rhs, count: count), records[lhs], records[rhs]))
            }
        }
        return result
    }

    /// 离线标定用：把所有候选照片对的像素特征导成 TSV。
    func calibrationRows(threshold: Double, root: URL) -> [String] {
        guard count > 1 else { return [] }
        var rows: [String] = []
        for lhs in 0..<count where records[lhs].signature != nil {
            for rhs in (lhs + 1)..<count where records[rhs].signature != nil {
                guard isCoarseCandidate(lhs, rhs) else { continue }
                guard let left = records[lhs].signature,
                      let right = records[rhs].signature else { continue }
                let score = structuralScore(lhs, rhs, left: left, right: right)
                let requirement = profile.adjustedRequirement(
                    threshold: threshold,
                    burstRelaxation: burstRelaxation(lhs, rhs),
                    lhs: records[lhs],
                    rhs: records[rhs]
                )
                let grouped = profile.passesPixelGate(
                    score,
                    requirement: requirement,
                    localFloor: Self.isSameInstantBurst(records[lhs], records[rhs])
                        ? profile.pair.localFloor : nil
                )
                let gap: Double
                if let a = records[lhs].captureDate, let b = records[rhs].captureDate {
                    gap = abs(a.timeIntervalSince(b)).rounded()
                } else {
                    gap = -1
                }
                rows.append(String(
                    format: "%@\t%.1f\t%.1f\t%.1f\t%.4f\t%.4f\t%.4f\t%.4f\t%d\t%@\t%@\t%@",
                    root.path,
                    distance(lhs, rhs),
                    Double(hammingDistance(records[lhs].dHash ?? 0, records[rhs].dHash ?? 0)),
                    gap,
                    score.luma,
                    score.edge,
                    score.color,
                    score.local,
                    grouped ? 1 : 0,
                    records[lhs].sortKey,
                    records[rhs].sortKey,
                    Self.isBurstNeighbor(records[lhs], records[rhs]) ? "burst" : "-"
                ))
            }
        }
        return rows
    }

    private static func isBurstNeighbor(_ left: ImageRecord, _ right: ImageRecord) -> Bool {
        guard let leftKey = left.sequenceKey, let rightKey = right.sequenceKey,
              leftKey == rightKey,
              let leftNumber = left.sequenceNumber,
              let rightNumber = right.sequenceNumber,
              leftNumber != rightNumber,
              abs(leftNumber - rightNumber) <= 3 else {
            return false
        }
        return true
    }

    /// 同一瞬间的连拍帧：编号相邻且拍摄时间相差不超过 1 秒。
    /// 这类帧允许在局部块上放宽，避免观众/手臂的小幅移动造成漏合并。
    private static func isSameInstantBurst(_ left: ImageRecord, _ right: ImageRecord) -> Bool {
        guard isBurstNeighbor(left, right),
              let leftDate = left.captureDate,
              let rightDate = right.captureDate else { return false }
        return abs(leftDate.timeIntervalSince(rightDate)) <= 1.0
    }

    static func needsModel(_ score: StructuralScore, requirement: Double) -> Bool {
        GroupingProfile.default.needsModel(score, requirement: requirement)
    }

    func needsModel(_ score: StructuralScore, requirement: Double) -> Bool {
        guard !isIdenticalCopy(score) else { return false }
        return score.luma >= requirement - profile.pair.grayTolerance
            && score.luma <= requirement + profile.pair.confidentMargin
            && score.edge >= requirement - 0.25
            && score.color >= requirement - profile.pair.colorAllowance - 0.20
            && score.local >= requirement - profile.pair.localAllowance - 0.20
    }

    private func isIdenticalCopy(_ score: StructuralScore) -> Bool {
        profile.isIdentical(score)
    }

    private func isCoarseCandidate(_ lhs: Int, _ rhs: Int) -> Bool {
        let left = records[lhs]
        let right = records[rhs]
        if left.featurePrint != nil, right.featurePrint != nil,
           distance(lhs, rhs) <= profile.pair.featureCutoff {
            return true
        }
        if let a = left.dHash, let b = right.dHash {
            return hammingDistance(a, b) <= profile.pair.hashCutoff
        }
        return false
    }

    private func isSimilar(
        _ lhs: Int,
        _ rhs: Int,
        threshold: Double,
        verdicts: [Int: Bool]
    ) -> Bool {
        let left = records[lhs]
        let right = records[rhs]
        guard let leftSignature = left.signature,
              let rightSignature = right.signature else {
            return false
        }

        guard isCoarseCandidate(lhs, rhs) else { return false }

        let score = structuralScore(
            lhs,
            rhs,
            left: leftSignature,
            right: rightSignature
        )
        let requirement = profile.adjustedRequirement(
            threshold: threshold,
            burstRelaxation: burstRelaxation(lhs, rhs),
            lhs: left,
            rhs: right
        )
        let pixelVerdict = profile.passesPixelGate(
            score,
            requirement: requirement,
            localFloor: Self.isSameInstantBurst(left, right) ? profile.pair.localFloor : nil
        )
        if isIdenticalCopy(score) {
            return pixelVerdict
        }
        if let verdict = verdicts[Self.pairKey(lhs, rhs, count: count)],
           needsModel(score, requirement: requirement) {
            return verdict
        }
        return pixelVerdict
    }

    /// 阈值越大表示越宽松；连拍相邻帧可以放宽一点点，但仍需通过像素复核。
    static func structuralRequirement(threshold: Double) -> Double {
        GroupingProfile.default.requirement(threshold: threshold)
    }

    /// 连续编号只是“连拍候选”，像素复核仍然必须通过。
    private func burstRelaxation(_ lhs: Int, _ rhs: Int) -> Double {
        let left = records[lhs]
        let right = records[rhs]
        guard
            let leftKey = left.sequenceKey,
            let rightKey = right.sequenceKey,
            leftKey == rightKey,
            let leftNumber = left.sequenceNumber,
            let rightNumber = right.sequenceNumber,
            leftNumber != rightNumber,
            abs(leftNumber - rightNumber) <= profile.burst.numberGap
        else {
            return 0
        }

        if let leftDate = left.captureDate, let rightDate = right.captureDate {
            return abs(leftDate.timeIntervalSince(rightDate)) <= profile.burst.maxGapSeconds
                ? profile.burst.relaxation
                : 0
        }
        return profile.burst.relaxation * 0.67
    }

    private func structuralScore(
        _ lhs: Int,
        _ rhs: Int,
        left: ThumbnailSignature,
        right: ThumbnailSignature
    ) -> StructuralScore {
        let key = Self.pairKey(lhs, rhs, count: count)
        return structuralCache.score(for: key) {
            Self.compare(
                left,
                right,
                leftColor: records[lhs].colorSignature,
                rightColor: records[rhs].colorSignature,
                profile: profile
            )
        }
    }

    /// 照片对的下标哈希，与调用顺序无关。
    private static func pairKey(_ lhs: Int, _ rhs: Int, count: Int) -> Int {
        min(lhs, rhs) * count + max(lhs, rhs)
    }

    /// 先在小图上搜索平移和缩放，再到大图上细化；最后分别比较亮度与梯度结构。
    static func compare(
        _ lhs: ThumbnailSignature,
        _ rhs: ThumbnailSignature,
        leftColor: ColorSignature? = nil,
        rightColor: ColorSignature? = nil,
        profile: GroupingProfile = .default
    ) -> StructuralScore {
        // 1. 粗层：同时搜索平移和缩放，容忍小幅裁剪 / 画幅差异。
        let coarseSide = ThumbnailSignature.coarseSide
        var bestCoarse = -Double.infinity
        var bestLHS = 1.0
        var bestRHS = 1.0
        var coarseOffset = (dx: 0, dy: 0)
        for lhsZoom in profile.pair.zoomLevels {
            let left = resample(lhs.coarse, side: coarseSide, zoom: lhsZoom)
            for rhsZoom in profile.pair.zoomLevels {
                let right = resample(rhs.coarse, side: coarseSide, zoom: rhsZoom)
                let shift = bestShift(
                    left,
                    right,
                    side: coarseSide,
                    radius: 2
                )
                let score = correlation(
                    left,
                    right,
                    side: coarseSide,
                    dx: shift.dx,
                    dy: shift.dy
                )
                if score > bestCoarse {
                    bestCoarse = score
                    bestLHS = lhsZoom
                    bestRHS = rhsZoom
                    coarseOffset = shift
                }
            }
        }

        let baseX = coarseOffset.dx * 4
        let baseY = coarseOffset.dy * 4
        let leftLuma = resample(
            lhs.luma,
            side: ThumbnailSignature.side,
            zoom: bestLHS
        )
        let rightLuma = resample(
            rhs.luma,
            side: ThumbnailSignature.side,
            zoom: bestRHS
        )

        // 2. 细层：在粗层给出的位置上做 ±3 像素的亮度复核。
        let size = ThumbnailSignature.side
        var luma = correlation(
            leftLuma,
            rightLuma,
            side: size,
            dx: baseX,
            dy: baseY
        )
        var bestX = baseX
        var bestY = baseY
        for dy in (baseY - 3)...(baseY + 3) {
            for dx in (baseX - 3)...(baseX + 3) {
                let candidate = correlation(
                    leftLuma,
                    rightLuma,
                    side: size,
                    dx: dx,
                    dy: dy
                )
                if candidate > luma {
                    luma = candidate
                    bestX = dx
                    bestY = dy
                }
            }
        }
        if luma < Self.earlyExitFloor {
            return StructuralScore(luma: luma, edge: 0, color: 0, local: 0)
        }

        let leftEdge = resample(lhs.edge, side: size, zoom: bestLHS)
        let rightEdge = resample(rhs.edge, side: size, zoom: bestRHS)
        var edge = -1.0
        for dy in (bestY - 1)...(bestY + 1) {
            for dx in (bestX - 1)...(bestX + 1) {
                let candidate = correlation(
                    leftEdge,
                    rightEdge,
                    side: size,
                    dx: dx,
                    dy: dy
                )
                edge = max(edge, candidate)
            }
        }
        let color = colorScore(
            leftColor: leftColor,
            rightColor: rightColor,
            leftZoom: bestLHS,
            rightZoom: bestRHS,
            dx: bestX,
            dy: bestY
        )
        let local = localScore(leftLuma, rightLuma, side: size, dx: bestX, dy: bestY)
        return StructuralScore(luma: luma, edge: edge, color: color, local: local)
    }

    /// 颜色分数：RGB 通道分别做归一化相关，再取平均；没有颜色签名时中性通过。
    private static func colorScore(
        leftColor: ColorSignature?,
        rightColor: ColorSignature?,
        leftZoom: Double,
        rightZoom: Double,
        dx: Int,
        dy: Int
    ) -> Double {
        guard let leftColor, let rightColor else { return 1 }
        let side = ColorSignature.side
        let scale = Double(side) / Double(ThumbnailSignature.side)
        let cdx = Int((Double(dx) * scale).rounded())
        let cdy = Int((Double(dy) * scale).rounded())
        let pairs: [(UInt8, UInt8)] = [
            (0, 0), (1, 1), (2, 2)
        ]
        _ = pairs
        let channels: [([UInt8], [UInt8])] = [
            (leftColor.red, rightColor.red),
            (leftColor.green, rightColor.green),
            (leftColor.blue, rightColor.blue)
        ]
        var total = 0.0
        for (left, right) in channels {
            let l = resample(left, side: side, zoom: leftZoom)
            let r = resample(right, side: side, zoom: rightZoom)
            total += correlation(l, r, side: side, dx: cdx, dy: cdy)
        }
        return total / 3.0
    }

    /// 在同一次对齐结果上计算 3×3 局部块的最低相关性，避免小主体变化被全图均值稀释。
    ///
    /// 每块允许在全局对齐位置附近再微调 ±2 像素：舞台/球场里主体或前景观众
    /// 小幅移动时，固定网格会把同一瞬间的相邻帧误判成不同画面。
    private static func localScore(
        _ a: [UInt8],
        _ b: [UInt8],
        side: Int,
        dx: Int,
        dy: Int
    ) -> Double {
        let grid = 3
        let searchRadius = 2
        var worst = 1.0
        for gy in 0..<grid {
            for gx in 0..<grid {
                let x0 = gx * side / grid
                let x1 = (gx + 1) * side / grid
                let y0 = gy * side / grid
                let y1 = (gy + 1) * side / grid
                var score = -1.0
                for sy in -searchRadius...searchRadius {
                    for sx in -searchRadius...searchRadius {
                        score = max(score, regionCorrelation(
                            a,
                            b,
                            side: side,
                            dx: dx + sx,
                            dy: dy + sy,
                            x0: x0,
                            x1: x1,
                            y0: y0,
                            y1: y1
                        ))
                    }
                }
                worst = min(worst, score)
            }
        }
        return worst
    }

    private static func regionCorrelation(
        _ a: [UInt8],
        _ b: [UInt8],
        side: Int,
        dx: Int,
        dy: Int,
        x0: Int,
        x1: Int,
        y0: Int,
        y1: Int
    ) -> Double {
        var n = 0.0
        var sa = 0.0
        var sb = 0.0
        var saa = 0.0
        var sbb = 0.0
        var sab = 0.0
        for y in y0..<y1 {
            let by = y + dy
            guard by >= 0, by < side else { continue }
            let rowA = y * side
            let rowB = by * side
            for x in x0..<x1 {
                let bx = x + dx
                guard bx >= 0, bx < side else { continue }
                let va = Double(a[rowA + x])
                let vb = Double(b[rowB + bx])
                n += 1
                sa += va
                sb += vb
                saa += va * va
                sbb += vb * vb
                sab += va * vb
            }
        }
        guard n >= 64 else { return 1 }
        let numerator = n * sab - sa * sb
        let denominator = ((n * saa - sa * sa) * (n * sbb - sb * sb)).squareRoot()
        guard denominator > 1e-6 else { return 1 }
        return numerator / denominator
    }

    private static func bestShift(
        _ a: [UInt8],
        _ b: [UInt8],
        side: Int,
        radius: Int
    ) -> (dx: Int, dy: Int) {
        var bestScore = -Double.infinity
        var best = (dx: 0, dy: 0)
        for dy in -radius...radius {
            for dx in -radius...radius {
                let score = correlation(a, b, side: side, dx: dx, dy: dy)
                if score > bestScore {
                    bestScore = score
                    best = (dx, dy)
                }
            }
        }
        return best
    }

    /// 归一化互相关；dx/dy 表示 a(x,y) 对应 b(x+dx, y+dy)。
    private static func correlation(
        _ a: [UInt8],
        _ b: [UInt8],
        side: Int,
        dx: Int,
        dy: Int
    ) -> Double {
        let xStart = max(0, -dx)
        let xEnd = min(side, side - dx)
        let yStart = max(0, -dy)
        let yEnd = min(side, side - dy)
        guard xEnd - xStart >= 8, yEnd - yStart >= 8 else { return -1 }

        var n = 0.0
        var sa = 0.0
        var sb = 0.0
        var saa = 0.0
        var sbb = 0.0
        var sab = 0.0
        for y in yStart..<yEnd {
            let rowA = y * side
            let rowB = (y + dy) * side + dx
            for x in xStart..<xEnd {
                let va = Double(a[rowA + x])
                let vb = Double(b[rowB + x])
                n += 1
                sa += va
                sb += vb
                saa += va * va
                sbb += vb * vb
                sab += va * vb
            }
        }

        let numerator = n * sab - sa * sb
        let denominator = ((n * saa - sa * sa) * (n * sbb - sb * sb)).squareRoot()
        guard denominator > 1e-6 else { return 0 }
        return numerator / denominator
    }

    private func rescoreGroup(_ members: [ImageRecord]) {
        let maxSharpness = members.map(\.sharpnessRaw).max() ?? 0

        for record in members {
            let relativeSharpness = maxSharpness > 0
                ? clamp(sqrt(record.sharpnessRaw / maxSharpness))
                : 0.5
            var breakdown = Scoring.evaluate(
                record,
                scene: record.scene,
                relativeSharpness: relativeSharpness,
                personal: PreferenceModel.shared.score(for: record)
            )
            if record.isUtility {
                breakdown.final = max(0, breakdown.final - 15)
                breakdown.objective = max(0, breakdown.objective - 15)
            }
            record.breakdown = breakdown
            record.objectiveScore = breakdown.objective
            record.sceneFitScore = breakdown.sceneFit
            record.personalScore = breakdown.personal
            record.score = clamp(breakdown.final / 100)
            record.selectionScore = record.score
            record.scoreExplanation = Scoring.explanation(for: record, scene: record.scene)
        }
    }
}

/// 把审阅阶段的人工选择（排除 / 指定最佳）应用到分组结果。
enum GroupEditor {
    static func refine(
        groups: [PhotoGroup],
        distance: (ImageRecord, ImageRecord) -> Double?
    ) -> [PhotoGroup] {
        var refined: [(members: [ImageRecord], winner: ImageRecord)] = []

        for group in groups {
            let members = group.isReviewBatch
                ? group.records
                : group.records.filter { !$0.isUserExcluded }
            guard members.count > 1 else { continue }

            let pinned = members.filter(\.isUserWinner)
            let candidates = pinned.isEmpty ? members : pinned
            let winner = candidates.max { isWorse($0, than: $1) } ?? members[0]
            refined.append((members, winner))
        }

        refined.sort { lhs, rhs in
            let left = lhs.members.map(\.sortKey).sorted(by: naturalCompare).first ?? ""
            let right = rhs.members.map(\.sortKey).sorted(by: naturalCompare).first ?? ""
            return naturalCompare(left, right)
        }

        return refined.enumerated().map { offset, entry in
            let id = offset + 1
            for member in entry.members {
                member.groupID = id
                member.distanceToBest = member === entry.winner
                    ? 0
                    : distance(member, entry.winner)
            }
            var group = PhotoGroup(id: id, records: entry.members, winner: entry.winner)
            group.recommendedWinner = entry.winner
            return group
        }
    }

    private static func isWorse(_ lhs: ImageRecord, than rhs: ImageRecord) -> Bool {
        if abs(lhs.score - rhs.score) > 0.0001 {
            return lhs.score < rhs.score
        }
        if abs(lhs.sharpness - rhs.sharpness) > 0.0001 {
            return lhs.sharpness < rhs.sharpness
        }
        return naturalCompare(rhs.sortKey, lhs.sortKey)
    }
}
