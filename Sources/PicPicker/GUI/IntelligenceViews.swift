import SwiftUI

/// 评分可解释性：分数拆开显示，并标出算法关注的画面区域。
struct ScoreCard: View {
    let record: ImageRecord
    var scale: CGFloat = 1

    private var breakdown: QualityBreakdown {
        record.breakdown ?? Scoring.evaluate(record, scene: record.scene)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10 * scale) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(String(format: "%.1f", breakdown.final))
                    .font(.system(size: 38 * scale, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text(record.scoreExplanation?.headline ?? "评分")
                    .font(.system(size: 13 * scale))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }

            // V12：算法关注区域改为直接画在审阅页的照片上（悬停即显示），此处不再重复。
            Text("悬停照片可看到算法关注区域：绿框主体 / 黄框建议裁切")
                .font(.system(size: 10.5 * scale))
                .foregroundStyle(.tertiary)

            // 单列对齐：名称、进度条、分数各自成列，扫读时不会左右跳。
            VStack(spacing: 7 * scale) {
                ForEach(breakdown.items(for: record.scene)) { item in
                    metricRow(item.name, value: item.value, scale: scale)
                }
            }

            // V11 摄影专项质量：主体/眼睛清晰度、运动模糊、高光/暗部细节、色彩偏移。
            if record.primaryFaceRect != nil || record.motionBlurScore > 0.01 {
                Text("摄影专项")
                    .font(.system(size: 11.5 * scale, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
                VStack(spacing: 7 * scale) {
                    metricRow("主体清晰度", value: record.subjectSharpness * 100, scale: scale)
                    metricRow("眼睛清晰度", value: record.eyeSharpness * 100, scale: scale)
                    metricRow("运动模糊", value: 100 - record.motionBlurScore * 100, scale: scale)
                    metricRow("高光细节", value: record.highlightDetail * 100, scale: scale)
                    metricRow("暗部细节", value: record.shadowDetail * 100, scale: scale)
                    metricRow("色彩偏移", value: 100 - record.colorShift * 100, scale: scale)
                }
            }

        }
    }

    /// 一行指标：名称 + 胶囊进度条 + 数值（评分卡与对比视图共用视觉）。
    private func metricRow(_ name: String, value: Double, scale: CGFloat) -> some View {
        HStack(spacing: 8) {
            Text(name)
                .font(.system(size: 12.5 * scale))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 80 * scale, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(tint(value).gradient)
                        .frame(width: max(3, geometry.size.width * min(1, max(0, value / 100))))
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 6)
            Text("\(Int(value.rounded()))")
                .font(.system(size: 12.5 * scale).monospacedDigit())
                .foregroundStyle(.primary)
                .frame(width: 28 * scale, alignment: .trailing)
        }
        .frame(height: 18 * scale)
    }

    private func tint(_ value: Double) -> Color {
        ScoreTint.color(for: value)
    }
}

/// 评分条配色阈值：全 App 共用，保证评分卡与对比视图颜色一致。
enum ScoreTint {
    static func color(for value: Double) -> Color {
        if value >= 75 { return .green }
        if value >= 50 { return .yellow }
        return .orange
    }
}

struct RegionThumbnail: View {
    let record: ImageRecord
    @State private var image: NSImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                    overlay(geometry: geometry)
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        }
        .task(id: record.url) {
            image = await ThumbnailStore.shared.loadThumbnail(record.url)
        }
    }

    @ViewBuilder
    private func overlay(geometry: GeometryProxy) -> some View {
        if let subject = record.primaryFaceRect ?? record.salientRect {
            let fit = fittedRect(aspect: record.aspectRatio, in: geometry.size)
            let x = fit.minX + subject.x * fit.width
            let y = fit.minY + (1 - subject.y - subject.height) * fit.height
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(.green, lineWidth: 2)
                .frame(width: subject.width * fit.width, height: subject.height * fit.height)
                .position(x: x + subject.width * fit.width / 2, y: y + subject.height * fit.height / 2)
            Text("主体")
                .font(.caption2)
                .foregroundStyle(.white)
                .padding(2)
                .background(.green, in: Capsule())
                .position(x: x + 16, y: max(8, y - 6))
        }
        if let crops = record.composition?.crops.first {
            let fit = fittedRect(aspect: record.aspectRatio, in: geometry.size)
            let rect = crops.rect
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(.yellow, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                .frame(width: rect.width * fit.width, height: rect.height * fit.height)
                .position(
                    x: fit.minX + (rect.x + rect.width / 2) * fit.width,
                    y: fit.minY + (1 - rect.y - rect.height / 2) * fit.height
                )
        }
    }

    private func fittedRect(aspect: Double, in size: CGSize) -> CGRect {
        let container = max(0.01, aspect)
        if size.width / max(1, size.height) > container {
            let height = size.height
            let width = height * container
            return CGRect(x: (size.width - width) / 2, y: 0, width: width, height: height)
        }
        let width = size.width
        let height = width / container
        return CGRect(x: 0, y: (size.height - height) / 2, width: width, height: height)
    }
}

