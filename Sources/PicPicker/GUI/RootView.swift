import AppKit
import QuickLookUI
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppViewModel

    var body: some View {
        Group {
            if model.folder == nil, model.snapshot.stage == .menu {
                WelcomeView()
            } else {
                ReviewView()
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    model.chooseFolder()
                } label: {
                    Label("打开", systemImage: "folder.badge.plus")
                }
                .help("选择要整理的照片文件夹")

                Button {
                    model.restart()
                } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                }
                .help("重新分析当前文件夹")
                .disabled(model.folder == nil || isBusy)

                if model.snapshot.stage == .reviewing || model.snapshot.stage == .finished {
                    ThresholdControl()
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.toggleOverview()
                } label: {
                    Label("总览", systemImage: "square.grid.3x3")
                }
                .disabled(model.snapshot.stage != .reviewing && model.snapshot.stage != .finished)
                .help("所有照片与筛选")

                Button {
                    model.startPreferenceComparison()
                } label: {
                    Label("二选一", systemImage: "rectangle.split.2x1")
                }
                .disabled(model.snapshot.stage != .reviewing && model.snapshot.stage != .finished)
                .help("比较两张照片，让 PicPicker 学习你的审美（L，连续学习直到整批完成）")

                Button {
                    model.showStatistics.toggle()
                } label: {
                    Label("统计", systemImage: "chart.bar.xaxis")
                }
                .disabled(model.snapshot.stage != .reviewing && model.snapshot.stage != .finished)
                .help("项目统计与器材分析")

                Menu {
                    Button("导出 XMP sidecar") { model.exportXMP() }
                    Button("导出选片清单 CSV") { model.exportSelectionList() }
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .disabled(model.snapshot.stage != .reviewing && model.snapshot.stage != .finished)

                if isBusy {
                    Button {
                        model.cancel()
                    } label: {
                        Label("取消", systemImage: "xmark.circle")
                    }
                    .help("停止当前分析")
                }

                Button {
                    model.preview()
                } label: {
                    Label("试运行", systemImage: "doc.text.magnifyingglass")
                }
                .disabled(model.snapshot.stage != .reviewing || model.isTrashing)
                .help("只生成计划，不修改任何文件")

                Button {
                    model.showApplyConfirmation = true
                } label: {
                    Label("Approval", systemImage: "checkmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.green.opacity(canApply ? 1 : 0.38)))
                }
                .buttonStyle(.plain)
                .disabled(!canApply)
                .keyboardShortcut(.return, modifiers: [.command])
                .help("清理未保留的红/黄标照片与重复组内非最佳照片")
            }
        }
        .confirmationDialog(
            "确认移入废纸篓？",
            isPresented: $model.showApplyConfirmation,
            titleVisibility: .visible
        ) {
            Button("确认移入废纸篓（\(model.unapprovedPhotoCount) 张）", role: .destructive) {
                model.trashUnapprovedPhotos()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(trashSummary)
        }
        .alert("废纸篓操作", isPresented: Binding(
            get: { model.trashResultMessage != nil },
            set: { if !$0 { model.trashResultMessage = nil } }
        )) {
            Button("好") { model.trashResultMessage = nil }
        } message: {
            Text(model.trashResultMessage ?? "")
        }
        .sheet(isPresented: $model.showStatistics) {
            StatisticsView()
                .environmentObject(model)
        }
        .sheet(isPresented: Binding(
            get: { model.preferencePair != nil },
            set: { if !$0 { model.dismissPreferenceComparison() } }
        )) {
            PreferenceComparisonView()
                .environmentObject(model)
        }
        .overlay(alignment: .bottom) {
            if let banner = model.statusBanner {
                Text(banner)
                    .font(.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 16)
                    .task {
                        try? await Task.sleep(nanoseconds: 3_500_000_000)
                        if model.statusBanner == banner { model.statusBanner = nil }
                    }
            }
        }
    }

    private var isBusy: Bool {
        switch model.snapshot.stage {
        case .scanning, .analyzing, .grouping, .applying: return true
        default: return false
        }
    }

    private var canApply: Bool {
        model.snapshot.stage == .reviewing && model.unapprovedPhotoCount > 0 && !model.isTrashing
    }

    private var trashSummary: String {
        "将把未手动保留的红/黄标照片，以及重复组内非最佳照片移入 macOS 废纸篓。无重复且未标记的照片会保留。此操作不写入 Finder 标签，也不执行重命名。"
    }
}

