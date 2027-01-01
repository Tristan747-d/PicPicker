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

            Divider()
            CompareInfoPanel(left: left, right: right)
                .frame(height: 170)
                .background(Color(nsColor: .windowBackgroundColor))
            Divider()
            controlBar
                .frame(height: 42)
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
        .glass(cornerRadius: 0)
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

/// 两侧指标与 EXIF 并排对比。
private struct CompareInfoPanel: View {
    let left: ImageRecord
    let right: ImageRecord

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 16) {
                CompareMetricColumn(record: left, title: left.originalName)
                Divider()
                CompareMetricColumn(record: right, title: right.originalName)
            }
            .padding(12)
        }
    }
}

private struct CompareMetricColumn: View {
    let record: ImageRecord
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline.weight(.semibold))
            metric("评分", String(format: "%.1f", record.score * 100))
            metric("客观质量", String(format: "%.1f", record.objectiveScore))
            metric("清晰度", String(format: "%.1f", record.sharpness * 100))
            if record.primaryFaceRect != nil {
                metric("主体清晰度", String(format: "%.1f", record.subjectSharpness * 100))
                metric("眼睛清晰度", String(format: "%.1f", record.eyeSharpness * 100))
            }
            metric("曝光", String(format: "%.2f", record.exposure))
            metric("高光细节", String(format: "%.1f", record.highlightDetail * 100))
            metric("暗部细节", String(format: "%.1f", record.shadowDetail * 100))
            metric("运动模糊", String(format: "%.0f%%", record.motionBlurScore * 100))
            metric("色彩偏移", String(format: "%.1f", record.colorShift * 100))
            if record.faceCount > 0 {
                metric("人脸数", "\(record.faceCount)")
            }
            if record.camera != nil || record.iso != nil {
                metric("相机", record.camera ?? "—")
                metric("ISO", record.iso.map(String.init) ?? "—")
            }
            if !record.redReasonText.isEmpty || !record.yellowReasonText.isEmpty {
                metric("标记", record.redReasonText.isEmpty ? record.yellowReasonText : record.redReasonText)
            }
        }
        .frame(minWidth: 200)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 84, alignment: .trailing)
            Text(value).frame(width: 70, alignment: .leading)
        }
        .font(.caption)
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
