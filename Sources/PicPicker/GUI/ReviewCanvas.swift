import SwiftUI

/// 一页只显示一组：照片按可用宽度自适应排布，组内很多时可上下滚动。
struct ReviewCanvas: View {
    @EnvironmentObject private var model: AppViewModel

    var body: some View {
        ZStack {
            if model.showOverview {
                OverviewGrid()
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.97)),
                        removal: .opacity.combined(with: .scale(scale: 1.02))
                    ))
            } else {
                reviewCanvas
            }
        }
        .animation(.snappy(duration: 0.26), value: model.showOverview)
    }

    private var reviewCanvas: some View {
        Group {
            if let group = model.selectedGroup {
                GeometryReader { geometry in
                    AdaptiveReviewGrid(group: group, availableSize: geometry.size)
                }
                .id(group.id)
                .transition(.asymmetric(
                    insertion: .opacity.combined(with: .scale(scale: 0.985)),
                    removal: .opacity.combined(with: .scale(scale: 1.015))
                ))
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

struct OverviewGrid: View {
    @EnvironmentObject private var model: AppViewModel
    @State private var showNLInput = false
    @State private var nlText = ""
    @State private var showSaveScheme = false
    @State private var schemeName = ""

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 240), spacing: 12)]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("筛选", selection: $model.filter.mode) {
                    ForEach(ReviewFilter.Mode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 116)

                Picker("星级", selection: $model.filter.minRating) {
                    Text("全部星级").tag(0)
                    ForEach(1...5, id: \.self) { value in
                        Text("≥ \(value) 星").tag(value)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 110)

                Picker("场景", selection: Binding(
                    get: { model.filter.scene?.rawValue ?? "" },
                    set: { value in
                        model.filter.scene = SceneKind(rawValue: value)
                    }
                )) {
                    Text("全部场景").tag("")
                    ForEach(SceneKind.allCases, id: \.rawValue) { scene in
                        Text(scene.displayName).tag(scene.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 108)

                Toggle("只看未评星", isOn: $model.filter.onlyUnrated)
                    .toggleStyle(.checkbox)
                    .font(.caption)

                // V11 复合筛选
                Picker("人脸", selection: Binding(
                    get: { model.filter.minFaceCount ?? 0 },
                    set: { model.filter.minFaceCount = $0 > 0 ? $0 : nil }
                )) {
                    Text("全部").tag(0)
                    Text("≥1 人").tag(1)
                    Text("≥3 人(合影)").tag(3)
                }
                .labelsHidden().pickerStyle(.menu).frame(width: 108)

                Toggle("主体清晰", isOn: Binding(
                    get: { (model.filter.minSubjectSharpness ?? 0) >= 0.55 },
                    set: { model.filter.minSubjectSharpness = $0 ? 0.55 : nil }
                )).toggleStyle(.checkbox).font(.caption)

                Toggle("眼睛清晰", isOn: Binding(
                    get: { (model.filter.minEyeSharpness ?? 0) >= 0.50 },
                    set: { model.filter.minEyeSharpness = $0 ? 0.50 : nil }
                )).toggleStyle(.checkbox).font(.caption)

                Toggle("各组最佳", isOn: $model.filter.onlyGroupBest)
                    .toggleStyle(.checkbox).font(.caption)

                // V11 人物集合：按 ArcFace 跨照片身份筛选，括号内是该人物照片数。
                if !model.personCollections.isEmpty {
                    Picker("人物", selection: Binding(
                        get: { model.filter.personID ?? 0 },
                        set: { model.filter.personID = $0 > 0 ? $0 : nil }
                    )) {
                        Text("全部人物").tag(0)
                        ForEach(model.personCollections, id: \.id) { person in
                            Text("人物 #\(person.id) (\(person.photoCount))").tag(person.id)
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).frame(width: 130)
                }

                Text("\(model.overviewRecords.count) 张")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                Button("全选") { model.selectAllOverview() }
                    .keyboardShortcut("a", modifiers: .command)
                Button("定位") { model.jumpToSelected() }
                    .disabled(model.selectedRecordIDs.isEmpty && model.lastSelectedRecordID == nil)

                // V11：自然语言选片 + 保存筛选方案
                Menu {
                    ForEach(model.savedFilters.keys.sorted(), id: \.self) { name in
                        Button(name) { model.applyFilterScheme(named: name) }
                    }
                    if !model.savedFilters.isEmpty { Divider() }
                    Button("保存当前筛选…") { saveScheme() }
                    ForEach(model.savedFilters.keys.sorted(), id: \.self) { name in
                        Button("删除「\(name)」", role: .destructive) { model.deleteFilterScheme(named: name) }
                    }
                } label: {
                    Label("方案", systemImage: "line.3.horizontal.decrease.circle")
                }
                .menuStyle(.borderlessButton)

                Button {
                    showNLInput.toggle()
                } label: {
                    Label("智能筛选", systemImage: "wand.and.stars")
                }
                .help("用一句自然语言筛选照片")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 9)
            .glass(cornerRadius: 0)
            Divider()

            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(model.overviewRecords, id: \.originalName) { record in
                        OverviewTile(
                            record: record,
                            isSelected: model.selectedRecordIDs.contains(ObjectIdentifier(record))
                        )
                    }
                }
                .padding(20)
            }

            if !model.selectedRecordIDs.isEmpty {
                HStack(spacing: 8) {
                    Text("已选 \(model.selectedRecordIDs.count) 张")
                        .font(.caption.weight(.medium))
                    Button("保留") { model.batchKeepSelected() }
                    Button("排除", role: .destructive) { model.batchExcludeSelected() }
                    ForEach(1...5, id: \.self) { value in
                        Button("\(value)★") { model.rateSelectedPhotos(value) }
                    }
                    Spacer()
                    Button("清除选择") { model.clearSelection() }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .glass(cornerRadius: 0)
            }
        }
        .onExitCommand { model.clearSelection() }
        .sheet(isPresented: $showNLInput) {
            VStack(spacing: 14) {
                Text("自然语言选片").font(.headline)
                TextField("例如：找出所有睁眼、表情自然的合影", text: $nlText)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 420)
                    .onSubmit { applyNL() }
                HStack {
                    Button("取消", role: .cancel) { showNLInput = false }
                    Button("应用筛选") { applyNL() }
                        .keyboardShortcut(.return, modifiers: [])
                        .disabled(nlText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let status = model.statusMessage {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .frame(minWidth: 480)
        }
        .alert("保存筛选方案", isPresented: $showSaveScheme) {
            TextField("方案名", text: $schemeName)
            Button("保存") { model.saveFilterScheme(named: schemeName); schemeName = "" }
            Button("取消", role: .cancel) {}
        } message: {
            Text("以当前筛选条件保存，之后可从「方案」菜单一键应用")
        }
    }

    private func applyNL() {
        model.applyNaturalLanguageFilter(nlText)
        nlText = ""
        showNLInput = false
    }

    private func saveScheme() {
        schemeName = model.filter.displayName()
        showSaveScheme = true
    }
}

private struct OverviewTile: View {
    @EnvironmentObject private var model: AppViewModel
    let record: ImageRecord
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 5) {
            ZStack(alignment: .topLeading) {
                ThumbnailTile(record: record)
                    .frame(height: 126)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: isSelected ? 3 : 1)
                    }
                if record.rating > 0 {
                    Text(String(repeating: "★", count: record.rating))
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                        .padding(5)
                }
            }
            Text(record.originalName)
                .font(.caption2)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if let related = record.relatedFileName {
                Label("关联 \(related)", systemImage: "link")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { value in
                    Button {
                        model.setRating(value, for: [record])
                    } label: {
                        Image(systemName: value <= record.rating ? "star.fill" : "star")
                            .font(.system(size: 9))
                            .foregroundStyle(value <= record.rating ? .yellow : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(6)
        .background(isSelected ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
        .onHover { inside in
            model.hoveredRecord = inside ? record : nil
            if inside { model.focus(record) }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            model.selectOverviewRecord(record)
            model.jumpToSelected()
        }
        .onTapGesture {
            model.selectOverviewRecord(record, modifiers: NSEvent.modifierFlags)
        }
        .contextMenu {
            Button("在审阅页定位") {
                model.selectOverviewRecord(record)
                model.jumpToSelected()
            }
            Button("用默认程序打开") { model.open(record) }
            Button("清除本组人工选择") { model.clearGroupManualSelection() }
        }
    }
}

private struct AdaptiveReviewGrid: View {
    @EnvironmentObject private var model: AppViewModel
    let group: PhotoGroup
    let availableSize: CGSize
    @State private var frozenLayout: FrozenGridLayout?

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
        let layout = frozenLayout ?? FrozenGridLayout(groupID: group.id, layout: GridLayout.make(group: group, size: availableSize))
        fixedGrid(layout)
            .onAppear {
                if frozenLayout == nil {
                    frozenLayout = layout
                }
            }
    }

    private func fixedGrid(_ layout: FrozenGridLayout) -> some View {
        let placements = layout.layout
        return GeometryReader { _ in
            if placements.isPanorama {
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: layout.gap) {
                        ForEach(placements.columns, id: \.index) { column in
                            VStack(spacing: layout.rowGap) {
                                fixedTile(column.top, layout: layout)
                                fixedTile(column.bottom, layout: layout)
                            }
                            .frame(width: layout.columnWidth, alignment: .top)
                            .id(column.index)
                        }
                    }
                    .padding(22)
                }
            } else {
                ZStack(alignment: .topLeading) {
                    ForEach(placements.slots, id: \.index) { slot in
                        fixedTile(slot, layout: layout)
                            .id(slot.index)
                            .frame(width: layout.tileWidth, height: layout.imageAreaHeight + layout.captionHeight, alignment: .top)
                            .position(
                                x: slot.centerX,
                                y: CGFloat(slot.row) * (layout.imageAreaHeight + layout.captionHeight + layout.rowGap)
                                    + (layout.imageAreaHeight + layout.captionHeight) / 2
                            )
                    }
                }
                .frame(
                    width: layout.horizontalInset * 2 + CGFloat(placements.columnsCount) * layout.tileWidth
                        + CGFloat(max(0, placements.columnsCount - 1)) * layout.gap,
                    height: CGFloat(max(1, placements.rowsCount)) * (layout.imageAreaHeight + layout.captionHeight)
                        + CGFloat(max(0, placements.rowsCount - 1)) * layout.rowGap,
                    alignment: .topLeading
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func fixedTile(_ slot: GridSlot?, layout: FrozenGridLayout) -> some View {
        if let slot {
            ReviewTile(
                record: slot.record,
                group: group,
                tileWidth: layout.tileWidth,
                maxImageHeight: layout.imageAreaHeight
            )
            .frame(width: layout.tileWidth, height: layout.imageAreaHeight + layout.captionHeight, alignment: .top)
            .clipped()
        } else {
            Color.clear
                .frame(width: layout.tileWidth, height: layout.imageAreaHeight + layout.captionHeight)
        }
    }
}

private struct FrozenGridLayout {
    let groupID: Int
    let layout: GridLayout
    let gap: CGFloat = 16
    let rowGap: CGFloat = 20

    var tileWidth: CGFloat { layout.tileWidth }
    var cellHeight: CGFloat { layout.cellHeight }
    var columnWidth: CGFloat { layout.tileWidth }
    var captionHeight: CGFloat { 58 }
    var imageAreaHeight: CGFloat { layout.cellHeight }
    var imageAreaWidth: CGFloat { layout.tileWidth }
    var horizontalInset: CGFloat { layout.horizontalInset }
    var totalHeight: CGFloat { layout.totalHeight }
    var topInset: CGFloat { layout.topInset }
    var verticalInset: CGFloat { layout.verticalInset }
}

private struct GridSlot {
    let index: Int
    let record: ImageRecord
    let column: Int
    let row: Int
    let centerX: CGFloat
}

private struct GridLayout {
    var slots: [GridSlot] = []
    var columns: [(index: Int, top: GridSlot?, bottom: GridSlot?)] = []
    var columnsCount = 1
    var tileWidth: CGFloat = 300
    var cellHeight: CGFloat = 250
    var horizontalInset: CGFloat = 0
    var topInset: CGFloat = 0
    var verticalInset: CGFloat = 0
    var totalHeight: CGFloat = 300
    var isPanorama = false
    var rowsCount = 1
    var viewport = CGSize(width: 1, height: 1)
    var aspectRatio: CGFloat = 4.0 / 3.0

    static func make(group: PhotoGroup, size: CGSize) -> GridLayout {
        let records = group.sortedRecords
        let gap: CGFloat = 16
        let contentWidth = max(1, size.width - 48)
        let contentHeight = max(1, size.height - 44)
        let maximumTileWidth: CGFloat = contentWidth - gap

        func width(columns: Int) -> CGFloat {
            min(maximumTileWidth, (contentWidth - CGFloat(max(0, columns - 1)) * gap) / CGFloat(max(1, columns)))
        }
        func height(rows: Int) -> CGFloat {
            let captions: CGFloat = 58
            let rowSpacing = CGFloat(max(0, rows - 1)) * 20
            return max(1, (contentHeight - CGFloat(rows) * captions - rowSpacing) / CGFloat(max(1, rows)))
        }

        var result = GridLayout()
        result.viewport = size
        let count = records.count
        guard count > 0 else { return result }

        if count >= 6 {
            let totalColumns = (count + 1) / 2
            let visibleColumns = max(2, min(4, Int((contentWidth + gap) / (300 + gap))))
            result.tileWidth = width(columns: min(totalColumns, visibleColumns))
            result.cellHeight = height(rows: 2)
            result.columnsCount = totalColumns
            result.isPanorama = true
            result.columns = (0..<totalColumns).map { column in
                let topIndex = column * 2
                let bottomIndex = topIndex + 1
            let topInset = CGFloat(column) * (result.tileWidth + gap)
                return (
                    column,
                    topIndex < count ? GridSlot(index: topIndex, record: records[topIndex], column: column, row: 0, centerX: topInset + result.tileWidth / 2) : nil,
                    bottomIndex < count ? GridSlot(index: bottomIndex, record: records[bottomIndex], column: column, row: 1, centerX: topInset + result.tileWidth / 2) : nil
                )
            }
            result.totalHeight = contentHeight
            return result
        }

        let rows = count <= 2 ? 1 : 2
        let columns = count == 1 ? 1 : (count >= 3 ? 2 : 2)
        result.tileWidth = width(columns: columns)
        result.cellHeight = height(rows: rows)
        result.columnsCount = columns
        result.rowsCount = rows

        let coordinates: [(Int, Int)]
        switch count {
        case 1: coordinates = [(0, 0)]
        case 2: coordinates = [(0, 0), (1, 0)]
        case 3: coordinates = [(0, 0), (0, 1), (1, 1)]
        case 4: coordinates = [(0, 0), (1, 0), (0, 1), (1, 1)]
        default: coordinates = [(1, 0), (2, 0), (0, 1), (1, 1), (2, 1)]
        }
        result.slots = coordinates.enumerated().map { index, point in
            let column = point.0
            let center: CGFloat
            if count == 3, index == 0 {
                center = result.tileWidth + gap / 2
            } else {
                center = CGFloat(column) * (result.tileWidth + gap) + result.tileWidth / 2
            }
            return GridSlot(index: index, record: records[index], column: column, row: point.1, centerX: center)
        }
        return result
    }
}

/// 单张照片：图 + 文件名 + 建议状态；红/黄标只用框线表示。
struct ReviewTile: View {
    @EnvironmentObject private var model: AppViewModel
    let record: ImageRecord
    let group: PhotoGroup
    let tileWidth: CGFloat
    let maxImageHeight: CGFloat
    var captionHeight: CGFloat = 58

    @State private var isHovering = false
    @State private var imageAspectRatio: CGFloat = 4.0 / 3.0

    private var isWinner: Bool { group.id != 0 && (record === group.winner || record.isUserWinner) }
    private var isExcluded: Bool { record.isUserExcluded }
    private var isDissolved: Bool { model.isPhotoDissolved(record) }
    private var thumbnailWidth: CGFloat { min(tileWidth, maxImageHeight * imageAspectRatio) }
    private var thumbnailHeight: CGFloat { min(maxImageHeight, thumbnailWidth / max(0.01, imageAspectRatio)) }
    private var status: TileStatus { TileStatus(record: record, isWinner: isWinner, isExcluded: isExcluded) }

    var body: some View {
        VStack(alignment: .center, spacing: 0) {
            ZStack {
                Rectangle().fill(Color(nsColor: .quaternaryLabelColor).opacity(0.22))
                ThumbnailView(
                    record: record,
                    side: nil,
                    aspectRatio: nil,
                    fitWithinFrame: true,
                    targetPixel: previewPixelSize
                ) { ratio in
                    imageAspectRatio = ratio
                }
                .opacity(isExcluded ? (isDissolved ? 0 : 0.28) : 1)
                .saturation(isExcluded ? 0.05 : 1)
                .blur(radius: isExcluded ? (isDissolved ? 8 : 2) : 0)
                .scaleEffect(isExcluded ? (isDissolved ? 0.84 : 0.98) : 1)
                .animation(.easeInOut(duration: 0.42), value: isExcluded)
                .animation(.easeInOut(duration: 0.52), value: isDissolved)
            }
            .frame(width: thumbnailWidth, height: thumbnailHeight)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            // V12：算法关注区域直接画在照片上——绿框主体/人脸、黄框建议裁切。
            // 只在悬停时显示，跟着当前照片走，不用再点按钮弹缩略图。
            .overlay {
                if isHovering {
                    AlgorithmRegionOverlay(record: record)
                }
            }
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
                        .fill(.black.opacity(isDissolved ? 0 : 0.45))
                        .animation(.easeInOut(duration: 0.52), value: isDissolved)
                    Label("已排除", systemImage: "xmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .opacity(isDissolved ? 0 : 1)
                        .animation(.easeInOut(duration: 0.52), value: isDissolved)
                }
            }
            .overlay(alignment: .topTrailing) {
                if record.rating > 0 {
                    Text(String(repeating: "★", count: record.rating))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.yellow)
                        .shadow(color: .black.opacity(0.8), radius: 2)
                        .padding(6)
                        .accessibilityLabel("\(record.rating) 星")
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
                if inside { model.focus(record) }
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
            .frame(height: captionHeight - 8, alignment: .top)
            .clipped()
        }
        .frame(height: maxImageHeight + captionHeight, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            model.preview(record)
        }
        .onTapGesture {
            model.focus(record)
        }
        .contextMenu {
            Button(group.id == 0 || group.isReviewBatch ? "保留这张" : "设为最佳") {
                if group.id == 0 || group.isReviewBatch || record.isExcludedFromPicking || record.hasYellowFlag { model.keep(record) }
                else { model.setWinner(record) }
            }
            .disabled((group.id == 0 || group.isReviewBatch || record.isExcludedFromPicking || record.hasYellowFlag) ? record.isUserKept : (record === group.winner || record.isUserWinner))
            Button(isExcluded ? "恢复到选片" : "排除这张") {
                model.setExcluded(record, excluded: !isExcluded)
            }
            Divider()
            Button("用默认程序打开") { model.open(record) }
        }
        .transition(.asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.97)),
            removal: .modifier(
                active: DissolveRemovalModifier(opacity: 0, saturation: 0.05, blur: 8, scale: 0.82),
                identity: DissolveRemovalModifier(opacity: 1, saturation: 1, blur: 0, scale: 1)
            )
        ))
    }

    private var tileScale: CGFloat {
        min(1, max(0.6, (thumbnailHeight + 24) / 300))
    }

    /// Retina 下按图格可用点数 ×2 请求；用图格尺寸而不是照片比例，
    /// 避免横竖比回填后目标尺寸变化、同一张图解码两次。
    private var previewPixelSize: Int {
        let points = max(tileWidth, maxImageHeight)
        // 下限 2400：低于这个值时 ImageIO 可能只返回相机的小预览，
        // 放大到整格会明显发虚。
        let raw = Int(min(4096, max(2400, points * 2)))
        // 量化到 400 px 档位，避免宽高比回填后反复触发重新解码。
        return ((raw + 399) / 400) * 400
    }
}

private struct DissolveRemovalModifier: ViewModifier {
    let opacity: Double
    let saturation: Double
    let blur: CGFloat
    let scale: CGFloat

    func body(content: Content) -> some View {
        content
            .opacity(opacity)
            .saturation(saturation)
            .blur(radius: blur)
            .scaleEffect(scale)
    }
}

struct HoverActions: View {
    @EnvironmentObject private var model: AppViewModel
    let record: ImageRecord
    let group: PhotoGroup

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if group.id == 0 || group.isReviewBatch || record.isExcludedFromPicking || record.hasYellowFlag { model.keep(record) }
                else { model.setWinner(record) }
            } label: {
                Label(group.id == 0 || group.isReviewBatch || record.isExcludedFromPicking || record.hasYellowFlag ? "保留" : "最佳", systemImage: "checkmark.circle.fill")
            }
            .disabled((group.id == 0 || group.isReviewBatch || record.isExcludedFromPicking || record.hasYellowFlag) ? record.isUserKept : (record === group.winner || record.isUserWinner))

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
        .glass(cornerRadius: 999)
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

/// 算法关注区域覆盖层：直接画在审阅图格的照片上。
/// 绿框 = 主体/人脸（算法判定的主体区域），黄框 = 建议裁切。
///
/// 坐标换算必须与照片的实际显示方式一致：图格用 `scaledToFill` 铺满
/// `thumbnailWidth × thumbnailHeight`，照片按 cover 方式裁切，因此归一化坐标
/// 要按 cover 的可见区间换算，并且框必须夹在可见区域内，不能溢出图格。
struct AlgorithmRegionOverlay: View {
    let record: ImageRecord

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let visible = coverVisibleRegion(aspect: record.aspectRatio, in: size)
            ZStack {
                if let subject = record.primaryFaceRect ?? record.salientRect {
                    let width = subject.width * visible.width
                    let height = subject.height * visible.height
                    let x = visible.minX + subject.x * visible.width + width / 2
                    // Vision 约定左下原点；SwiftUI 顶边原点需要翻转。
                    let y = visible.minY + (1 - subject.y - subject.height) * visible.height + height / 2
                    let box = CGRect(
                        x: max(visible.minX, min(x - width / 2, visible.maxX - width)),
                        y: max(visible.minY, min(y - height / 2, visible.maxY - height)),
                        width: min(width, visible.width),
                        height: min(height, visible.height)
                    )
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(.green, lineWidth: 2)
                        .frame(width: box.width, height: box.height)
                        .position(x: box.midX, y: box.midY)
                    Text("主体")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.green, in: Capsule())
                        .position(
                            x: min(max(visible.minX + 18, box.minX + 18), visible.maxX - 18),
                            y: max(visible.minY + 9, box.minY - 6)
                        )
                }
                if let rect = record.composition?.crops.first?.rect {
                    let width = rect.width * visible.width
                    let height = rect.height * visible.height
                    let x = visible.minX + (rect.x + rect.width / 2) * visible.width
                    let y = visible.minY + (1 - rect.y - rect.height / 2) * visible.height
                    let box = CGRect(
                        x: max(visible.minX, min(x - width / 2, visible.maxX - width)),
                        y: max(visible.minY, min(y - height / 2, visible.maxY - height)),
                        width: min(width, visible.width),
                        height: min(height, visible.height)
                    )
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(
                            .yellow,
                            style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                        )
                        .frame(width: box.width, height: box.height)
                        .position(x: box.midX, y: box.midY)
                }
            }
            // 框只允许出现在照片可见区域内。
            .clipShape(Rectangle())
        }
        .allowsHitTesting(false)
    }

    /// scaledToFill 的可见区间：照片按 cover 铺满容器时被裁掉的部分。
    private func coverVisibleRegion(aspect: Double, in size: CGSize) -> CGRect {
        let container = max(0.01, aspect)
        let viewAspect = size.width / max(1, size.height)
        if viewAspect > container {
            // 容器更宽：左右被裁，照片高度铺满。
            let visibleWidth = size.height * container
            return CGRect(
                x: (size.width - visibleWidth) / 2,
                y: 0,
                width: visibleWidth,
                height: size.height
            )
        } else {
            // 容器更高：上下被裁，照片宽度铺满。
            let visibleHeight = size.width / container
            return CGRect(
                x: 0,
                y: (size.height - visibleHeight) / 2,
                width: size.width,
                height: visibleHeight
            )
        }
    }
}
