import AppKit
import Combine
import Foundation
import QuickLookUI

/// SwiftUI 层对 `AppModel` 的观察适配。
///
/// 后端仍然只有 `AppModel` 一个状态源；这里按 100 ms 轮询快照，
/// 避免给后端加回调，也不会让 TUI 与 GUI 各自维护一份状态。
@MainActor
final class AppViewModel: ObservableObject {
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
    @Published var configuration: Configuration
    @Published var showInspector = true
    @Published var showApplyConfirmation = false
    @Published var statusMessage: String?
    @Published var trashResultMessage: String?
    @Published private(set) var isTrashing = false

    private let model: AppModel
    private var ticker: AnyCancellable?
    private var lastSignature = ""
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
        folder = url
        selectedGroupID = nil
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
        let duplicateGroups = snapshot.groups.compactMap { group -> PhotoGroup? in
            let members = group.records.filter { !flaggedIDs.contains(ObjectIdentifier($0)) }
            guard members.count > 1 else { return nil }
            let pinned = members.filter(\.isUserWinner)
            let candidates = pinned.isEmpty ? members : pinned
            let winner = candidates.max { $0.score < $1.score } ?? members[0]
            return PhotoGroup(id: group.id, records: members, winner: winner)
        }

        guard !flagged.isEmpty else { return duplicateGroups }
        let winner = flagged.max { $0.score < $1.score } ?? flagged[0]
        let priorityGroup = PhotoGroup(id: 0, records: flagged, winner: winner)
        return [priorityGroup] + duplicateGroups
    }

    var selectedGroup: PhotoGroup? {
        guard let selectedGroupID else { return groups.first }
        return groups.first { $0.id == selectedGroupID }
    }

    func select(group: PhotoGroup) {
        selectedGroupID = group.id
    }

    func selectAdjacentGroup(_ offset: Int) {
        guard let index = groups.firstIndex(where: { $0.id == selectedGroupID }) else { return }
        let next = min(groups.count - 1, max(0, index + offset))
        guard next != index else { return }
        selectedGroupID = groups[next].id
        hoveredRecord = nil
    }

    func keep(_ record: ImageRecord) {
        model.keep(record)
        refresh()
    }

    func preview(_ record: ImageRecord) {
        quickLookSource.show(record.url)
    }

    func setWinner(_ record: ImageRecord) {
        model.setWinner(record)
        refresh()
    }

    func setExcluded(_ record: ImageRecord, excluded: Bool) {
        model.setExcluded(record, excluded: excluded)
        refresh()
    }

    func skip(group: PhotoGroup) {
        model.skipGroup(group)
        refresh()
    }

    func resetManualSelections() {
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
        let green = Set(groups.map { ObjectIdentifier($0.winner) })
        let nonGreen = snapshot.records.filter { record in
            guard !record.isCompanion else {
                return record.companionOf.map { !green.contains(ObjectIdentifier($0)) } ?? true
            }
            return !record.isUserKept && !record.isUserWinner
                && !green.contains(ObjectIdentifier(record))
        }
        return nonGreen.filter { FileManager.default.fileExists(atPath: $0.url.path) }.count
    }

    func trashUnapprovedPhotos() {
        guard !isTrashing else { return }
        let green = Set(groups.map { ObjectIdentifier($0.winner) })
        let candidates = snapshot.records.filter { record in
            guard !record.isCompanion else {
                return record.companionOf.map { !green.contains(ObjectIdentifier($0)) } ?? true
            }
            return !record.isUserKept && !record.isUserWinner
                && !green.contains(ObjectIdentifier(record))
        }
        let urls = candidates.map(\.url).filter { FileManager.default.fileExists(atPath: $0.path) }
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