struct WelcomeView: View {
    @EnvironmentObject private var model: AppViewModel
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 18) {
                Image(systemName: "photo.stack")
                    .font(.system(size: 54, weight: .light))
                    .foregroundStyle(.tint)

                Text(AppVersion.displayName)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))

                Text("本地识别重复与连拍，挑出每组最佳照片，按组重命名并打 Finder 标签")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button {
                    model.chooseFolder()
                } label: {
                    Label("选择照片文件夹", systemImage: "folder")
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)

                if !model.recentProjects.isEmpty {
                    VStack(spacing: 4) {
                        Text("最近项目")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(model.recentProjects, id: \.folder) { project in
                            Button {
                                model.open(folder: URL(fileURLWithPath: project.folder, isDirectory: true))
                            } label: {
                                HStack {
                                    Image(systemName: "clock.arrow.circlepath")
                                    Text(URL(fileURLWithPath: project.folder).lastPathComponent)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(project.analyzedCount) 张")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 280)
                            }
                            .buttonStyle(.link)
                        }
                    }
                }

                Text("也可以把文件夹拖到这里")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(44)
            .frame(maxWidth: 620)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(
                                isTargeted ? Color.accentColor : Color.clear,
                                style: StrokeStyle(lineWidth: 2, dash: [7, 5])
                            )
                    )
            )
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { return false }
                model.open(folder: url)
                return true
            } isTargeted: { isTargeted = $0 }

            Spacer()

            Text("所有推理在本机完成，照片不会上传")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ReviewView: View {
    @EnvironmentObject private var model: AppViewModel
    @State private var keyboardMonitor: Any?
    @State private var magnifyMonitor: Any?
    @State private var magnifyAccumulator: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            StageBanner()

            if model.snapshot.stage == .reviewing || model.snapshot.stage == .finished || isFailed {
                HStack(spacing: 0) {
                    ReviewCanvas()
                        .frame(minWidth: 560, maxWidth: .infinity)
                    if model.showInspector {
                        Divider()
                        InspectorPanel()
                            .frame(width: 292)
                            .transition(.move(edge: .trailing))
                    }
                }
            } else {
                AnalysisProgressCard(
                    stage: model.snapshot.stage,
                    note: model.snapshot.progressNote,
                    fraction: progressFraction,
                    detail: progressLabel,
                    visionFallback: model.snapshot.visionFallback
                )
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let report = model.snapshot.applyReport, model.snapshot.stage == .finished {
                ApplyReportBar(report: report)
            }
        }
        .onAppear(perform: installKeyboardMonitor)
        .onDisappear(perform: removeEventMonitors)
    }

    private func installKeyboardMonitor() {
        guard keyboardMonitor == nil else { return }
        keyboardMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak model] event in
            guard let model,
                  model.snapshot.stage == .reviewing || model.snapshot.stage == .finished else { return event }
            if event.modifierFlags.contains(.command),
               event.charactersIgnoringModifiers?.lowercased() == "z",
               !(event.window is QLPreviewPanel) {
                model.undoLastPhotoExclusion()
                return nil
            }
            if event.modifierFlags.contains(.command),
               event.charactersIgnoringModifiers?.lowercased() == "a",
               !(event.window is QLPreviewPanel) {
                if model.showOverview {
                    model.selectAllOverview()
                }
                return nil
            }
            guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  !(event.window is QLPreviewPanel) else { return event }

            // 菜单里的 VLM 地址/模型名输入框获得焦点时，字母键必须交给文本框。
            if let responder = event.window?.firstResponder,
               responder is NSTextView || responder is NSTextField {
                return event
            }

            switch event.keyCode {
            case 123:
                guard !model.showOverview else { return event }
                model.selectAdjacentGroup(-1)
                return nil
            case 124:
                guard !model.showOverview else { return event }
                model.selectAdjacentGroup(1)
                return nil
            case 49:
                guard let record = model.keyboardTargetRecord else { return event }
                model.preview(record)
                return nil
            default:
                break
            }

            guard let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
            if key == "g" {
                model.toggleOverview()
                return nil
            }
            if key == "l" {
                model.startPreferenceComparison()
                return nil
            }
            if key == "a" {
                guard !model.showOverview, let group = model.selectedGroup else { return event }
                let best: ImageRecord = group.recommendedWinner ?? group.winner
                model.setWinner(best)
                return nil
            }
            guard !model.showOverview, let record = model.keyboardTargetRecord else { return event }
            if key == "p" {
                let additive = event.modifierFlags.contains(.shift)
                if model.selectedGroup?.id == 0 || model.selectedGroup?.isReviewBatch == true
                    || record.isExcludedFromPicking || record.hasYellowFlag {
                    model.keep(record, additive: additive)
                } else {
                    model.setWinner(record, additive: additive)
                }
                return nil
            }
            if key == "x" {
                if record.isUserExcluded {
                    model.setExcluded(record, excluded: false)
                } else {
                    if model.selectedRecordIDs.count > 1,
                       model.selectedRecordIDs.contains(ObjectIdentifier(record)) {
                        model.batchExcludeSelected()
                    } else {
                        model.excludeAndAdvance(record)
                    }
                }
                return nil
            }
            if let rating = Int(key), (0...5).contains(rating) {
                model.rateKeyboardTarget(rating)
                return nil
            }
            if key == "n" {
                model.focusNextUnprocessed()
                return nil
            }
            return event
        }

        magnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak model] event in
            guard let model,
                  model.snapshot.stage == .reviewing || model.snapshot.stage == .finished,
                  !(event.window is QLPreviewPanel) else { return event }
            switch event.phase {
            case .began:
                magnifyAccumulator = 0
            default:
                break
            }
            magnifyAccumulator += event.magnification
            if !model.showOverview, magnifyAccumulator < -0.12 {
                model.toggleOverview()
                magnifyAccumulator = 0
            } else if model.showOverview, magnifyAccumulator > 0.12 {
                model.exitOverview()
                magnifyAccumulator = 0
            }
            if event.phase == .ended || event.phase == .cancelled {
                magnifyAccumulator = 0
            }
            return event
        }
    }

    private func removeEventMonitors() {
        if let keyboardMonitor { NSEvent.removeMonitor(keyboardMonitor) }
        keyboardMonitor = nil
        if let magnifyMonitor { NSEvent.removeMonitor(magnifyMonitor) }
        magnifyMonitor = nil
    }

    private var isFailed: Bool {
        if case .failed = model.snapshot.stage { return true }
        return false
    }

    private var progressFraction: Double {
        let snapshot = model.snapshot
        guard snapshot.total > 0 else { return 0 }
        return min(1, Double(snapshot.completed) / Double(snapshot.total))
    }

    private var progressLabel: String {
        let snapshot = model.snapshot
        if snapshot.total > 0 {
            return "\(snapshot.completed)/\(snapshot.total)  \(snapshot.currentName)"
        }
        return snapshot.currentName
    }
}

