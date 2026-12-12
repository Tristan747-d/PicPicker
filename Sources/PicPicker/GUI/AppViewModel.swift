import AppKit
import Combine
import Foundation
import QuickLookUI
import SwiftUI

/// SwiftUI 层对 `AppModel` 的观察适配。
///
/// 后端仍然只有 `AppModel` 一个状态源；这里按 100 ms 轮询快照，
/// 避免给后端加回调，也不会让 TUI 与 GUI 各自维护一份状态。
@MainActor
final class AppViewModel: ObservableObject {
    private struct ExclusionUndoEntry {
        let record: ImageRecord
        let wasExcluded: Bool
        let previousGroupID: Int?
    }

    struct Configuration {
        var threshold: Double = 0.28
        var preferRaw = false
        var cameraBlur = true
        var peopleClustering = true
        var isoLimit = 16_000
        var blurRatio = 0.50
        var eyeRatio = 0.20
    }

    @Published private(set) var snapshot: AppModel.Snapshot
    @Published var folder: URL?
    @Published var selectedGroupID: Int?
    /// 鼠标悬停的照片；右侧 EXIF 栏跟随它实时变化。
    @Published var hoveredRecord: ImageRecord?
    /// 点击或悬停后，供键盘快捷键稳定操作的照片。
    @Published var focusedRecord: ImageRecord?
    @Published private(set) var dissolvedRecordIDs: Set<ObjectIdentifier> = []
    @Published var autoAdvanceEnabled: Bool = UserDefaults.standard.object(forKey: "PicPicker.autoAdvanceAfterGroup") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoAdvanceEnabled, forKey: "PicPicker.autoAdvanceAfterGroup") }
    }
    @Published var configuration: Configuration
    @Published var showInspector = true
    @Published var showApplyConfirmation = false
    @Published var statusMessage: String?
    @Published var trashResultMessage: String?
    @Published private(set) var isTrashing = false

    private let model: AppModel
    private var ticker: AnyCancellable?
    private var lastSignature = ""
    private var exclusionUndoStack: [ExclusionUndoEntry] = []
    private var exclusionDissolveTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private let quickLookSource = QuickLookPreviewSource()

    init() {
        let model = AppModel(
            threshold: Configuration().threshold,
            autoApply: false,
            jsonOutput: false,
            dryRun: false
        )
        self.model = model
        self.configuration = Configuration()
        self.snapshot = model.snapshot()
        startTicking()
    }

    // MARK: - 生命周期

    private func startTicking() {
        ticker = Timer.publish(every: 0.1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                self?.refresh()
            }
    }

    private func refresh() {
        let next = model.snapshot()
        guard signature(of: next) != lastSignature else { return }
        lastSignature = signature(of: next)
        snapshot = next
        if selectedGroupID == nil, let first = displayGroups(for: next).first?.id {
            selectedGroupID = first
        }
        if displayGroups(for: next).allSatisfy({ $0.id != selectedGroupID }) {
            selectedGroupID = displayGroups(for: next).first?.id
        }
    }

    private func signature(of snapshot: AppModel.Snapshot) -> String {
        let groupKey = snapshot.groups
            .map { "\($0.id):\($0.records.count):\($0.winner.originalName)" }
            .joined(separator: ",")
        let manualKey = snapshot.records
            .filter { $0.isUserExcluded || $0.isUserKept || $0.isUserWinner }
            .map { "\($0.originalName):\($0.isUserExcluded):\($0.isUserKept):\($0.isUserWinner)" }
            .joined(separator: ",")
        return [
            String(describing: snapshot.stage),
            "\(snapshot.completed)/\(snapshot.total)",
            "\(snapshot.summary.groups)",
            groupKey,
            manualKey,
            snapshot.progressNote,
            snapshot.visionNote,
            snapshot.applyReport?.failures.count.description ?? "-"
        ].joined(separator: "|")
    }

    // MARK: - 选择文件夹与开始

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.message = "选择要整理的照片文件夹"
        panel.directoryURL = defaultFolder()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(folder: url)
    }

    func open(folder url: URL) {
        exclusionDissolveTasks.values.forEach { $0.cancel() }
        exclusionDissolveTasks.removeAll()
        dissolvedRecordIDs.removeAll()
        folder = url
        selectedGroupID = nil
        exclusionUndoStack.removeAll()
        configuration.threshold = max(0.10, min(0.60, configuration.threshold))
        model.groupingProfile = .default
        model.setThreshold(configuration.threshold)
        model.preferRaw = configuration.preferRaw
        model.cameraBlur = configuration.cameraBlur
        model.peopleClustering = configuration.peopleClustering
        Preprocess.isoLimit = configuration.isoLimit
        Preprocess.blurRelativeCutoff = configuration.blurRatio
        Preprocess.eyeClosedRatio = configuration.eyeRatio
        statusMessage = nil
        model.start(folder: url)
    }

    func restart() {
        guard let folder else { return }
        open(folder: folder)
    }

    func cancel() {
        model.cancel()
    }

    // MARK: - 审阅操作

    /// GUI 审阅专用：把所有红/黄标照片汇总为第 0 组，原重复分组仍由后端保留。
    var groups: [PhotoGroup] { displayGroups(for: snapshot) }

    private func displayGroups(for snapshot: AppModel.Snapshot) -> [PhotoGroup] {
        let flagged = snapshot.records.filter {
            !$0.isCompanion && $0.isAnalyzed
                && ($0.isExcludedFromPicking || $0.isDeadWhite || $0.isDeadBlack || $0.hasYellowFlag)
        }
        let flaggedIDs = Set(flagged.map(ObjectIdentifier.init))

        // 第 0 组集中展示红/黄标照片；从常规重复组中剔除，避免同一照片重复出现，
        // 也避免仅因剩下一张未标记照片而继续显示一个“重复组”。
        let duplicateGroups = snapshot.baseGroups.compactMap { group -> PhotoGroup? in
            let members = group.records.filter { !flaggedIDs.contains(ObjectIdentifier($0)) }
            let eligible = members.filter { !$0.isUserExcluded }
            let pinned = eligible.filter(\.isUserWinner)
            let candidates = pinned.isEmpty ? eligible : pinned
            guard let winner = candidates.max(by: { $0.score < $1.score }) ?? members.first else {
                return nil
            }
            var display = PhotoGroup(id: group.id, records: members, winner: winner)
            display.layoutOrder = group.layoutOrder
            return display
        }

        var groupedIDs = Set(duplicateGroups.flatMap { group in group.records.map(ObjectIdentifier.init) })
        let flaggedPhotoIDs = Set(flagged.map(ObjectIdentifier.init))
        groupedIDs.formUnion(flaggedPhotoIDs)
        let ungrouped = snapshot.records.filter {
            !$0.isCompanion && $0.isAnalyzed
                && !groupedIDs.contains(ObjectIdentifier($0))
        }
        let reviewBatches = stride(from: 0, to: ungrouped.count, by: 4).map { offset -> PhotoGroup in
            let members = Array(ungrouped[offset..<min(offset + 4, ungrouped.count)])
            let winner = members.max(by: { $0.score < $1.score }) ?? members[0]
            var batch = PhotoGroup(id: -100 - offset / 4, records: members, winner: winner)
            batch.isReviewBatch = true
            return batch
        }

        guard !flagged.isEmpty else { return duplicateGroups + reviewBatches }
        let winner = flagged.max { $0.score < $1.score } ?? flagged[0]
        let priorityGroup = PhotoGroup(id: 0, records: flagged, winner: winner)
        return [priorityGroup] + duplicateGroups + reviewBatches
    }

    var selectedGroup: PhotoGroup? {
        guard let selectedGroupID else { return groups.first }
        return groups.first { $0.id == selectedGroupID }
    }

    func select(group: PhotoGroup) {
        withAnimation(.snappy(duration: 0.32)) {
            selectedGroupID = group.id
            hoveredRecord = nil
            focusedRecord = nil
        }
    }

    func selectAdjacentGroup(_ offset: Int) {
        guard let index = groups.firstIndex(where: { $0.id == selectedGroupID }) else { return }
        let next = min(groups.count - 1, max(0, index + offset))
        guard next != index else { return }
        withAnimation(.snappy(duration: 0.32)) {
            selectedGroupID = groups[next].id
            hoveredRecord = nil
            focusedRecord = nil
        }
    }

    func focus(_ record: ImageRecord) {
        focusedRecord = record
    }

    var keyboardTargetRecord: ImageRecord? {
        guard let group = selectedGroup else { return nil }
        if let hoveredRecord, group.records.contains(where: { $0 === hoveredRecord }) {
            return hoveredRecord
        }
        guard let focusedRecord, group.records.contains(where: { $0 === focusedRecord }) else { return nil }
        return focusedRecord
    }

    func keep(_ record: ImageRecord, additive: Bool = false) {
        clearDissolveState(for: record)
        withAnimation(.easeInOut(duration: 0.52)) {
            model.keep(record, additive: additive)
            refresh()
        }
    }

    func preview(_ record: ImageRecord) {
        quickLookSource.show(record.url)
    }

    func setWinner(_ record: ImageRecord, additive: Bool = false) {
        clearDissolveState(for: record)
        withAnimation(.easeInOut(duration: 0.52)) {
            model.setWinner(record, additive: additive)
            refresh()
        }
    }

    private func clearDissolveState(for record: ImageRecord) {
        let recordID = ObjectIdentifier(record)
        exclusionDissolveTasks[recordID]?.cancel()
        exclusionDissolveTasks[recordID] = nil
        dissolvedRecordIDs.remove(recordID)
    }

    func setExcluded(_ record: ImageRecord, excluded: Bool) {
        applyExclusion(record, excluded: excluded, autoAdvance: false)
    }

    private func applyExclusion(_ record: ImageRecord, excluded: Bool, autoAdvance: Bool) {
        guard record.isUserExcluded != excluded else { return }
        let recordID = ObjectIdentifier(record)
        exclusionDissolveTasks[recordID]?.cancel()
        exclusionDissolveTasks[recordID] = nil
        exclusionUndoStack.append(ExclusionUndoEntry(
            record: record,
            wasExcluded: record.isUserExcluded,
            previousGroupID: selectedGroupID
        ))

        if !excluded {
            withAnimation(.easeInOut(duration: 0.52)) {
                dissolvedRecordIDs.remove(recordID)
                model.setExcluded(record, excluded: false)
                refresh()
            }
            return
        }

        let group = selectedGroup
        let groupIndex = group.flatMap { selected in groups.firstIndex { $0.id == selected.id } }
        let nextGroupID = groupIndex.flatMap { index in
            groups.indices.contains(index + 1) ? groups[index + 1].id : nil
        }
        let previousGroupID = selectedGroupID
        dissolvedRecordIDs.remove(recordID)
        withAnimation(.easeInOut(duration: 0.28)) {
            model.setExcluded(record, excluded: excluded)
            refresh()
        }

        let task = Task { [weak self, weak record] in
            do { try await Task.sleep(nanoseconds: 800_000_000) } catch { return }
            guard let self, let record, record.isUserExcluded else { return }
            withAnimation(.easeInOut(duration: 0.52)) {
                _ = self.dissolvedRecordIDs.insert(recordID)
            }
            do { try await Task.sleep(nanoseconds: 520_000_000) } catch { return }
            guard autoAdvance, self.autoAdvanceEnabled,
                  self.selectedGroupID == previousGroupID,
                  let group else { return }
            let groupIsComplete = group.records.allSatisfy { item in
                item.isCompanion || item.isUserExcluded || item.isUserKept || item.isUserWinner
                    || (group.id != 0 && item === group.winner)
            }
            let nextID = groupIsComplete ? nextGroupID : nil
            guard let nextID, self.groups.contains(where: { $0.id == nextID }) else { return }
            withAnimation(.snappy(duration: 0.32)) {
                self.selectedGroupID = nextID
                self.hoveredRecord = nil
                self.focusedRecord = nil
            }
        }
        exclusionDissolveTasks[recordID] = task
    }

    func undoLastPhotoExclusion() {
        guard let entry = exclusionUndoStack.popLast() else { return }
        let recordID = ObjectIdentifier(entry.record)
        exclusionDissolveTasks[recordID]?.cancel()
        exclusionDissolveTasks[recordID] = nil
        withAnimation(.easeInOut(duration: 0.62)) {
            dissolvedRecordIDs.remove(recordID)
            model.setExcluded(entry.record, excluded: entry.wasExcluded)
            refresh()
            if let group = groups.first(where: { group in
                group.records.contains { $0 === entry.record }
            }) {
                selectedGroupID = group.id
            } else if let previousGroupID = entry.previousGroupID,
                      groups.contains(where: { $0.id == previousGroupID }) {
                selectedGroupID = previousGroupID
            }
            hoveredRecord = nil
            focusedRecord = nil
        }
    }

    func excludeAndAdvance(_ record: ImageRecord) {
        applyExclusion(record, excluded: true, autoAdvance: true)
    }

    func isPhotoDissolved(_ record: ImageRecord) -> Bool {
        dissolvedRecordIDs.contains(ObjectIdentifier(record))
    }

    func skip(group: PhotoGroup) {
        model.skipGroup(group)
        refresh()
    }

    func resetManualSelections() {
        exclusionDissolveTasks.values.forEach { $0.cancel() }
        exclusionDissolveTasks.removeAll()
        dissolvedRecordIDs.removeAll()
        model.resetManualSelections()
        refresh()
    }

    func adjustThreshold(by delta: Double) {
        configuration.threshold = min(0.60, max(0.10, configuration.threshold + delta))
        model.adjustThreshold(by: delta)
        refresh()
    }

    // MARK: - 执行

    func preview() {
        model.beginApply(preview: true)
        refresh()
    }

    func apply() {
        model.beginApply(preview: false)
        refresh()
    }

    var unapprovedPhotoCount: Int {
        deletionCandidates.filter { FileManager.default.fileExists(atPath: $0.url.path) }.count
    }

    var passedPhotoCount: Int {
        var passed = Set(groups
            .filter { $0.id != 0 }
            .reduce(into: Set<ObjectIdentifier>()) { result, group in
                guard !group.winner.isUserExcluded else { return }
                result.insert(ObjectIdentifier(group.winner))
            })
        snapshot.records
            .filter { !$0.isCompanion && ($0.isUserKept || $0.isUserWinner) }
            .forEach { passed.insert(ObjectIdentifier($0)) }
        return passed.count
    }

    /// 清理范围严格限定为未手动保留的红/黄标和重复组内非最佳照片。
    /// 无重复且未标记的单张照片不参与删除。
    private var deletionCandidates: [ImageRecord] {
        let duplicateBestByID = Dictionary(
            uniqueKeysWithValues: groups
                .filter { $0.id != 0 && !$0.isReviewBatch }
                .flatMap { group in group.records.map { (ObjectIdentifier($0), ObjectIdentifier($0) == ObjectIdentifier(group.winner)) } }
        )
        return snapshot.records.filter { record in
            guard !record.isCompanion else { return false }
            if record.isUserKept || record.isUserWinner { return false }
            if record.isUserExcluded || record.isExcludedFromPicking || record.isDeadWhite
                || record.isDeadBlack || record.hasYellowFlag { return true }
            if let isBest = duplicateBestByID[ObjectIdentifier(record)] { return !isBest }
            return false
        }
    }

    func trashUnapprovedPhotos() {
        guard !isTrashing else { return }
        let candidates = deletionCandidates
        let candidateIDs = Set(candidates.map(ObjectIdentifier.init))
        let urls = snapshot.records.compactMap { record -> URL? in
            let isCandidate = record.isCompanion
                ? record.companionOf.map { candidateIDs.contains(ObjectIdentifier($0)) } ?? false
                : candidateIDs.contains(ObjectIdentifier(record))
            return isCandidate && FileManager.default.fileExists(atPath: record.url.path) ? record.url : nil
        }
        guard !urls.isEmpty else {
            trashResultMessage = "没有需要移入废纸篓的照片。"
            return
        }

        isTrashing = true
        NSWorkspace.shared.recycle(urls) { [weak self] recycled, error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isTrashing = false
                let movedCount = recycled.count
                let failureCount = max(0, urls.count - movedCount)
                if let error {
                    self.trashResultMessage = "已移入废纸篓 \(movedCount) 张，\(failureCount) 张未完成：\(error.localizedDescription)"
                } else if failureCount > 0 {
                    self.trashResultMessage = "已移入废纸篓 \(movedCount) 张，\(failureCount) 张未完成。"
                } else {
                    self.trashResultMessage = "已将 \(movedCount) 张照片移入废纸篓。"
                }
            }
        }
    }

    func undo() {
        guard let folder = snapshot.folder ?? folder else { return }
        model.undoLast(folder: folder)
        refresh()
    }

    // MARK: - 系统操作

    func revealInFinder(_ record: ImageRecord) {
        NSWorkspace.shared.activateFileViewerSelecting([record.url])
    }

    func open(_ record: ImageRecord) {
        NSWorkspace.shared.open(record.url)
    }

    func revealFolder() {
        guard let folder = snapshot.folder ?? folder else { return }
        NSWorkspace.shared.open(folder)
    }

    private func defaultFolder() -> URL {
        let pictures = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures", isDirectory: true)
        return FileManager.default.fileExists(atPath: pictures.path)
            ? pictures
            : FileManager.default.homeDirectoryForCurrentUser
    }
}

@MainActor
private final class QuickLookPreviewSource: NSObject, @preconcurrency QLPreviewPanelDataSource {
    private var url: URL?

    func show(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        self.url = url
        let panel = QLPreviewPanel.shared()!
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        url as NSURL?
    }
}
