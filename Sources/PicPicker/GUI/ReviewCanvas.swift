import SwiftUI

/// 一页只显示一组：照片按可用宽度自适应排布，组内很多时可上下滚动。
struct ReviewCanvas: View {
    @EnvironmentObject private var model: AppViewModel

    var body: some View {
        Group {
            if let group = model.selectedGroup {
                GeometryReader { geometry in
                    AdaptiveReviewGrid(group: group, availableSize: geometry.size)
                }
            } else {
                ContentUnavailableView(
                    "没有重复组",
                    systemImage: "photo.on.rectangle.angled",
                    description: Text("所有照片都通过了像素复核，没有需要合并的重复照片。\n仍可执行整理：红标与虚焦会照常处理。")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { inside in
            if !inside { model.hoveredRecord = nil }
        }
    }
}

private struct AdaptiveReviewGrid: View {
    let group: PhotoGroup
    let availableSize: CGSize

    private let gap: CGFloat = 16
    private let maximumTileWidth: CGFloat = 920

    private var records: [ImageRecord] { group.sortedRecords }
    private var contentWidth: CGFloat { max(1, availableSize.width - 48) }
    private var contentHeight: CGFloat { max(1, availableSize.height - 44) }

    private func width(for columns: Int) -> CGFloat {
        min(maximumTileWidth, (contentWidth - CGFloat(max(0, columns - 1)) * gap) / CGFloat(max(1, columns)))
    }

    private func imageHeight(rows: Int) -> CGFloat {
        let captions: CGFloat = 50
        let rowSpacing = CGFloat(max(0, rows - 1)) * 20
        return max(1, (contentHeight - CGFloat(rows) * captions - rowSpacing) / CGFloat(max(1, rows)))
    }

    @ViewBuilder
    private func tile(_ index: Int, width: CGFloat, height: CGFloat) -> some View {
        if records.indices.contains(index) {
            ReviewTile(record: records[index], group: group, tileWidth: width, maxImageHeight: height)
                .frame(width: width)
        }
    }

    private var smallGroupLayout: some View {
        let count = records.count
        let rows = count <= 2 ? 1 : 2
        let columns = count == 1 ? 1 : (count == 3 ? 2 : (count == 4 ? 2 : (count == 5 ? 3 : 2)))
        let cellWidth = width(for: columns)
        let cellHeight = imageHeight(rows: rows)

        return VStack(spacing: 20) {
            if count == 3 {
                HStack { Spacer(minLength: 0); tile(0, width: cellWidth, height: cellHeight); Spacer(minLength: 0) }
                HStack(spacing: gap) {
                    tile(1, width: cellWidth, height: cellHeight)
                    tile(2, width: cellWidth, height: cellHeight)
                }
            } else if count == 5 {
                HStack(spacing: gap) {
                    Spacer(minLength: 0)
                    tile(0, width: cellWidth, height: cellHeight)
                    tile(1, width: cellWidth, height: cellHeight)
                    Spacer(minLength: 0)
                }
                HStack(spacing: gap) {
                    tile(2, width: cellWidth, height: cellHeight)
                    tile(3, width: cellWidth, height: cellHeight)
                    tile(4, width: cellWidth, height: cellHeight)
                }
            } else {
                let visibleColumns = count == 1 ? 1 : 2
                let actualWidth = width(for: visibleColumns)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(actualWidth), spacing: gap), count: visibleColumns), spacing: 20) {
                    ForEach(records, id: \.originalName) { record in
                        ReviewTile(record: record, group: group, tileWidth: actualWidth, maxImageHeight: cellHeight)
                            .frame(width: actualWidth)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(22)
    }

    private var twoRowLayout: some View {
        let totalColumns = (records.count + 1) / 2
        let visibleColumns = max(2, min(4, Int((contentWidth + gap) / (300 + gap))))
        let cellWidth = width(for: min(totalColumns, visibleColumns))
        let cellHeight = imageHeight(rows: 2)
        let rowSlotHeight = cellHeight + 50

        return GeometryReader { viewport in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: gap) {
                    ForEach(0..<totalColumns, id: \.self) { column in
                        VStack(spacing: 20) {
                            tile(column * 2, width: cellWidth, height: cellHeight)
                                .frame(height: rowSlotHeight)
                            if column * 2 + 1 < records.count {
                                tile(column * 2 + 1, width: cellWidth, height: cellHeight)
                                    .frame(height: rowSlotHeight)
                            } else {
                                Color.clear.frame(width: cellWidth, height: rowSlotHeight)
                            }
                        }
                        .frame(width: cellWidth)
                    }
                }
                .padding(22)
            }
            .frame(height: viewport.size.height, alignment: .top)
        }
        .scrollIndicators(.visible)
    }

    var body: some View {
        if records.count < 6 {
            smallGroupLayout
        } else {
            twoRowLayout
        }
    }
}

/// 单张照片：图 + 文件名 + 建议状态；红/黄标只用框线表示。
struct ReviewTile: View {
    @EnvironmentObject private var model: AppViewModel
    let record: ImageRecord
    let group: PhotoGroup
    let tileWidth: CGFloat
    let maxImageHeight: CGFloat

    @State private var isHovering = false
    @State private var imageAspectRatio: CGFloat = 4.0 / 3.0

    private var isWinner: Bool { group.id != 0 && record === group.winner }
    private var isExcluded: Bool { record.isUserExcluded }
    private var thumbnailWidth: CGFloat { min(tileWidth, maxImageHeight * imageAspectRatio) }
    private var thumbnailHeight: CGFloat { min(maxImageHeight, thumbnailWidth / max(0.01, imageAspectRatio)) }
    private var status: TileStatus { TileStatus(record: record, isWinner: isWinner, isExcluded: isExcluded) }

    var body: some View {
        VStack(alignment: .center, spacing: 0) {
            ZStack {
                Rectangle().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.22))
                ThumbnailView(record: record, side: nil, aspectRatio: nil, fitWithinFrame: true) { ratio in
                    imageAspectRatio = ratio
                }
            }
            .frame(width: thumbnailWidth, height: thumbnailHeight)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        status.outlineColor,
                        style: StrokeStyle(lineWidth: status.outlineWidth, dash: status.outlineDash)
                    )
            }
            .overlay(alignment: .topLeading) {
                if isWinner || record.isUserKept {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(.green))
                        .padding(8)
                }
            }
            .overlay {
                if isExcluded {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.black.opacity(0.45))
                    Label("已排除", systemImage: "xmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                }
            }
            .overlay(alignment: .bottom) {
                if isHovering {
                    HoverActions(record: record, group: group)
                        .padding(8)
                        .transition(.opacity)
                }
            }
            .shadow(color: .black.opacity(isHovering ? 0.18 : 0), radius: 10, y: 4)
            .scaleEffect(isHovering ? 1.008 : 1)
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .onHover { inside in
                isHovering = inside
                model.hoveredRecord = inside ? record : nil
            }
            .frame(maxWidth: .infinity)

            VStack(alignment: .center, spacing: 3) {
                Text(record.originalName)
                    .font(.system(size: min(15, max(9, 15 * tileScale)), weight: isWinner || record.isUserKept ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.12)
                    .allowsTightening(true)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)

                Text(status.caption)
                    .font(.system(size: min(12, max(8, 12 * tileScale))))
                    .foregroundStyle(status.captionColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.12)
                    .allowsTightening(true)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(.top, 8)
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button(group.id == 0 ? "保留这张" : "设为最佳") {
                if group.id == 0 || record.isExcludedFromPicking || record.hasYellowFlag { model.keep(record) }
                else { model.setWinner(record) }
            }
            .disabled((group.id == 0 || record.isExcludedFromPicking || record.hasYellowFlag) ? record.isUserKept : isWinner)
            Button(isExcluded ? "恢复到选片" : "排除这张") {
                model.setExcluded(record, excluded: !isExcluded)
            }
            Divider()
            Button("用默认程序打开") { model.open(record) }
        }
    }

    private var tileScale: CGFloat {
        min(1, max(0.6, (thumbnailHeight + 24) / 300))
    }
}