private struct AnalysisProgressCard: View {
    let stage: Stage
    let note: String
    let fraction: Double
    let detail: String
    let visionFallback: Bool

    @State private var sweep = false
    @State private var glow = false

    private var stageIndex: Int {
        switch stage {
        case .scanning: 0
        case .analyzing: 1
        case .grouping: 2
        default: 1
        }
    }

    private var title: String {
        switch stage {
        case .scanning: "正在整理照片"
        case .analyzing: "正在检查画面"
        case .grouping: "正在比较相似度"
        case .applying: "正在整理文件"
        default: "正在处理"
        }
    }

    private var symbol: String {
        switch stage {
        case .scanning: "folder.badge.magnifyingglass"
        case .analyzing: "viewfinder"
        case .grouping: "square.stack.3d.up"
        case .applying: "arrow.trash"
        default: "sparkles"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 18) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.accentColor.opacity(glow ? 0.2 : 0.1))
                        .frame(width: 68, height: 68)
                        .scaleEffect(glow ? 1 : 0.92)
                    Image(systemName: symbol)
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(Color.accentColor.gradient)
                        .symbolEffect(.pulse, options: .repeating)
                }
                .animation(.easeInOut(duration: 1.25).repeatForever(autoreverses: true), value: glow)

                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.title2.weight(.semibold))
                    Text(note.isEmpty ? "正在准备…" : note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 0) {
                phase("扫描", index: 0)
                phaseConnector(active: stageIndex >= 1)
                phase("识别", index: 1)
                phaseConnector(active: stageIndex >= 2)
                phase("分组", index: 2)
            }

            VStack(spacing: 10) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.08))
                        if fraction > 0 {
                            Capsule()
                                .fill(LinearGradient(colors: [.accentColor.opacity(0.65), .accentColor], startPoint: .leading, endPoint: .trailing))
                                .frame(width: max(10, geometry.size.width * fraction))
                                .animation(.easeInOut(duration: 0.35), value: fraction)
                        } else {
                            Capsule()
                                .fill(LinearGradient(colors: [.accentColor.opacity(0), .accentColor, .accentColor.opacity(0)], startPoint: .leading, endPoint: .trailing))
                                .frame(width: 110)
                                .offset(x: sweep ? geometry.size.width : -110)
                                .animation(.linear(duration: 1.6).repeatForever(autoreverses: false), value: sweep)
                        }
                    }
                }
                .frame(height: 7)
                .clipShape(Capsule())

                HStack {
                    Text(detail.isEmpty ? "请稍候" : detail)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 12)
                    if visionFallback {
                        Text("Vision 模式")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                    }
                    if fraction > 0 {
                        Text("\(Int(fraction * 100))%")
                            .monospacedDigit()
                            .foregroundStyle(.primary)
                    } else {
                        Text("处理中")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
            }
        }
        .padding(28)
        .frame(maxWidth: 580)
        .background {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.regularMaterial)
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                }
        }
        .shadow(color: .black.opacity(0.12), radius: 28, y: 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            sweep = true
            glow = true
        }
    }

    private func phase(_ title: String, index: Int) -> some View {
        HStack(spacing: 7) {
            Image(systemName: index < stageIndex ? "checkmark.circle.fill" : (index == stageIndex ? "circle.inset.filled" : "circle"))
                .font(.system(size: 13, weight: .medium))
            Text(title)
                .font(.caption.weight(index == stageIndex ? .semibold : .regular))
        }
        .foregroundStyle(index <= stageIndex ? Color.accentColor : Color.secondary.opacity(0.65))
        .fixedSize()
    }

    private func phaseConnector(active: Bool) -> some View {
        Rectangle()
            .fill(active ? Color.accentColor.opacity(0.55) : Color.primary.opacity(0.1))
            .frame(height: 1)
            .padding(.horizontal, 10)
    }
}

