import AppKit
import Combine
import Foundation
import QuickLookUI
import SwiftUI

struct ReviewFilter: Equatable, Codable {
    enum Mode: String, Codable, CaseIterable, Identifiable {
        case all = "全部"
        case duplicate = "重复组"
        case batch = "无重复"
        case unprocessed = "待审"
        case flagged = "红黄标"
        case excluded = "已排除"
        case rated = "已评星"
        var id: String { rawValue }
    }

    var mode: Mode = .all
    /// 场景筛选；nil 表示不按场景过滤。
    var scene: SceneKind?
    var minRating = 0
    var onlyUnrated = false

    // MARK: - V11 复合条件（可保存为筛选方案）
    /// 主体/人脸数量筛选（最小值，nil 表示不限）。
    var minFaceCount: Int?
    /// 主体区域清晰度下限（0…1）。
    var minSubjectSharpness: Double?
    /// 眼睛清晰度下限（0…1）。
    var minEyeSharpness: Double?
    /// 闭眼人数上限（0 表示不接受有闭眼）。
    var maxClosedEyes: Int?
    /// 每组保留最佳时按最佳分筛选（只显示各组最佳）。
    var onlyGroupBest: Bool = false
    /// V11：只看某个人物（ArcFace 跨照片身份号）；nil 表示不按人物过滤。
    var personID: Int?

    /// 该条件是否全部为默认（无筛选）。
    var isEmpty: Bool {
        mode == .all
            && scene == nil
            && minRating == 0
            && !onlyUnrated
            && minFaceCount == nil
            && minSubjectSharpness == nil
            && minEyeSharpness == nil
            && maxClosedEyes == nil
            && !onlyGroupBest
            && personID == nil
    }

    /// 生成方案名（按条件给出可读名）。
    func displayName() -> String {
        guard !isEmpty else { return "全部照片" }
        var parts: [String] = []
        if let minFace = minFaceCount { parts.append("人脸数≥\(minFace)") }
        if let sharp = minSubjectSharpness { parts.append("主体清晰度≥\(Int(sharp * 100))") }
        if let eye = minEyeSharpness { parts.append("眼睛清晰度≥\(Int(eye * 100))") }
        if let closed = maxClosedEyes { parts.append(closed == 0 ? "无闭眼" : "闭眼≤\(closed)") }
        if onlyGroupBest { parts.append("各组最佳") }
        if let person = personID { parts.append("人物 #\(person)") }
        if let scene { parts.append("场景：\(scene.displayName)") }
        if minRating > 0 { parts.append("星级≥\(minRating)") }
        if onlyUnrated { parts.append("未评星") }
        return parts.isEmpty ? mode.rawValue : parts.joined(separator: " · ")
    }