struct HoverActions: View {
    @EnvironmentObject private var model: AppViewModel
    let record: ImageRecord
    let group: PhotoGroup

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if group.id == 0 || record.isExcludedFromPicking || record.hasYellowFlag { model.keep(record) }
                else { model.setWinner(record) }
            } label: {
                Label(group.id == 0 || record.isExcludedFromPicking || record.hasYellowFlag ? "保留" : "最佳", systemImage: "checkmark.circle.fill")
            }
            .disabled((group.id == 0 || record.isExcludedFromPicking || record.hasYellowFlag) ? record.isUserKept : record === group.winner)

            Button {
                model.setExcluded(record, excluded: !record.isUserExcluded)
            } label: {
                Label(record.isUserExcluded ? "恢复" : "排除", systemImage: record.isUserExcluded ? "arrow.uturn.left" : "xmark.circle")
            }
        }
        .font(.caption)
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .padding(6)
        .background(.ultraThinMaterial, in: Capsule())
    }
}

struct TileStatus {
    let caption: String
    let captionColor: Color
    let outlineColor: Color
    let outlineWidth: CGFloat
    let outlineDash: [CGFloat]

    init(record: ImageRecord, isWinner: Bool, isExcluded: Bool) {
        let red = !record.redReasons.isEmpty || record.isDeadWhite || record.isDeadBlack
        let yellow = record.hasYellowFlag

        if isExcluded {
            caption = "已排除"
            captionColor = .secondary
            outlineColor = .gray
            outlineWidth = 1.5
            outlineDash = [5, 4]
        } else if record.isUserKept {
            caption = "手动保留"
            captionColor = .green
            outlineColor = .green.opacity(0.9)
            outlineWidth = 2.5
            outlineDash = []
        } else if red {
            caption = record.redReasonText.isEmpty ? "红标" : record.redReasonText
            captionColor = .red
            outlineColor = .red
            outlineWidth = 2.5
            outlineDash = []
        } else if yellow {
            caption = record.yellowReasonText
            captionColor = .orange
            outlineColor = .orange
            outlineWidth = 2.5
            outlineDash = []
        } else if isWinner {
            caption = "建议保留 · 组内最佳"
            captionColor = .green
            outlineColor = .green.opacity(0.9)
            outlineWidth = 2.5
            outlineDash = []
        } else {
            caption = "建议移除 · 组内重复"
            captionColor = .secondary
            outlineColor = .secondary.opacity(0.35)
            outlineWidth = 1
            outlineDash = []
        }
    }
}