struct StageBanner: View {
    @EnvironmentObject private var model: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(tint)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    if let folder = model.snapshot.folder ?? model.folder {
                        Text(folder.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                if model.snapshot.stage == .reviewing || model.snapshot.stage == .finished,
                   let record = model.scoreFocusRecord {
                    Divider()
                        .frame(height: 38)
                        .padding(.horizontal, 4)
                    SinglePhotoScoreBar(record: record)
                }

                Spacer(minLength: 12)

                if model.snapshot.stage == .reviewing || model.snapshot.stage == .finished {
                    let summary = model.snapshot.summary
                    HStack(spacing: 10) {
                        StatChip(title: "照片", value: "\(summary.analyzed)", tint: .secondary)
                        StatChip(title: "重复组", value: "\(model.groups.filter { $0.id != 0 && !$0.isReviewBatch }.count)", tint: .accentColor)
                        StatChip(title: "批量", value: "\(model.groups.filter(\.isReviewBatch).count)", tint: .purple)
                        StatChip(title: "通过", value: "\(model.passedPhotoCount)", tint: .green)
                        StatChip(title: "删除", value: "\(model.unapprovedPhotoCount)", tint: .red)
                        StatChip(title: "红标", value: "\(summary.redFlagged)", tint: .red)
                        StatChip(title: "黄标", value: "\(summary.yellowFlagged)", tint: .orange)
                        StatChip(title: "虚焦", value: "\(summary.blurry)", tint: .brown)
                        if model.snapshot.reusedFromDisk > 0 {
                            StatChip(title: "增量复用", value: "\(model.snapshot.reusedFromDisk)", tint: .teal)
                        }
                    }
                    if let record = model.scoreFocusRecord {
                        Divider()
                            .frame(height: 34)
                            .padding(.horizontal, 2)
                        EvaluationSummary(record: record)
                            .transition(.opacity)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            if let group = model.selectedGroup,
               model.snapshot.stage == .reviewing || model.snapshot.stage == .finished {
                GroupStrip(group: group)
            }
        }
        .background(.bar)
    }

    private var title: String {
        switch model.snapshot.stage {
        case .menu: return "准备中"
        case .scanning: return "正在扫描文件夹"
        case .analyzing: return "正在分析照片"
        case .grouping: return "正在计算相似度"
        case .reviewing: return "审阅分组结果"
        case .applying: return "正在执行文件操作"
        case .finished: return "已完成"
        case .failed(let message): return "失败：\(message)"
        }
    }

    private var icon: String {
        switch model.snapshot.stage {
        case .menu: return "photo.stack"
        case .scanning: return "folder"
        case .analyzing: return "sparkles"
        case .grouping: return "square.stack.3d.up"
        case .reviewing: return "square.grid.2x2"
        case .applying: return "gearshape.2"
        case .finished: return "checkmark.seal"
        case .failed: return "exclamationmark.triangle"
        }
    }

    private var tint: Color {
        switch model.snapshot.stage {
        case .failed: return .red
        case .finished: return .green
        case .reviewing: return .accentColor
        default: return .secondary
        }
    }
}

struct StatChip: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(value)
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .animation(.snappy(duration: 0.32), value: value)
    }
}