struct PreferenceComparisonView: View {
    @EnvironmentObject private var model: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("你更喜欢哪一张？")
                        .font(.title3.weight(.semibold))
                    Text("连续学习 \(model.preferenceCompleted)/\(model.preferenceTotal) · 累计 \(model.preferenceComparisonCount) 次。选择只影响个人偏好分，不改客观质量评分。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("结束学习") { model.dismissPreferenceComparison() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            if let pair = model.preferencePair {
                HStack(spacing: 16) {
                    candidate(pair.0)
                    candidate(pair.1)
                }
                .padding(16)
            }
        }
        .frame(width: 900, height: 560)
    }

    private func candidate(_ record: ImageRecord) -> some View {
        VStack(spacing: 8) {
            ThumbnailView(record: record, side: nil, aspectRatio: nil, fitWithinFrame: true, targetPixel: 2400)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .id("\(record.url.path)-preference")
                .onTapGesture { model.choosePreferred(record) }
            Text(record.originalName)
                .font(.caption)
                .lineLimit(1)
            Button("选这张") { model.choosePreferred(record) }
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
    }
}

struct StatisticsView: View {
    @EnvironmentObject private var model: AppViewModel

    private var stats: StatisticsSnapshot { model.statistics }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("摄影数据")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("关闭") { model.showStatistics = false }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 14) {
                        metric("照片", stats.total, .primary)
                        metric("保留", stats.kept, .green)
                        metric("重复", stats.duplicates, .orange)
                        metric("已审", stats.reviewed, .accentColor)
                        metric("RAW", stats.rawCount, .purple)
                    }
                    if stats.preferenceComparisons > 0 {
                        Label("已学习 \(stats.preferenceComparisons) 次偏好选择", systemImage: "person.crop.circle.badge.checkmark")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    section("器材使用与排除率", buckets: stats.cameras)
                    section("镜头使用与排除率", buckets: stats.lenses)
                    section("场景", buckets: stats.scenes)
                    section("焦段", buckets: stats.focalLengths)
                    section("快门", buckets: stats.shutter)
                    section("ISO", buckets: stats.iso)
                }
                .padding(20)
            }
        }
        .frame(width: 820, height: 700)
    }

    private func metric(_ title: String, _ value: Int, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(.system(size: 30, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func section(_ title: String, buckets: [StatisticsSnapshot.Bucket]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            if buckets.isEmpty {
                Text("暂无数据")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(buckets.prefix(8)) { bucket in
                    HStack(spacing: 8) {
                        Text(bucket.name)
                            .font(.caption)
                            .lineLimit(1)
                            .frame(width: 180, alignment: .leading)
                        // V12：显示排除率（= 100% - 保留率），与「按 X 排除废片」的流程一致。
                        let excludedRate = 1 - bucket.rate
                        GeometryReader { geometry in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.primary.opacity(0.07))
                                Capsule()
                                    .fill(excludedRate > 0.5 ? Color.orange.gradient : Color.accentColor.gradient)
                                    .frame(width: max(3, geometry.size.width * excludedRate))
                            }
                        }
                        .frame(height: 6)
                        Text("\(bucket.total - bucket.kept)/\(bucket.total)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 64, alignment: .trailing)
                        Text("\(Int((excludedRate * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .frame(width: 38, alignment: .trailing)
                    }
                }
            }
        }
    }
}
