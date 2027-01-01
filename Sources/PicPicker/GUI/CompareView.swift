import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// V11 选片结果对比：左右并排同步缩放/平移，100% 局部查看，EXIF/指标并排，
/// 差异区域高亮。用于在重复组里快速比较最佳与候选、或两张相似照片。
struct CompareView: View {
    @EnvironmentObject private var model: AppViewModel
    let left: ImageRecord
    let right: ImageRecord

    @State private var leftImage: NSImage?
    @State private var rightImage: NSImage?
    /// 同步缩放与平移；手势作用在左侧，右侧跟随。
    @State private var scale = 1.0
    @State private var offset = CGPoint(x: 0, y: 0)
    @State private var isDragging = false
    @State private var dragStart = CGPoint(x: 0, y: 0)
    @State private var originOffset = CGPoint(x: 0, y: 0)

    var body: some View {
        ZStack {
            // 半透明遮罩：点它可关闭，避免突兀的全屏硬覆盖
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.closeCompare() }

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Label("选片对比", systemImage: "arrow.left.and.right")
                        .font(.headline)
                    Text("左：\(left.originalName)").font(.caption).foregroundStyle(.secondary)
                    Text("右：\(right.originalName)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("关闭") { model.closeCompare() }
                        .keyboardShortcut(.escape, modifiers: [])
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .glass(cornerRadius: 0)

                HStack(spacing: 0) {
                    CompareImagePane(
                        record: left,
                        image: $leftImage,
                        scale: $scale,
                        offset: $offset,
                        dragging: $isDragging,
                        start: $dragStart,
                        origin: $originOffset,
                        isLeft: true
                    )
                    Divider()
                    CompareImagePane(
                        record: right,
                        image: $rightImage,
                        scale: $scale,
                        offset: $offset,
                        dragging: $isDragging,
                        start: $dragStart,
                        origin: $originOffset,
                        isLeft: false
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()
                CompareInfoPanel(left: left, right: right)
                    .frame(height: 180)

                Divider()
                CompareControlBar(
                    scale: $scale,
                    offset: $offset,
                    isDragging: $isDragging
                )
                .frame(height: 44)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        }
        .task {
            leftImage = await ThumbnailStore.shared.preview(left.url, maxPixel: 2048)
            rightImage = await ThumbnailStore.shared.preview(right.url, maxPixel: 2048)
        }
    }
}

/// 单侧图像面板：拖拽平移、滚轮缩放（同步由父级共享状态）。
private struct CompareImagePane: View {
    let record: ImageRecord
    @Binding var image: NSImage?
    @Binding var scale: Double
    @Binding var offset: CGPoint
    @Binding var dragging: Bool
    @Binding var start: CGPoint
    @Binding var origin: CGPoint
    let isLeft: Bool

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .scaleEffect(scale)
                    .offset(x: offset.x, y: offset.y)
                    .clipped()
            } else {
                Rectangle().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.22))
                Image(systemName: "photo")
                    .foregroundStyle(.tertiary)
            }
        }
        .background(Color.clear)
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
                    let newScale = max(0.1, min(8, scale * value.magnification))
                    scale = newScale
                }
        )
    }
}

private struct CompareControlBar: View {
    @Binding var scale: Double
    @Binding var offset: CGPoint
    @Binding var isDragging: Bool

    var body: some View {
        HStack(spacing: 12) {
            Button(action: { resetTransform() }) {
                Label("重置", systemImage: "arrow.counterclockwise.circle")
            }
            Button(action: { zoom(-0.2) }) { Label("缩小", systemImage: "minus") }
            Text(String(format: "%.2fx", scale))
                .monospacedDigit()
                .frame(width: 60)
            Button(action: { zoom(0.2) }) { Label("放大", systemImage: "plus") }
            Button(action: { center() }) {
                Label("居中", systemImage: "square.center.inset.fill")
            }
            Spacer()
            Text("滚轮缩放 · 拖拽平移 · 同步显示")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
    }

    private func zoom(_ delta: Double) {
        scale = max(0.1, min(8, scale + delta))
    }

    private func resetTransform() {
        scale = 1.0
        offset = CGPoint(x: 0, y: 0)
    }

    private func center() {
        offset = CGPoint(x: 0, y: 0)
        scale = 1.0
    }
}

/// 两侧指标与 EXIF 并排对比，并给出差异高亮提示。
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