/// 顶栏中间靠右的评价摘要：只搬文字结论，不加新的统计数字。
struct EvaluationSummary: View {
    let record: ImageRecord

    private var lines: [(text: String, icon: String, tint: Color)] {
        var result: [(String, String, Color)] = []
        if let explanation = record.scoreExplanation {
            for text in explanation.positives.prefix(2) {
                result.append((text, "checkmark.circle.fill", .green))
            }
            for text in explanation.negatives.prefix(2) {
                result.append((text, "exclamationmark.circle.fill", .orange))
            }
        }
        if result.isEmpty, let composition = record.composition {
            for note in composition.notes.prefix(2) {
                result.append((note, "crop", .secondary))
            }
        }
        return result
    }

    var body: some View {
        let shown = Array(lines.prefix(3))
        let font = fontSize(for: shown.count)
        VStack(alignment: .leading, spacing: shown.count <= 1 ? 0 : (shown.count == 2 ? 5 : 4)) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                Label(line.text, systemImage: line.icon)
                    .font(.system(size: font, weight: .medium))
                    .foregroundStyle(line.tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 280, alignment: .leading)
        .help(record.scoreExplanation?.headline ?? record.scene.displayName)
    }

    /// 行数越少字号越大，三行时自动收一档，始终与顶栏数字同高。
    private func fontSize(for count: Int) -> CGFloat {
        switch count {
        case 0: return 12
        case 1: return 15
        case 2: return 13
        default: return 11.5
        }
    }
}

/// 顶栏左侧的单张评分：客观 / 场景 / 个人 / 最终，四项并排。
struct SinglePhotoScoreBar: View {
    let record: ImageRecord
    @State private var showRegions = false

