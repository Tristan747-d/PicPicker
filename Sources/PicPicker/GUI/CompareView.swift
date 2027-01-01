import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// V12 选片结果对比：在审阅页内直接平铺两张图，共享同一套缩放/平移状态，
/// 同步放大查看细节（100% 局部）。不做全屏弹层，不遮挡界面。
struct CompareView: View {
    @EnvironmentObject private var model: AppViewModel
    let left: ImageRecord
    let right: ImageRecord

    @State private var leftImage: NSImage?
    @State private var rightImage: NSImage?
    /// 同步缩放与平移；任一侧操作，两侧一起跟随。
    @State private var scale = 1.0
    @State private var offset = CGPoint(x: 0, y: 0)
    @State private var isDragging = false
    @State private var dragStart = CGPoint(x: 0, y: 0)
    @State private var originOffset = CGPoint(x: 0, y: 0)

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                CompareImagePane(
                    image: $leftImage,
                    scale: $scale,
                    offset: $offset,
                    dragging: $isDragging,
                    start: $dragStart,
                    origin: $originOffset
                )
                Divider()
                CompareImagePane(
                    image: $rightImage,
                    scale: $scale,
                    offset: $offset,
                    dragging: $isDragging,
                    start: $dragStart,
                    origin: $originOffset
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, 8)

            CompareInfoPanel(left: left, right: right)
                .frame(maxHeight: 210)
            Divider()
            controlBar
                .frame(height: 40)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            async let l = ThumbnailStore.shared.preview(left.url, maxPixel: 2400)
            async let r = ThumbnailStore.shared.preview(right.url, maxPixel: 2400)
            leftImage = await l
            rightImage = await r
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Label("对比", systemImage: "arrow.left.and.right")
                .font(.subheadline.weight(.semibold))
            Text(left.originalName)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
            Text(right.originalName)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button("退出对比") { model.closeCompare() }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .glass(cornerRadius: 0)
    }

    private var controlBar: some View {
        HStack(spacing: 12) {
            Button { resetTransform() } label: {
                Label("重置", systemImage: "arrow.counterclockwise")
            }
            Button { zoom(-0.25) } label: { Label("缩小", systemImage: "minus") }
            Text(String(format: "%.2fx", scale))
                .monospacedDigit()
                .frame(width: 56)
            Button { zoom(0.25) } label: { Label("放大", systemImage: "plus") }
            Button { zoomToFit() } label: {
                Label("适应窗口", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            Spacer()
            Text("滚轮缩放 · 拖拽平移 · 两侧同步")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func zoom(_ delta: Double) {
        scale = max(0.1, min(12, scale + delta))
    }

    private func resetTransform() {
        scale = 1.0
        offset = CGPoint(x: 0, y: 0)
    }

    private func zoomToFit() {
        resetTransform()
    }
}

/// 单侧图像面板：拖拽平移、滚轮缩放（缩放/平移状态与另一侧共享）。
private struct CompareImagePane: View {
    @Binding var image: NSImage?
    @Binding var scale: Double
    @Binding var offset: CGPoint
    @Binding var dragging: Bool
    @Binding var start: CGPoint
    @Binding var origin: CGPoint

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaleEffect(scale)
                    .offset(x: offset.x, y: offset.y)
                    .clipped()
            } else {
                Rectangle().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.22))
                Image(systemName: "photo")
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    if !dragging {
                        dragging = true
                        start = value.location
                        origin = offset
                    }
                    offset = CGPoint(
                        x: origin.x + (value.location.x - start.x),
                        y: origin.y + (value.location.y - start.y)
                    )
                }
                .onEnded { _ in dragging = false }
        )
        .gesture(
            MagnifyGesture()
                .onChanged { value in
                    scale = max(0.1, min(12, scale * value.magnification))
                }
        )
        .background(ScrollWheelCatcher { delta in
            // delta > 0 表示向上滚（放大）
            scale = max(0.1, min(12, scale * (1 + delta * 0.05)))
        })
    }
}

/// 两侧指标对比：沿用 App 评分卡的视觉语言（胶囊条 + 同色阈值），
/// 一行一个指标，左右各一条，优者整条高亮。
private struct CompareInfoPanel: View {
    let left: ImageRecord
    let right: ImageRecord

    private struct Row: Identifiable {
        let id = UUID()
        let title: String
        let leftValue: Double?
        let rightValue: Double?
        /// 显示用文本（不可比较的项，如 ISO/焦段）。
        let leftText: String
        let rightText: String
        /// 数值越大越好；false 表示越小越好。
        let higherIsBetter: Bool
    }