    static func matches(_ record: ImageRecord, group: PhotoGroup?, _ filter: ReviewFilter) -> Bool {
        switch filter.mode {
        case .all:
            break
        case .duplicate:
            guard let group, !group.isReviewBatch, group.id != 0 else { return false }
        case .batch:
            guard group?.isReviewBatch == true else { return false }
        case .unprocessed:
            if record.isUserExcluded || record.isUserKept || record.isUserWinner { return false }
            if let group, !group.isReviewBatch, group.id != 0, record === group.winner { return false }
            if record.rating > 0 { return false }
        case .flagged:
            guard record.isExcludedFromPicking || record.hasYellowFlag else { return false }
        case .excluded:
            guard record.isUserExcluded else { return false }
        case .rated:
            guard record.rating > 0 else { return false }
        }
        if filter.minRating > 0, record.rating < filter.minRating { return false }
        if filter.onlyUnrated, record.rating != 0 { return false }
        if let scene = filter.scene, record.scene != scene { return false }
        // 复合条件
        if let minFace = filter.minFaceCount,
           (record.personFaceCount ?? record.faceCount) < minFace { return false }
        if let minSubject = filter.minSubjectSharpness,
           record.subjectSharpness < minSubject { return false }
        if let minEye = filter.minEyeSharpness,
           record.eyeSharpness < minEye { return false }
        if let maxClosed = filter.maxClosedEyes {
            let closed = (record.eyesClosed ? 1 : 0)
            if closed > maxClosed { return false }
        }
        if filter.onlyGroupBest {
            guard let group, group.id != 0, !group.isReviewBatch,
                  record === group.winner else { return false }
        }
        if let person = filter.personID, record.personID != person { return false }
        return true
    }
}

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
    @Published var hoveredRecord: ImageRecord? {
        didSet {
            // 鼠标离开画布去侧栏操作时，悬停会变成 nil；侧栏保留最后一张，
            // 否则评分卡和按钮会在指针移动途中消失。
            if let hoveredRecord {
                inspectedRecord = hoveredRecord
            }
        }
    }
    /// 侧栏当前显示的照片。与 `hoveredRecord` 分开，避免离开图片就清空。
    @Published private(set) var inspectedRecord: ImageRecord?
    /// 点击或悬停后，供键盘快捷键稳定操作的照片。
    @Published var focusedRecord: ImageRecord?
    @Published private(set) var dissolvedRecordIDs: Set<ObjectIdentifier> = []
    @Published var autoAdvanceEnabled: Bool = UserDefaults.standard.object(forKey: "PicPicker.autoAdvanceAfterGroup") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoAdvanceEnabled, forKey: "PicPicker.autoAdvanceAfterGroup") }
    }
    @Published var useSceneAdaptation: Bool = UserDefaults.standard.object(forKey: "PicPicker.useSceneAdaptation") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(useSceneAdaptation, forKey: "PicPicker.useSceneAdaptation")
            model.groupingProfile.sceneAdaptation = useSceneAdaptation
            model.recomputeWithCurrentThreshold()
            refresh()
        }
    }
    @Published var configuration: Configuration
    @Published var showInspector = true
    @Published var showApplyConfirmation = false
    @Published var statusMessage: String?
    @Published var trashResultMessage: String?
    @Published private(set) var isTrashing = false
    @Published var selectedRecordIDs: Set<ObjectIdentifier> = []
    @Published var showOverview = false
    @Published var filter = ReviewFilter()
    @Published var lastSelectedRecordID: ObjectIdentifier?
    /// 已保存的筛选方案（V11 智能筛选方案）。
    @Published private(set) var savedFilters: [String: ReviewFilter] = [:]
    private static let filterSchemesKey = "PicPicker.filterSchemes"
    /// 偏好学习：当前待比较的一对照片；nil 表示不在比较模式。
    @Published var preferencePair: (ImageRecord, ImageRecord)?
    /// 本轮学习队列：进入学习模式时冻结，选一对少一对。
    @Published private(set) var preferenceQueue: [(ImageRecord, ImageRecord)] = []
    @Published private(set) var preferenceCompleted = 0
    @Published private(set) var preferenceTotal = 0
    @Published var showStatistics = false
    @Published var statusBanner: String?
    /// V11 对比视图：选中的两张待对比照片。
    @Published var comparePair: (ImageRecord, ImageRecord)?
    @Published private(set) var recentProjects: [ProjectManifest] = []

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
        let stored = UserDefaults.standard.object(forKey: "PicPicker.useSceneAdaptation") as? Bool ?? true
        model.groupingProfile.sceneAdaptation = stored
        savedFilters = Self.loadSavedFilters()
        startTicking()
        reloadRecentProjects()
    }

    // MARK: - V11 筛选方案

    /// 保存当前筛选为方案，可覆盖同名。
    func saveFilterScheme(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !filter.isEmpty else { return }
        savedFilters[trimmed] = filter
        persistFilterSchemes()
    }

    func deleteFilterScheme(named name: String) {
        savedFilters.removeValue(forKey: name)
        persistFilterSchemes()
    }

    /// V11 自然语言选片：解析指令并应用到筛选。
    func applyNaturalLanguageFilter(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let result = NLFilter.parse(trimmed)
        filter = result.filter
        if result.filter.isEmpty {
            statusMessage = "未能识别筛选条件：\(trimmed)"
        } else if result.unmatched.isEmpty {
            statusMessage = "已应用筛选：\(result.filter.displayName())"
        } else {
            statusMessage = "已应用筛选：\(result.filter.displayName())（未识别：\(result.unmatched.joined(separator: "、"))）"
        }
    }

    func applyFilterScheme(named name: String) {
        if let scheme = savedFilters[name] {
            filter = scheme
        }
    }

    private func persistFilterSchemes() {
        if let data = try? JSONEncoder().encode(savedFilters) {
            UserDefaults.standard.set(data, forKey: Self.filterSchemesKey)
        }
    }

    private static func loadSavedFilters() -> [String: ReviewFilter] {
        guard let data = UserDefaults.standard.data(forKey: filterSchemesKey) else { return [:] }
        return (try? JSONDecoder().decode([String: ReviewFilter].self, from: data)) ?? [:]
    }

    func reloadRecentProjects() {
        recentProjects = Array(ProjectStore.all().prefix(5))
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
        persistReviewPreferences()
        snapshot = next
        restoreReviewPreferences()
        if selectedGroupID == nil, let first = displayGroups(for: next).first?.id {
            selectedGroupID = first
        }
        if displayGroups(for: next).allSatisfy({ $0.id != selectedGroupID }) {
            selectedGroupID = displayGroups(for: next).first?.id
        }
        if next.stage == .reviewing || next.stage == .finished {
            scheduleThumbnailPreload()
        }
    }

    private var preloadTask: Task<Void, Never>?

    /// 进入审阅后，在后台按顺序把整批缩略图填进缓存。
    /// 当前组先升级到高分辨率，其余照片再按顺序补 640 px 缩略图。
    private func scheduleThumbnailPreload() {
        guard preloadTask == nil else { return }
        let visibleIDs = Set((selectedGroup?.records ?? []).map(ObjectIdentifier.init))
        let urls = snapshot.records
            .filter {
                !$0.isCompanion && $0.isAnalyzed
                    && !visibleIDs.contains(ObjectIdentifier($0))
            }
            .map(\.url)
        // 高清由可见图格按需解码；这里只负责把其余照片铺成 640 px 缩略图。
        // 不再跑整批 1600 px 队列：它会用内嵌预览覆盖清晰图，还抢解码名额。
        guard !urls.isEmpty else { return }
        preloadTask = Task(priority: .utility) {
            await ThumbnailStore.shared.preload(urls)
            await MainActor.run { self.preloadTask = nil }
        }
    }

    private func signature(of snapshot: AppModel.Snapshot) -> String {
        let groupKey = snapshot.groups
            .map { "\($0.id):\($0.records.count):\($0.winner.sortKey)" }
            .joined(separator: ",")
        let manualKey = snapshot.records
            .filter { $0.isUserExcluded || $0.isUserKept || $0.isUserWinner || $0.rating != 0 }
            .map { "\($0.sortKey):\($0.isUserExcluded):\($0.isUserKept):\($0.isUserWinner):\($0.rating)" }
            .joined(separator: ",")
        // 评分会随偏好学习变化；不带分数的话学完一对后界面不会刷新。
        let scoreKey = snapshot.records
            .map { "\($0.sortKey):\(Int(($0.score * 1000).rounded())):\($0.personalScore.map { Int($0.rounded()) } ?? -1)" }
            .joined(separator: ",")
        return [
            String(describing: snapshot.stage),
            "\(snapshot.completed)/\(snapshot.total)",
            "\(snapshot.summary.groups)",
            groupKey,
            manualKey,
            scoreKey,
            snapshot.progressNote,
            snapshot.analysisNote,
            snapshot.visionFallback ? "1" : "0",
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

    func restart() {
        guard let folder else { return }
        open(folder: folder)
    }

    func cancel() {
        model.cancel()
    }

    func open(folder url: URL) {
        preloadTask?.cancel()
        preloadTask = nil
        exclusionDissolveTasks.values.forEach { $0.cancel() }
        exclusionDissolveTasks.removeAll()
        dissolvedRecordIDs.removeAll()
        selectedRecordIDs.removeAll()
        showOverview = false
        filter = ReviewFilter()
        preferencePair = nil
        preferenceQueue = []
        preferenceCompleted = 0
        preferenceTotal = 0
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

    // MARK: - 可恢复的审阅状态

    private struct StoredPreferences: Codable {
        var selectedGroupID: Int?
        var autoAdvanceEnabled: Bool?
    }

    private var lastReviewStateKey: String?
    private var appliedSessionKey: String?

    private var reviewStateURL: URL? {
        guard let folder = snapshot.folder ?? folder else { return nil }
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PicPicker", isDirectory: true)
        let key = folder.standardizedFileURL.path
            .replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return support.appendingPathComponent("ui-\(key).json")
    }

    private func persistReviewPreferences() {
        guard snapshot.stage == .reviewing || snapshot.stage == .finished,
              let url = reviewStateURL else { return }
        guard url.path != lastReviewStateKey || lastSignature.isEmpty else { return }
        let preferences = StoredPreferences(
            selectedGroupID: selectedGroupID,
            autoAdvanceEnabled: autoAdvanceEnabled
        )
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(preferences).write(to: url, options: .atomic)
            lastReviewStateKey = url.path
        } catch {
            statusMessage = "审阅界面状态保存失败：\(error.localizedDescription)"
        }
    }

    private func restoreReviewPreferences() {
        guard appliedSessionKey == nil,
              let url = reviewStateURL,
              let data = try? Data(contentsOf: url),
              let preferences = try? JSONDecoder().decode(StoredPreferences.self, from: data) else { return }
        appliedSessionKey = url.path
        if let saved = preferences.selectedGroupID,
           groups.contains(where: { $0.id == saved }) {
            selectedGroupID = saved
        }
        if let auto = preferences.autoAdvanceEnabled {
            autoAdvanceEnabled = auto
        }
    }

    /// V11 人物集合：身份号 + 该人物在整批里的照片数（按照片数降序）。
    struct PersonCollection: Identifiable {
        let id: Int
        let photoCount: Int
    }

    var personCollections: [PersonCollection] {
        snapshot.personPhotoCounts
            .map { PersonCollection(id: $0.key, photoCount: $0.value) }
            .sorted { ($0.photoCount, -$0.id) > ($1.photoCount, -$1.id) }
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
            // 剔除红/黄标后只剩 1 张，不再算重复组；除非用户手动保留/指定最佳，
            // 否则把这张放回未分组批量审阅（任何真实重复组至少有 2 张合格成员）。
            if members.count <= 1,
               members.allSatisfy({ !$0.isUserKept && !$0.isUserWinner }) {
                return nil
            }
            let eligible = members.filter { !$0.isUserExcluded }
            let pinned = eligible.filter(\.isUserWinner)
            let candidates = pinned.isEmpty ? eligible : pinned
            guard let winner = candidates.max(by: { $0.score < $1.score }) ?? members.first else {
                return nil
            }
            var display = PhotoGroup(id: group.id, records: members, winner: winner)
            display.originalRecords = group.records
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

        // 推荐最佳分数最高的重复组排到最前（“最优组默认第一个”），其余保持原顺序。
        let rankedDuplicates = duplicateGroups.sorted { lhs, rhs in
            let l = (lhs.recommendedWinner ?? lhs.winner).score
            let r = (rhs.recommendedWinner ?? rhs.winner).score
            if abs(l - r) > 0.0001 { return l > r }
            return lhs.id < rhs.id
        }
        guard !flagged.isEmpty else { return rankedDuplicates + reviewBatches }
        let winner = flagged.max { $0.score < $1.score } ?? flagged[0]
        let priorityGroup = PhotoGroup(id: 0, records: flagged, winner: winner)
        return [priorityGroup] + rankedDuplicates + reviewBatches
    }

    var selectedGroup: PhotoGroup? {
        guard let selectedGroupID else { return groups.first }
        return groups.first { $0.id == selectedGroupID }
    }

    func select(group: PhotoGroup) {
        withAnimation(.snappy(duration: 0.32)) {
            selectedGroupID = group.id
            hoveredRecord = nil
            inspectedRecord = nil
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
            inspectedRecord = nil
            focusedRecord = nil
        }
    }

    func focus(_ record: ImageRecord) {
        focusedRecord = record
        inspectedRecord = record
    }

    // MARK: - V11 选片结果对比

    /// 打开对比视图：以当前组最佳与选中/焦点照片为左右两图。
    func openCompare() {
        guard let group = selectedGroup, group.records.count > 1, group.id != 0 else {
            statusMessage = "当前组照片不足，无法对比"
            return
        }
        let best = group.winner
        let candidate = focusedRecord ?? hoveredRecord
        let other = candidate.flatMap { target in
            group.records.first { $0 === target }
        } ?? group.sortedRecords.first { $0 !== best }
        guard let other else {
            statusMessage = "未找到可对比的第二张照片"
            return
        }
        comparePair = (best, other)
    }

    func closeCompare() {
        comparePair = nil
    }

    var keyboardTargetRecord: ImageRecord? {
        if showOverview {
            if let hoveredRecord, overviewRecords.contains(where: { $0 === hoveredRecord }) {
                return hoveredRecord
            }
            guard let focusedRecord, overviewRecords.contains(where: { $0 === focusedRecord }) else { return nil }
            return focusedRecord
        }
        guard let group = selectedGroup else { return nil }
        if let hoveredRecord, group.records.contains(where: { $0 === hoveredRecord }) {
            return hoveredRecord
        }
        guard let focusedRecord, group.records.contains(where: { $0 === focusedRecord }) else { return nil }
        return focusedRecord
    }

    /// 顶栏评分数跟随当前照片：悬停优先，其次侧栏锁定/键盘焦点。
    var scoreFocusRecord: ImageRecord? {
        hoveredRecord ?? inspectedRecord ?? keyboardTargetRecord
    }

    func keep(_ record: ImageRecord, additive: Bool = false) {
        if !selectedRecordIDs.isEmpty, selectedRecordIDs.contains(ObjectIdentifier(record)),
           selectedRecordIDs.count > 1 {
            batchKeepSelected()
            return
        }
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
        if excluded, !selectedRecordIDs.isEmpty,
           selectedRecordIDs.contains(ObjectIdentifier(record)),
           selectedRecordIDs.count > 1 {
            batchExcludeSelected()
            return
        }
        applyExclusion(record, excluded: excluded, autoAdvance: false)
    }

    // MARK: - 评星、总览与多选

    func setRating(_ rating: Int, for records: [ImageRecord]) {
        guard !records.isEmpty else { return }
        model.setRating(records, to: rating)
        refresh()
    }

    var statistics: StatisticsSnapshot {
        StatisticsBuilder.build(records: snapshot.records, groups: snapshot.baseGroups)
    }

    // MARK: - 偏好学习

    var preferenceReady: Bool { PreferenceModel.shared.isTrained }
    var preferenceComparisonCount: Int { PreferenceModel.shared.comparisonCount }

    /// 从当前组（或全批）挑一对，进入二选一。
    func startPreferenceComparison() {
        guard preferencePair == nil else { return }
        let queue = Self.preferenceQueue(for: groups)
        guard !queue.isEmpty else {
            statusMessage = "当前没有可比较的照片对"
            return
        }
        preferenceQueue = queue
        preferenceTotal = queue.count
        preferenceCompleted = 0
        preferencePair = queue[0]
        statusMessage = "连续学习 \(queue.count) 组，按 Esc 随时结束"
    }

    func choosePreferred(_ record: ImageRecord) {
        guard let pair = preferencePair else { return }
        let loser = record === pair.0 ? pair.1 : pair.0
        guard record !== loser else { return }
        model.recordPreference(winner: record, loser: loser)
        preferenceCompleted += 1
        // recordPreference 会重算分组；先刷新快照，再让队列按最新记录校验。
        refresh()
        advancePreferenceQueue()
        statusMessage = preferencePair == nil
            ? "本轮学习完成（累计 \(model.preferenceCount) 次）"
            : "已学习 \(preferenceCompleted)/\(preferenceTotal)，累计 \(model.preferenceCount) 次"
    }

    func dismissPreferenceComparison() {
        preferencePair = nil
        preferenceQueue = []
        preferenceCompleted = 0
        preferenceTotal = 0
    }

    /// 选完当前对后，自动进入下一对；队列空了才关闭。
    /// 只在 MainActor 上调用，且调用前 `snapshot` 必须已是最新结果。
    private func advancePreferenceQueue() {
        if !preferenceQueue.isEmpty { preferenceQueue.removeFirst() }
        // 学习会触发重新分组，队列里冻结的旧对象可能已经不在当前结果里。
        // 逐对确认两张照片仍然有效，失效的直接跳过，避免弹出空图或死循环。
        let validIDs = Set(snapshot.records.map(ObjectIdentifier.init))
        while let next = preferenceQueue.first {
            if validIDs.contains(ObjectIdentifier(next.0)),
               validIDs.contains(ObjectIdentifier(next.1)),
               next.0 !== next.1 {
                preferencePair = next
                return
            }
            preferenceQueue.removeFirst()
        }
        preferencePair = nil
    }

    /// 每组最多取一对，避免同一组反复出现；全部组打乱后顺序学习。
    private static func preferenceQueue(for groups: [PhotoGroup]) -> [(ImageRecord, ImageRecord)] {
        groups
            .filter { $0.records.count > 1 && $0.id != 0 && !$0.isReviewBatch }
            .shuffled()
            .compactMap { PreferencePairing.pair(in: $0) }
    }

    // MARK: - 工作流导出

    func exportXMP() {
        guard let folder = snapshot.folder ?? folder else { return }
        do {
            let report = try XMPExporter.export(folder: folder, groups: snapshot.baseGroups, records: snapshot.records)
            statusBanner = "已写入 \(report.written) 个 XMP，跳过 \(report.skipped) 个"
        } catch {
            statusBanner = "XMP 导出失败：\(error.localizedDescription)"
        }
    }

    func exportSelectionList() {
        guard let folder = snapshot.folder ?? folder else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "选片清单.csv"
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SelectionExporter.writeCSV(url: url, groups: groups, records: snapshot.records)
            statusBanner = "选片清单已保存"
        } catch {
            statusBanner = "清单导出失败：\(error.localizedDescription)"
        }
    }

    func rateKeyboardTarget(_ rating: Int) {
        if let target = keyboardTargetRecord {
            setRating(rating, for: [target])
        } else if !selectedRecordIDs.isEmpty {
            setRating(rating, for: recordsForSelectedIDs)
        }
    }

    func rateSelectedPhotos(_ rating: Int) {
        guard !selectedRecordIDs.isEmpty else { return }
        setRating(rating, for: recordsForSelectedIDs)
    }

    var recordsForSelectedIDs: [ImageRecord] {
        snapshot.records.filter { selectedRecordIDs.contains(ObjectIdentifier($0)) && !$0.isCompanion }
    }

    func selectRecord(_ record: ImageRecord, modifiers: NSEvent.ModifierFlags = []) {
        let id = ObjectIdentifier(record)
        if modifiers.contains(.shift), let lastID = lastSelectedRecordID,
           let last = snapshot.records.first(where: { ObjectIdentifier($0) == lastID }),
           let group = selectedGroup {
            let ordered = group.sortedRecords
            if let from = ordered.firstIndex(where: { $0 === last }),
               let to = ordered.firstIndex(where: { $0 === record }) {
                let range = min(from, to)...max(from, to)
                selectedRecordIDs.formUnion(ordered[range].map(ObjectIdentifier.init))
                return
            }
        }
        if modifiers.contains(.command) {
            if selectedRecordIDs.contains(id) {
                selectedRecordIDs.remove(id)
            } else {
                selectedRecordIDs.insert(id)
            }
            lastSelectedRecordID = id
            return
        }
        selectedRecordIDs = [id]
        lastSelectedRecordID = id
    }

    func selectAllInGroup() {
        guard let group = selectedGroup else { return }
        selectedRecordIDs = Set(group.sortedRecords.filter { !$0.isCompanion }.map(ObjectIdentifier.init))
        lastSelectedRecordID = group.sortedRecords.first.map(ObjectIdentifier.init)
    }

    func clearSelection() {
        selectedRecordIDs.removeAll()
        lastSelectedRecordID = nil
    }

    func batchExcludeSelected() {
        let selected = recordsForSelectedIDs
        guard !selected.isEmpty else { return }
        exclusionUndoStack.append(contentsOf: selected.map {
            ExclusionUndoEntry(record: $0, wasExcluded: $0.isUserExcluded, previousGroupID: selectedGroupID)
        })
        withAnimation(.easeInOut(duration: 0.28)) {
            model.batchExclude(selected)
            refresh()
        }
        clearSelection()
    }

    func batchKeepSelected() {
        let selected = recordsForSelectedIDs
        guard !selected.isEmpty else { return }
        withAnimation(.easeInOut(duration: 0.32)) {
            model.batchKeep(selected)
            refresh()
        }
        clearSelection()
    }

    func clearGroupManualSelection() {
        guard let group = selectedGroup else { return }
        model.clearGroupManualSelection(group.originalRecords)
        refresh()
    }

    func focusNextUnprocessed() {
        guard let group = selectedGroup else { return }
        let ordered = group.sortedRecords.filter {
            !$0.isCompanion && !$0.isUserExcluded && !$0.isUserKept && !$0.isUserWinner
        }
        guard let current = keyboardTargetRecord else {
            hoveredRecord = nil
            focusedRecord = ordered.first
            return
        }
        let index = ordered.firstIndex(where: { $0 === current })
        let next = index.flatMap { ordered.indices.contains($0 + 1) ? ordered[$0 + 1] : nil }
            ?? ordered.first(where: { $0 !== current })
        if let next {
            hoveredRecord = nil
            focusedRecord = next
        }
    }

    var overviewRecords: [ImageRecord] {
        snapshot.records.filter { record in
            guard !record.isCompanion && record.isAnalyzed else { return false }
            let group = groups.first { group in
                group.records.contains { $0 === record }
            }
            return ReviewFilter.matches(record, group: group, filter)
        }
    }

    func selectOverviewRecord(_ record: ImageRecord, modifiers: NSEvent.ModifierFlags = []) {
        let id = ObjectIdentifier(record)
        if modifiers.contains(.shift), let lastID = lastSelectedRecordID,
           let last = overviewRecords.first(where: { ObjectIdentifier($0) == lastID }),
           let from = overviewRecords.firstIndex(where: { $0 === last }),
           let to = overviewRecords.firstIndex(where: { $0 === record }) {
            let range = min(from, to)...max(from, to)
            selectedRecordIDs.formUnion(overviewRecords[range].map(ObjectIdentifier.init))
            return
        }
        if modifiers.contains(.command) {
            if selectedRecordIDs.contains(id) {
                selectedRecordIDs.remove(id)
            } else {
                selectedRecordIDs.insert(id)
            }
            lastSelectedRecordID = id
        } else {
            selectedRecordIDs = [id]
            lastSelectedRecordID = id
        }
    }

    func toggleOverview() {
        showOverview.toggle()
        clearSelection()
    }

    func exitOverview() {
        guard showOverview else { return }
        showOverview = false
        clearSelection()
    }

    func selectAllOverview() {
        selectedRecordIDs = Set(overviewRecords.map(ObjectIdentifier.init))
        lastSelectedRecordID = overviewRecords.first.map(ObjectIdentifier.init)
    }

    func jumpToSelected() {
        guard let id = selectedRecordIDs.first ?? lastSelectedRecordID,
              let record = snapshot.records.first(where: { ObjectIdentifier($0) == id }),
              let group = groups.first(where: { group in
                  group.records.contains { $0 === record }
              }) else { return }
        showOverview = false
        clearSelection()
        selectedGroupID = group.id
        hoveredRecord = nil
        inspectedRecord = nil
        focusedRecord = record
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
            let groupIsComplete = group.originalRecords.allSatisfy { item in
                item.isCompanion || item.isUserExcluded || item.isUserKept || item.isUserWinner
                    || (group.id != 0 && item === group.winner)
            }
            let nextID = groupIsComplete ? nextGroupID : nil
            guard let nextID, self.groups.contains(where: { $0.id == nextID }) else { return }
            withAnimation(.snappy(duration: 0.32)) {
                self.selectedGroupID = nextID
                self.hoveredRecord = nil
                self.inspectedRecord = nil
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
        model.groupingProfile.sceneAdaptation = useSceneAdaptation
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
        let candidateIDs = Set(deletionCandidates.map(ObjectIdentifier.init))
        // 配对 JPG 会跟着 RAW 一起移入废纸篓，确认框里的数量必须把它们算进去，
        // 否则用户批准 N 张、实际删掉 N+M 张。
        return snapshot.records.filter { record in
            let isCandidate = record.isCompanion
                ? record.companionOf.map { candidateIDs.contains(ObjectIdentifier($0)) } ?? false
                : candidateIDs.contains(ObjectIdentifier(record))
            return isCandidate && FileManager.default.fileExists(atPath: record.url.path)
        }.count
    }

    var passedPhotoCount: Int {
        var passed = Set(groups
            .filter { $0.id != 0 }
            .reduce(into: Set<ObjectIdentifier>()) { result, group in
                guard !group.isReviewBatch else { return }
                guard !group.winner.isUserExcluded else { return }
                result.insert(ObjectIdentifier(group.winner))
            })
        snapshot.records
            // 用户明确保留或手动设为最佳的照片，即使仍属于某个重复组，也必须计入“通过”。
            .filter {
                !$0.isCompanion && ($0.isUserKept || $0.isUserWinner) && !$0.isUserExcluded
            }
            .forEach { passed.insert(ObjectIdentifier($0)) }
        return passed.count
    }

    /// 清理范围严格限定为未手动保留的红/黄标和重复组内非最佳照片。
    /// 无重复且未标记的单张照片不参与删除。
    private var deletionCandidates: [ImageRecord] {
        let duplicateBestByID = Dictionary(
            uniqueKeysWithValues: groups
                .filter { $0.id != 0 && !$0.isReviewBatch }
                .flatMap { group in
                    let best = group.recommendedWinner ?? group.winner
                    return group.originalRecords.map { (ObjectIdentifier($0), ObjectIdentifier($0) == ObjectIdentifier(best)) }
                }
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