    private var breakdown: QualityBreakdown {
        record.breakdown ?? Scoring.evaluate(record, scene: record.scene)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 16) {
            item("客观质量", value: breakdown.objective, tint: .blue)
            item("场景适配", value: breakdown.sceneFit, tint: .teal)
            item("个人偏好", value: breakdown.personal, tint: .purple)
            item("最终排序", value: breakdown.final, tint: .green)
            Button {
                showRegions.toggle()
            } label: {
                Label("区域", systemImage: "scope")
                    .font(.caption2)
            }
            .buttonStyle(.link)
            .help("显示算法区域")
            .popover(isPresented: $showRegions, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("算法关注区域")
                        .font(.headline)
                    Text("绿框：主体 / 人脸；黄框：建议裁切")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    RegionThumbnail(record: record)
                        .frame(width: 460, height: 340)
                }
                .padding(14)
            }
            }
            HStack(spacing: 5) {
                Image(systemName: sceneIcon)
                Text(record.scene.displayName)
                if let moment = record.momentScore {
                    Text("· 瞬间 \(Int(moment.rounded()))")
                }
                if let burst = record.burstPhase {
                    Text("· \(burst.rawValue)")
                }
            }
            .font(.system(size: 9.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .frame(minWidth: 250, alignment: .leading)
    }

    private var sceneIcon: String {
        switch record.scene {
        case .portrait, .groupPortrait: return "person.crop.rectangle"
        case .sports: return "figure.run"
        case .event: return "theatermasks"
        case .landscape: return "mountain.2"
        case .stillLife: return "cube"
        case .night: return "moon.stars"
        case .backlit: return "sun.haze"
        case .document: return "doc.text"
        case .unknown: return "sparkles"
        }
    }

    private func item(_ title: String, value: Double?, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value.map { "\(Int($0.rounded()))" } ?? "—")
                .font(.system(size: 20, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// 顶栏里的三层评分。数值直接跟随当前悬停/锁定照片，不占侧栏空间。
/// 顶部统计条下方的组号与连拍状态，可左右切换组。
struct GroupStrip: View {
    @EnvironmentObject private var model: AppViewModel
    let group: PhotoGroup

    private var index: Int? {
        model.groups.firstIndex { $0.id == group.id }
    }

    private var displayedGroupNumber: Int {
        guard group.id != 0, let index else { return 0 }
        if group.isReviewBatch {
            return model.groups[..<index].filter(\.isReviewBatch).count
        }
        return model.groups[..<index].filter { $0.id != 0 && !$0.isReviewBatch }.count + 1
    }

    private var duplicateGroupCount: Int {
        model.groups.filter { $0.id != 0 && !$0.isReviewBatch }.count
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                step(-1)
            } label: {
                Image(systemName: "chevron.left")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled((index ?? 0) <= 0)
            .help("上一组")

            HStack(spacing: 7) {
                Text(group.id == 0 ? "第 0 组" : (group.isReviewBatch ? "批量 \(displayedGroupNumber + 1) / \(model.groups.filter(\.isReviewBatch).count)" : "第 \(displayedGroupNumber) / \(duplicateGroupCount) 组"))
                    .font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                if group.isReviewBatch {
                    Label("无重复", systemImage: "checkmark.shield")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.16), in: Capsule())
                        .foregroundStyle(.green)
                }
                Text("\(group.records.count) 张")
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                if group.id != 0, group.isBurst {
                    Label("连拍", systemImage: "bolt.fill")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                        .foregroundStyle(.orange)
                }
                if let burst = group.burstAnalysis, burst.recommended.count > 1 {
                    Label("建议留 \(burst.recommended.count) 张", systemImage: "square.stack.3d.up.fill")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.16), in: Capsule())
                        .foregroundStyle(.purple)
                        .help(burst.notes.joined(separator: " · "))
                }
            }

            Button {
                step(1)
            } label: {
                Image(systemName: "chevron.right")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled((index ?? 0) >= model.groups.count - 1)
            .help("下一组")

            Toggle("自动前进", isOn: $model.autoAdvanceEnabled)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption)
                .help("本组照片全部保留或排除后，自动进入下一组")

            Toggle("场景阈值", isOn: $model.useSceneAdaptation)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.caption)
                .help("只根据照片亮度与反差微调门槛，不改变分组算法")

            if group.id == 0 {
                Label("红黄标优先", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            }

            if let suggestion = group.records.compactMap(\.visionSuggestion).first {
                Label(suggestion, systemImage: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.cyan)
                    .help("本地视觉模型的审阅建议；未自动修改照片状态")
            }

            Spacer(minLength: 8)

            Menu {
                Toggle("审阅阶段视觉建议", isOn: $model.vlmReviewEnabled)
                TextField("本机 VLM 地址", text: $model.vlmEndpoint)
                TextField("模型名", text: $model.vlmModel)
                Divider()
                Button("为当前结果生成建议") { model.triggerVLMReview() }
                    .disabled(model.vlmEndpoint.isEmpty)
            } label: {
                Label("VLM", systemImage: "sparkles")
            }
            .menuStyle(.borderlessButton)
            .help("初筛仍使用原像素算法；模型只提供审阅建议")

            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    model.showInspector.toggle()
                }
            } label: {
                Image(systemName: model.showInspector ? "sidebar.right" : "sidebar.trailing")
            }
            .buttonStyle(.borderless)
            .help("显示/隐藏 EXIF 栏")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .animation(.snappy(duration: 0.32), value: model.selectedGroupID)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func step(_ delta: Int) {
        guard let index else { return }
        let next = min(model.groups.count - 1, max(0, index + delta))
        guard next != index else { return }
        model.select(group: model.groups[next])
    }
}
