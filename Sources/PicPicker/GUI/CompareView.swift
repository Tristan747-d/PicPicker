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

/// 两侧指标对比表：一行一个指标，左右各一列，优者高亮。
/// 比左右各列一份相同指标更好读——对比时要看的是"谁更好"，不是两份清单。
private struct CompareInfoPanel: View {
    let left: ImageRecord
    let right: ImageRecord

    /// 一行对比项：标题、取值函数、是否越大越好。
    private struct Row: Identifiable {
        let id = UUID()
        let title: String
        let leftValue: String
        let rightValue: String
        /// 可比较的数值；nil 表示仅供参考（不做优劣判断）。
        let leftNumber: Double?
        let rightNumber: Double?
        let higherIsBetter: Bool
    }

    private var rows: [Row] {
        func num(_ value: Double) -> Double { value }
        return [
            Row(title: "最终评分",
                 leftValue: fmt(left.score * 100), rightValue: fmt(right.score * 100),
                 leftNumber: num(left.score * 100), rightNumber: num(right.score * 100),
                 higherIsBetter: true),
            Row(title: "客观质量",
                 leftValue: fmt(left.objectiveScore), rightValue: fmt(right.objectiveScore),
                 leftNumber: num(left.objectiveScore), rightNumber: num(right.objectiveScore),
                 higherIsBetter: true),
            Row(title: "清晰度",
                 leftValue: fmt(left.sharpness * 100), rightValue: fmt(right.sharpness * 100),
                 leftNumber: num(left.sharpness * 100), rightNumber: num(right.sharpness * 100),
                 higherIsBetter: true),
            Row(title: "主体清晰度",
                 leftValue: fmt(left.subjectSharpness * 100), rightValue: fmt(right.subjectSharpness * 100),
                 leftNumber: num(left.subjectSharpness * 100), rightNumber: num(right.subjectSharpness * 100),
                 higherIsBetter: true),
            Row(title: "眼睛清晰度",
                 leftValue: fmt(left.eyeSharpness * 100), rightValue: fmt(right.eyeSharpness * 100),
                 leftNumber: num(left.eyeSharpness * 100), rightNumber: num(right.eyeSharpness * 100),
                 higherIsBetter: true),
            Row(title: "曝光质量",
                 leftValue: fmt(left.exposure * 100), rightValue: fmt(right.exposure * 100),
                 leftNumber: num(left.exposure * 100), rightNumber: num(right.exposure * 100),
                 higherIsBetter: true),
            Row(title: "高光细节",
                 leftValue: fmt(left.highlightDetail * 100), rightValue: fmt(right.highlightDetail * 100),
                 leftNumber: num(left.highlightDetail * 100), rightNumber: num(right.highlightDetail * 100),
                 higherIsBetter: true),
            Row(title: "暗部细节",
                 leftValue: fmt(left.shadowDetail * 100), rightValue: fmt(right.shadowDetail * 100),
                 leftNumber: num(left.shadowDetail * 100), rightNumber: num(right.shadowDetail * 100),
                 higherIsBetter: true),
            Row(title: "运动模糊",
                 leftValue: fmt(left.motionBlurScore * 100) + "%",
                 rightValue: fmt(right.motionBlurScore * 100) + "%",
                 leftNumber: num(left.motionBlurScore * 100),
                 rightNumber: num(right.motionBlurScore * 100),
                 higherIsBetter: false),
            Row(title: "色彩偏移",
                 leftValue: fmt(left.colorShift * 100), rightValue: fmt(right.colorShift * 100),
                 leftNumber: num(left.colorShift * 100), rightNumber: num(right.colorShift * 100),
                 higherIsBetter: false),
            Row(title: "人脸数",
                 leftValue: "\(left.faceCount)", rightValue: "\(right.faceCount)",
                 leftNumber: nil, rightNumber: nil, higherIsBetter: true),
            Row(title: "ISO",
                 leftValue: left.iso.map(String.init) ?? "—",
                 rightValue: right.iso.map(String.init) ?? "—",
                 leftNumber: nil, rightNumber: nil, higherIsBetter: false),
            Row(title: "焦段",
                 leftValue: focal(left), rightValue: focal(right),
                 leftNumber: nil, rightNumber: nil, higherIsBetter: false),
        ]
    }

    private func focal(_ record: ImageRecord) -> String {
        guard let value = record.focalLength, value > 0 else { return "—" }
        return "\(Int(value))mm"
    }

    private func fmt(_ value: Double) -> String {
        String(format: "%.1f", value)
    }

    /// 优者返回 true，差者 false；平手或不可比时都返回 false。
    private func leftWins(_ row: Row) -> Bool {
        guard let l = row.leftNumber, let r = row.rightNumber, abs(l - r) > 0.001 else { return false }
        return row.higherIsBetter ? l > r : l < r
    }

    private func rightWins(_ row: Row) -> Bool {
        guard let l = row.leftNumber, let r = row.rightNumber, abs(l - r) > 0.001 else { return false }
        return row.higherIsBetter ? r > l : r < l
    }

    var body: some View {
        VStack(spacing: 0) {
            // 表头：两张照片各占一列
            HStack(spacing: 0) {
                Color.clear.frame(width: 108)
                headerCell(left.originalName, isLeft: true)
                headerCell(right.originalName, isLeft: false)
            }
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.06))

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        HStack(spacing: 0) {
                            Text(row.title)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 108, alignment: .leading)
                            valueCell(row.leftValue, wins: leftWins(row))
                            valueCell(row.rightValue, wins: rightWins(row))
                        }
                        .padding(.vertical, 4.5)
                        .padding(.horizontal, 14)
                        Divider().opacity(0.35)
                    }
                }
            }
        }
        // 不透明底：照片透上来会让文字读不清
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func headerCell(_ name: String, isLeft: Bool) -> some View {
        Text(name)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: isLeft ? .leading : .leading)
            .padding(.horizontal, 10)
    }

    private func valueCell(_ value: String, wins: Bool) -> some View {
        Text(value)
            .font(.caption.monospacedDigit().weight(wins ? .semibold : .regular))
            .foregroundStyle(wins ? Color.green : Color.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(wins ? Color.green.opacity(0.16) : Color.clear)
            )
            .frame(maxWidth: .infinity, alignment: .leading)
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
