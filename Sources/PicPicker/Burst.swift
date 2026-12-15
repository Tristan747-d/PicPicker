import Foundation

/// 连拍时序：同组内按拍摄时间排序，看动作阶段变化，而不是只挑最清晰的一张。
enum BurstAnalyzer {
    /// 同一组内两张照片之间像素亮度相关度的近似“运动量”。
    /// 连拍分组已经保证画面相似，这里只比较签名差异，不再做重对齐。
    static func analyze(
        records: [ImageRecord],
        distance: (ImageRecord, ImageRecord) -> Double?
    ) -> BurstAnalysis? {
        guard records.count > 1 else { return nil }
        let ordered = records.sorted { lhs, rhs in
            let left = lhs.captureDate ?? .distantPast
            let right = rhs.captureDate ?? .distantPast
            if left != right { return left < right }
            return naturalCompare(lhs.sortKey, rhs.sortKey)
        }

        let hasTimestamps = ordered.filter { $0.captureDate != nil }.count >= max(2, ordered.count / 2)
        let start = ordered.first?.captureDate
        var frames: [BurstFrame] = []
        var motions: [Double] = []
        for (index, record) in ordered.enumerated() {
            let motion: Double
            if index == 0 {
                motion = 0
            } else {
                let previous = ordered[index - 1]
                let feature = distance(previous, record) ?? 0
                let signature = signatureDistance(previous.signature, record.signature)
                motion = clamp(feature * 0.55 + signature * 0.45)
            }
            motions.append(motion)
            let seconds = record.captureDate.flatMap { date in
                start.map { date.timeIntervalSince($0) }
            } ?? 0
            frames.append(BurstFrame(
                record: record,
                index: index,
                secondsFromStart: seconds,
                motion: motion,
                phase: .staticMoment,
                momentScore: 0
            ))
        }

        let peakMotion = motions.max() ?? 0
        let smoothed = frames.indices.map { index -> Double in
            let lower = max(0, index - 1)
            let upper = min(frames.count - 1, index + 1)
            let slice = motions[lower...upper]
            return slice.reduce(0, +) / Double(slice.count)
        }

        frames = frames.enumerated().map { index, frame in
            let motion = smoothed[index]
            let relative = peakMotion > 0.001 ? motion / peakMotion : 0
            let phase: BurstPhase
            if index == 0 || relative < 0.35 {
                phase = .anticipation
            } else if relative > 0.82 {
                phase = .peak
            } else if index == frames.count - 1 || index > 0 && smoothed[index - 1] > relative {
                phase = .followThrough
            } else {
                phase = .peak
            }
            let sharp = clamp(frame.record.sharpness)
            let exposure = clamp(frame.record.exposure)
            let face = frame.record.faceQuality.map { clamp($0) } ?? 0.5
            let moment = clamp(relative * 0.42 + sharp * 0.26 + exposure * 0.16 + face * 0.16)
            return BurstFrame(
                record: frame.record,
                index: index,
                secondsFromStart: frame.secondsFromStart,
                motion: motion,
                phase: phase,
                momentScore: moment * 100
            )
        }

        for frame in frames {
            frame.record.burstPhase = frame.phase
            frame.record.momentScore = frame.momentScore
            frame.record.actionScore = clamp(frame.motion)
        }

        let peak = frames.max { lhs, rhs in
            if abs(lhs.momentScore - rhs.momentScore) > 0.001 {
                return lhs.momentScore < rhs.momentScore
            }
            return lhs.record.sharpness < rhs.record.sharpness
        }

        var recommended: [ImageRecord] = []
        if let peak { recommended.append(peak.record) }
        // 再推荐一张动作阶段明显不同、且技术质量尚可的帧，方便组图叙事。
        let alternate = frames
            .filter { frame in
                guard let peak else { return false }
                return frame.phase != peak.phase
                    && frame.momentScore >= peak.momentScore - 18
                    && frame.record.sharpness >= 0.35
                    && frame.record !== peak.record
            }
            .max { $0.momentScore < $1.momentScore }
        if let alternate { recommended.append(alternate.record) }

        var notes: [String] = []
        if hasTimestamps, let first = ordered.first?.captureDate, let last = ordered.last?.captureDate {
            let duration = last.timeIntervalSince(first)
            notes.append(String(format: "连拍跨 %.2f 秒", duration))
        }
        if let peak {
            notes.append("动作峰值约在第 \(peak.index + 1) 张（\(peak.phase.rawValue)）")
        }
        let phaseCount = Set(frames.map(\.phase)).count
        if phaseCount >= 3 {
            notes.append("检测到 \(phaseCount) 个动作阶段，可考虑保留 2 张组成叙事")
        }

        return BurstAnalysis(
            frames: frames,
            peak: peak,
            recommended: recommended,
            notes: notes
        )
    }

    /// 96×96 亮度签名的平均绝对差，用来区分“动作变化”与“几乎静止”。
    static func signatureDistance(_ lhs: ThumbnailSignature?, _ rhs: ThumbnailSignature?) -> Double {
        guard let lhs, let rhs, lhs.luma.count == rhs.luma.count, !lhs.luma.isEmpty else { return 0 }
        var sum = 0
        for index in lhs.luma.indices {
            sum += abs(Int(lhs.luma[index]) - Int(rhs.luma[index]))
        }
        return clamp(Double(sum) / Double(lhs.luma.count) / 64)
    }
}

enum ActionMeter {
    static func score(sharpness: Double, record: ImageRecord) -> Double {
        var value = sharpness
        if let shutter = record.shutterSeconds {
            if shutter <= 1.0 / 500.0 { value += 0.08 }
            if shutter >= 1.0 / 30.0 { value -= 0.10 }
        }
        if record.faceCount > 0, let face = record.faceQuality {
            value += (face - 0.5) * 0.20
        }
        return clamp(value)
    }
}