    private var rows: [Row] {
        [
            Row(title: "最终评分", leftValue: left.score * 100, rightValue: right.score * 100,
                 leftText: fmt(left.score * 100), rightText: fmt(right.score * 100), higherIsBetter: true),
            Row(title: "客观质量", leftValue: left.objectiveScore, rightValue: right.objectiveScore,
                 leftText: fmt(left.objectiveScore), rightText: fmt(right.objectiveScore), higherIsBetter: true),
            Row(title: "整体清晰度", leftValue: left.sharpness * 100, rightValue: right.sharpness * 100,
                 leftText: fmt(left.sharpness * 100), rightText: fmt(right.sharpness * 100), higherIsBetter: true),
            Row(title: "主体清晰度", leftValue: left.subjectSharpness * 100, rightValue: right.subjectSharpness * 100,
                 leftText: fmt(left.subjectSharpness * 100), rightText: fmt(right.subjectSharpness * 100), higherIsBetter: true),
            Row(title: "眼睛清晰度", leftValue: left.eyeSharpness * 100, rightValue: right.eyeSharpness * 100,
                 leftText: fmt(left.eyeSharpness * 100), rightText: fmt(right.eyeSharpness * 100), higherIsBetter: true),
            Row(title: "曝光质量", leftValue: left.exposure * 100, rightValue: right.exposure * 100,
                 leftText: fmt(left.exposure * 100), rightText: fmt(right.exposure * 100), higherIsBetter: true),
            Row(title: "高光细节", leftValue: left.highlightDetail * 100, rightValue: right.highlightDetail * 100,
                 leftText: fmt(left.highlightDetail * 100), rightText: fmt(right.highlightDetail * 100), higherIsBetter: true),
            Row(title: "暗部细节", leftValue: left.shadowDetail * 100, rightValue: right.shadowDetail * 100,
                 leftText: fmt(left.shadowDetail * 100), rightText: fmt(right.shadowDetail * 100), higherIsBetter: true),
            Row(title: "运动模糊", leftValue: left.motionBlurScore * 100, rightValue: right.motionBlurScore * 100,
                 leftText: fmt(left.motionBlurScore * 100), rightText: fmt(right.motionBlurScore * 100), higherIsBetter: false),
            Row(title: "色彩偏移", leftValue: left.colorShift * 100, rightValue: right.colorShift * 100,
                 leftText: fmt(left.colorShift * 100), rightText: fmt(right.colorShift * 100), higherIsBetter: false),
            Row(title: "人脸数", leftValue: nil, rightValue: nil,
                 leftText: "\(left.faceCount)", rightText: "\(right.faceCount)", higherIsBetter: true),
            Row(title: "ISO", leftValue: nil, rightValue: nil,
                 leftText: left.iso.map(String.init) ?? "—",
                 rightText: right.iso.map(String.init) ?? "—", higherIsBetter: false),
            Row(title: "焦段", leftValue: nil, rightValue: nil,
                 leftText: focal(left), rightText: focal(right), higherIsBetter: false),
        ]
    }

    private func focal(_ record: ImageRecord) -> String {
        guard let value = record.focalLength, value > 0 else { return "—" }
        return "\(Int(value))mm"
    }

    private func fmt(_ value: Double) -> String {
        String(format: "%.0f", value)
    }

    private func leftWins(_ row: Row) -> Bool {
        guard let l = row.leftValue, let r = row.rightValue, abs(l - r) > 0.001 else { return false }
        return row.higherIsBetter ? l > r : l < r
    }

    private func rightWins(_ row: Row) -> Bool {
        guard let l = row.leftValue, let r = row.rightValue, abs(l - r) > 0.001 else { return false }
        return row.higherIsBetter ? r > l : r < l
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: 84)
                photoHead(left.originalName)
                photoHead(right.originalName)
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 14)

            ScrollView {
                VStack(spacing: 9) {
                    ForEach(rows) { row in
                        HStack(spacing: 10) {
                            Text(row.title)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(width: 74, alignment: .leading)
                            bar(value: row.leftValue, text: row.leftText, wins: leftWins(row))
                            bar(value: row.rightValue, text: row.rightText, wins: rightWins(row))
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func photoHead(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 与 App 评分卡同款：胶囊底 + 彩色进度条 + 数值。
    private func bar(value: Double?, text: String, wins: Bool) -> some View {
        HStack(spacing: 8) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    if let value {
                        Capsule()
                            .fill(ScoreTint.color(for: value).gradient)
                            .frame(width: max(3, geometry.size.width * min(1, max(0, value / 100))))
                    }
                }
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 6)
            Text(text)
                .font(.system(size: 12).monospacedDigit().weight(wins ? .semibold : .regular))
                .foregroundStyle(wins ? ScoreTint.color(for: value ?? 0) : Color.primary)
                .frame(width: 30, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(wins ? ScoreTint.color(for: value ?? 0).opacity(0.12) : Color.clear)
        )
    }
}

/// 捕获面板上的滚轮事件用于缩放。
/// SwiftUI 在 macOS 上没有 `onScrollWheel`，用一个透明 NSView 监听滚轮。
private struct ScrollWheelCatcher: NSViewRepresentable {
    let onScroll: (Double) -> Void

    func makeNSView(context: Context) -> ScrollViewCatcherView {
        let view = ScrollViewCatcherView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ nsView: ScrollViewCatcherView, context: Context) {
        nsView.onScroll = onScroll
    }

    final class ScrollViewCatcherView: NSView {
        var onScroll: ((Double) -> Void)?

        override func scrollWheel(with event: NSEvent) {
            // 纵向滚轮：向上为正
            onScroll?(Double(event.scrollingDeltaY))
        }
    }
}
