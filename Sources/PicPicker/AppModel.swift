import Foundation

final class AppModel: @unchecked Sendable {
    struct Snapshot {
        var stage: Stage
        var folder: URL?
        var threshold: Double
        var total: Int
        var completed: Int
        var currentName: String
        var startedAt: Date?
        var endedAt: Date?
        var records: [ImageRecord]
        var groups: [PhotoGroup]
        /// 初始像素分组成员固定不变，供 GUI 保留每组布局与组号。
        var baseGroups: [PhotoGroup]
        var summary: AnalysisSummary
        var applyReport: ApplyReport?
        var undoReport: UndoReport?
        var errorMessage: String?
        var progressNote: String
        var visionNote: String
        /// 人像分组这一步是否超过了 3 秒（界面据此提示 `--no-people`）。
        var peopleSlow: Bool
        var isPreview: Bool
        /// 本次扫描复用的磁盘缓存张数。
        var reusedFromDisk: Int
        /// 本次扫描是否回退到 Apple Vision（后端不可用/失败）。
        var visionFallback: Bool
    }

    private let lock = NSLock()
    private var stage: Stage = .menu
    private var folder: URL?
    private var threshold: Double
    private var total = 0
    private var completed = 0
    private var currentName = ""
    private var startedAt: Date?
    private var endedAt: Date?
    private var records: [ImageRecord] = []
    private var lastRecords: [ImageRecord] = []
    private var groups: [PhotoGroup] = []
    private var summary = AnalysisSummary()
    private var applyReport: ApplyReport?
    private var undoReport: UndoReport?
    private var errorMessage: String?
    private var progressNote = ""
    private var visionNote = ""
    /// 人像分组这一步用了多少秒；超过 3 秒时界面上会提示可以用 `--no-people` 跳过。
    private var peopleSeconds: Double = 0
    private var similarityIndex: SimilarityIndex?
    private var recomputeGeneration = 0
    /// 每次 start / cancel 递增；旧的 detached 分析任务靠它自行退出。
    private var runGeneration = 0
    private var baseGroups: [PhotoGroup] = []
    /// 跟随 RAW 改名的同名 JPG，不参与评分和分组。
    private var rawCompanions: [ImageRecord] = []
    /// 本次扫描从磁盘缓存复用的照片数，用于界面提示“增量扫描”。
    private var reusedFromDisk = 0
    var autoApply: Bool
    var jsonOutput: Bool
    var dryRun: Bool
    var preferRaw: Bool
    var cameraBlur: Bool
    /// 离线标定：把候选照片对的像素特征写到这里。
    var dumpPairsPath: String?
    var groupingProfile: GroupingProfile
    /// 本机视觉模型（OpenAI 兼容接口）；为 nil 时只用像素比对。
    var visionAssist: VisionAssist?
    /// 人像分组；关掉后 `--no-people` 不会再花时间在这里。
    var peopleClustering: Bool
    /// 参与选片的照片少于这个数时跳过人像分组：模型冷启动的开销在小批量上摊不薄。
    static let peopleMinimumPhotos = 30
    private var isPreview = false
    /// 分析期间持有系统活动断言，避免切到别的 App 后被 App Nap 降速或自动终止。
    /// 用计数而不是单个 token：并发 start/cancel 时不会重复 begin 或提前 end。
    private var backgroundActivityCount = 0
    private var backgroundActivityToken: NSObjectProtocol?

    init(
        threshold: Double,
        autoApply: Bool,
        jsonOutput: Bool = false,
        dryRun: Bool = false,
        preferRaw: Bool = false,
        cameraBlur: Bool = true,
        visionConfiguration: VisionConfiguration? = nil,
        dumpPairsPath: String? = nil,
        groupingProfile: GroupingProfile = .default,
        peopleClustering: Bool = true
    ) {
        self.threshold = threshold
        self.autoApply = autoApply
        self.jsonOutput = jsonOutput
        self.dryRun = dryRun
        self.preferRaw = preferRaw
        self.cameraBlur = cameraBlur
        self.visionAssist = visionConfiguration.map(VisionAssist.init(configuration:))
        self.dumpPairsPath = dumpPairsPath
        self.groupingProfile = groupingProfile
        self.peopleClustering = peopleClustering
    }

    func snapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(
            stage: stage,
            folder: folder,
            threshold: threshold,
            total: total,
            completed: completed,
            currentName: currentName,
            startedAt: startedAt,
            endedAt: endedAt,
            records: records,
            groups: groups,
            baseGroups: baseGroups,
            summary: summary,
            applyReport: applyReport,
            undoReport: undoReport,
            errorMessage: errorMessage,
            progressNote: progressNote,
            visionNote: visionNote,
            peopleSlow: peopleSeconds > 3,
            isPreview: isPreview,
            reusedFromDisk: reusedFromDisk,
            visionFallback: BackendClient.usedVisionFallback
        )
    }

    func setFolder(_ url: URL) {
        lock.lock()
        folder = url
        lastRecords = records
        persistedSessions = (try? reviewStateURLFor(url)
            .flatMap { try Data(contentsOf: $0) }
            .flatMap { try JSONDecoder().decode(PersistedSession.self, from: $0) }) ?? PersistedSession()
        stage = .scanning
        total = 0
        completed = 0
        currentName = ""
        progressNote = "正在扫描文件夹…"
        records = []
        groups = []
        rawCompanions = []
        summary = AnalysisSummary()
        similarityIndex = nil
        applyReport = nil
        undoReport = nil
        errorMessage = nil
        startedAt = Date()
        endedAt = nil
        lock.unlock()
    }

    private func reviewStateURLFor(_ folder: URL) -> URL? {
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PicPicker/sessions", isDirectory: true)
        let key = folder.standardizedFileURL.path
            .replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return support.appendingPathComponent("\(key).json")
    }

    func start(folder: URL) {
        BackendClient.resetFallbackFlag()
        setFolder(folder)
        beginBackgroundActivity()
        let generation: Int = mutateReturning {
            self.runGeneration += 1
            return self.runGeneration
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let scanned = try ImageScanner.scan(folder: folder)
                guard self.isCurrent(generation) else { return }
                var pairing: RawPairing.Split
                if self.preferRaw {
                    pairing = RawPairing.split(scanned)
                    pairing = Self.directoryIndependentPairing(scanned, pairing)
                } else {
                    pairing = RawPairing.Split(urls: scanned, companions: [:])
                }
                let urls = pairing.urls
                self.mutate {
                    self.total = scanned.count
                    self.progressNote = "共 \(scanned.count) 张图片"
                    self.stage = urls.isEmpty ? .reviewing : .analyzing
                    if urls.isEmpty {
                        self.endedAt = Date()
                    }
                }
                guard !urls.isEmpty else {
                    self.endBackgroundActivity()
                    return
                }

                let previous = self.mutateReturning { self.lastRecords }
                let diskCached = AnalysisCacheStore.shared.loadRecords(folder: folder)
                let mergedCache = Self.mergeCache(previous, diskCached)
                self.mutate {
                    self.reusedFromDisk = diskCached.count
                    self.progressNote = diskCached.isEmpty
                        ? "提取指纹 · 美学评分 · EXIF/ISO · 对焦/曝光 · 死黑死白"
                        : "增量扫描：复用 \(diskCached.count) 张上次结果"
                }
                let analyzed = await ImageAnalyzer.analyzeAll(
                    urls: urls,
                    cached: mergedCache,
                    root: folder,
                    progressCache: { snapshot in
                        AnalysisCacheStore.shared.save(folder: folder, records: snapshot)
                    }
                ) { completed, name in
                    self.mutate {
                        guard self.runGeneration == generation else { return }
                        self.completed = completed
                        self.currentName = name
                    }
                }
                guard self.isCurrent(generation) else { return }
                AnalysisCacheStore.shared.save(folder: folder, records: analyzed, force: true)

                await self.reviewDocumentFlags(analyzed)
                guard self.isCurrent(generation) else { return }

                self.mutate {
                    self.stage = .grouping
                    self.progressNote = "正在计算相似度并分组…"
                    self.currentName = ""
                }

                for record in analyzed {
                    record.relativeDirectory = relativeDirectory(of: record.url, in: folder)
                    if let sequence = parseFilenameSequence(record.originalName) {
                        record.sequenceNumber = sequence.number
                        record.sequenceKey = "\(record.relativeDirectory)|\(sequence.prefix)"
                    }
                    // 关闭 App 再打开时恢复人工选择（按相对路径 + 大小 + 修改时间校验）。
                    if let entry = self.restoredEntry(for: record) {
                        record.isUserExcluded = entry.excluded
                        record.isUserKept = entry.kept
                        record.isUserWinner = entry.winner
                        record.rating = entry.rating
                    }
                }
                let ordered = analyzed.sorted { naturalCompare($0.sortKey, $1.sortKey) }

                let byStem = Dictionary(grouping: ordered) {
                    $0.url.deletingPathExtension().lastPathComponent.lowercased()
                }
                for members in byStem.values where members.count > 1 {
                    for record in members {
                        let others = members.filter { $0 !== record }
                        let sameBase = others.first {
                            $0.url.deletingLastPathComponent().standardizedFileURL
                                == record.url.deletingLastPathComponent().standardizedFileURL
                        }
                        let candidate = sameBase ?? others.first
                        record.relatedFileName = candidate.map { relativePath(of: $0.url, in: folder) }
                    }
                }

                let candidates = ordered.filter { $0.isAnalyzed && !$0.isExcludedFromPicking }
                let judgeable = candidates.filter { record in
                    guard record.luminanceStd >= Preprocess.blurMinimumDetail,
                          record.sharpnessRaw >= Preprocess.blurMinimumRaw else {
                        return false
                    }
                    if record.faceCount > 0, (record.faceQuality ?? 0) > 0.5 {
                        return false
                    }
                    return true
                }
                let focusMedian = median(judgeable.map(\.sharpnessRaw))
                // 不同机型/镜头的锐度口径不同，按同机型同镜头的样本单独取中位数；
                // 样本太少时退回全批中位数，结果更稳定。
                var cameraMedians: [String: Double] = [:]
                if self.cameraBlur {
                    for (key, members) in Dictionary(grouping: judgeable, by: \.calibrationGroup)
                    where members.count >= 8 {
                        cameraMedians[key] = median(members.map(\.sharpnessRaw))
                    }
                }
                let judgeableIDs = Set(judgeable.map(ObjectIdentifier.init))
                for record in candidates {
                    guard judgeableIDs.contains(ObjectIdentifier(record)) else { continue }
                    let base = cameraMedians[record.calibrationGroup] ?? focusMedian
                    record.isBlurry = record.sharpnessRaw
                        < min(base * Preprocess.blurRelativeCutoff, Preprocess.blurRawCap)
                }

                let pickable = candidates.filter { !$0.isBlurry }
                // 人像分组放在分组之后：只对还留在选片里的照片做，且不挡后面的流程。
                // 失败、旧系统、或 `--no-people` 时整段跳过，耗时完全不变。
                var peopleOutcome: PeopleGrouper.Outcome?
                if self.peopleClustering, pickable.count >= Self.peopleMinimumPhotos {
                    let peopleClock = Date()
                    self.mutate {
                        self.progressNote = "正在识别人像…"
                    }
                    let result = await PeopleGrouper(
                        home: FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent(".cache/picpicker/people", isDirectory: true)
                    ).analyze(pickable) { completed, total in
                        self.mutate {
                            self.progressNote = "正在识别人像 \(completed)/\(total)…"
                        }
                    }
                    peopleOutcome = result.outcome
                    let peopleSeconds = Date().timeIntervalSince(peopleClock)
                    self.mutate {
                        self.peopleSeconds = peopleSeconds
                    }
                    if let note = result.note {
                        self.mutate {
                            self.visionNote = self.visionNote.isEmpty
                                ? note
                                : "\(self.visionNote) · \(note)"
                        }
                    }
                }
                let index = SimilarityIndex(records: pickable, profile: groupingProfile)
                var grouped = index.groups(threshold: self.currentThreshold)
                if let dumpPath = self.dumpPairsPath {
                    let rows = index.calibrationRows(threshold: self.currentThreshold, root: folder)
                    let header = "root\tdist\thash\tgap\tluma\tedge\tcolor\tlocal\tgrouped\ta\tb\tburst"
                    let text = ([header] + rows).joined(separator: "\n") + "\n"
                    try? text.write(toFile: dumpPath, atomically: true, encoding: .utf8)
                }
                let currentThreshold = self.currentThreshold
                if let assist = self.visionAssist, assist.configuration.verifiesPairs {
                    let pending = index.grayBandPairs(threshold: currentThreshold)
                    if !pending.isEmpty {
                        let pairs = pending.map {
                            VisionPair(key: $0.key, lhs: $0.lhs, rhs: $0.rhs)
                        }
                        self.mutate {
                            self.progressNote = "视觉模型复核 \(pairs.count) 对拿不准的照片…"
                        }
                        let outcome = await assist.verify(pairs: pairs) { done, total in
                            self.mutate {
                                self.progressNote = "视觉模型复核 \(done)/\(total) 对照片…"
                            }
                        }
                        let note = Self.visionNoteText(outcome, endpoint: assist.endpointDescription)
                        self.mutate {
                            self.visionNote = self.visionNote.isEmpty
                                ? note
                                : "\(self.visionNote) · \(note)"
                        }
                        if !outcome.verdicts.isEmpty {
                            grouped = index.groups(
                                threshold: currentThreshold,
                                verdicts: outcome.verdicts
                            )
                        }
                    }
                }
                let companions = self.makeCompanions(
                    for: ordered,
                    pairing: pairing.companions,
                    folder: folder
                )
                _ = FileActions.plannedNames(for: grouped, companions: companions)

                let analyzedCount = ordered.filter { $0.isAnalyzed }.count
                let isoFlagged = ordered.filter { $0.isHighISOJPG }.count
                let blurry = ordered.filter { $0.isBlurry }.count
                var nextSummary = AnalysisSummary()
                nextSummary.totalFound = scanned.count
                nextSummary.analyzed = analyzedCount
                nextSummary.skipped = analyzed.count - analyzedCount
                nextSummary.rawCompanions = companions.count
                nextSummary.deadBlack = ordered.filter { $0.isDeadBlack }.count
                nextSummary.deadWhite = ordered.filter { $0.isDeadWhite }.count
                nextSummary.isoFlagged = isoFlagged
                nextSummary.redFlagged = ordered.filter { $0.isExcludedFromPicking }.count
                nextSummary.yellowFlagged = ordered.filter {
                    $0.isAnalyzed && !$0.isExcludedFromPicking && $0.hasYellowFlag
                }.count
                nextSummary.blurry = blurry
                nextSummary.pickable = pickable.count
                nextSummary.people = peopleOutcome?.people ?? 0
                nextSummary.groups = grouped.count
                nextSummary.groupedPhotos = grouped.reduce(0) { $0 + $1.records.count }

                guard self.isCurrent(generation) else { return }
                self.mutate {
                    self.lastRecords = self.records
                    guard self.runGeneration == generation else { return }
                    self.records = ordered + companions
                    self.similarityIndex = index
                    self.baseGroups = grouped
                    self.groups = self.refine(groups: grouped)
                    self.summary = nextSummary
                    self.rawCompanions = companions
                    self.stage = .reviewing
                    self.endedAt = Date()
                    self.progressNote = ""
                }
                self.endBackgroundActivity()
                ProjectStore.update(
                    folder: folder,
                    records: ordered + companions,
                    groups: grouped,
                    stage: "reviewing"
                )

                if self.autoApply {
                    self.beginApply(preview: false)
                }
                if let remote = self.visionAssist, remote.configuration.reviewsAtReview {
                    let base = self.mutateReturning { (self.records, self.refine(groups: self.baseGroups)) }
                    _ = await remote.suggest(in: base.0, groups: base.1) { completed, total in
                        self.mutate {
                            self.visionNote = "本地视觉建议 \(completed)/\(total)…"
                        }
                    }
                }
            } catch {
                // 旧任务失败时也要释放自己持有的活动断言，否则会一直阻止 App Nap。
                self.endBackgroundActivity()
                guard self.isCurrent(generation) else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    /// 跨目录的 RAW+JPG：一张照片不能同时作为两张照片的伴随文件。
    /// 只有同名组合唯一时配对，照片本身仍全部参与分析，避免丢片或漏组。
    private static func directoryIndependentPairing(_ urls: [URL], _ existing: RawPairing.Split) -> RawPairing.Split {
        var companions = existing.companions
        let existingPairs = Set(existing.companions.values.flatMap { $0 })
        let byDirectoryBase = Dictionary(grouping: urls) { url in
            url.deletingPathExtension().lastPathComponent.lowercased()
        }
        for members in byDirectoryBase.values {
            guard !members.contains(where: { existingPairs.contains($0) }) else { continue }
            let raws = members.filter { ImageRecord.rawExtensions.contains($0.pathExtension.lowercased()) }
            let jpegs = members.filter { ImageRecord.jpegExtensions.contains($0.pathExtension.lowercased()) }
            guard raws.count == 1, jpegs.count == 1,
                  let raw = raws.first, let jpeg = jpegs.first,
                  raw.deletingLastPathComponent().standardizedFileURL
                    != jpeg.deletingLastPathComponent().standardizedFileURL else { continue }
            companions[raw.standardizedFileURL.path] = [jpeg]
        }
        return RawPairing.Split(urls: urls, companions: companions)
    }

    /// 内存缓存优先；磁盘缓存只补内存里没有、或内存结果已过期的照片。
    private static func mergeCache(_ memory: [ImageRecord], _ disk: [ImageRecord]) -> [ImageRecord] {
        var merged = Dictionary(memory.map { ($0.url.standardizedFileURL.path, $0) },
                                uniquingKeysWith: { first, _ in first })
        for record in disk where merged[record.url.standardizedFileURL.path] == nil {
            merged[record.url.standardizedFileURL.path] = record
        }
        return Array(merged.values)
    }

    func cancel() {
        endBackgroundActivity()
        mutate {
            runGeneration += 1
            stage = .menu
            progressNote = ""
            currentName = ""
            completed = 0
            endedAt = Date()
        }
    }

    private func isCurrent(_ generation: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return runGeneration == generation
    }

    private func mutateReturning<T>(_ block: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return block()
    }

    func setThreshold(_ value: Double) {
        let next = min(0.60, max(0.10, value))
        lock.lock()
        let changed = abs(next - threshold) > 0.0001
        threshold = next
        if changed { recomputeGeneration += 1 }
        let generation = recomputeGeneration
        let index = similarityIndex
        lock.unlock()
        guard changed, let index else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let grouped = index.groups(threshold: next)
            self.mutate {
                guard self.recomputeGeneration == generation else { return }
                self.baseGroups = grouped
                self.groups = self.refine(groups: grouped)
                self.summary.groups = self.groups.count
                self.summary.groupedPhotos = self.groups.reduce(0) { $0 + $1.records.count }
            }
        }
    }

    func adjustThreshold(by delta: Double) {
        lock.lock()
        let next = min(0.60, max(0.10, threshold + delta))
        guard abs(next - threshold) > 0.0001 else {
            lock.unlock()
            return
        }
        threshold = next
        recomputeGeneration += 1
        let generation = recomputeGeneration
        let index = similarityIndex
        let nextThreshold = next
        lock.unlock()

        guard let index else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let grouped = index.groups(threshold: nextThreshold)
            _ = FileActions.plannedNames(for: grouped)
            self.mutate {
                guard self.recomputeGeneration == generation else { return }
                self.baseGroups = grouped
                self.groups = self.refine(groups: grouped)
                self.summary.groups = self.groups.count
                self.summary.groupedPhotos = self.groups.reduce(0) { $0 + $1.records.count }
            }
        }
    }

    func recomputeWithCurrentThreshold() {
        lock.lock()
        recomputeGeneration += 1
        let generation = recomputeGeneration
        let index = similarityIndex
        let value = threshold
        lock.unlock()
        guard let index else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let grouped = index.groups(threshold: value)
            guard let self else { return }
            self.mutate {
                guard self.recomputeGeneration == generation else { return }
                self.baseGroups = grouped
                self.groups = self.refine(groups: grouped)
                self.summary.groups = self.groups.count
                self.summary.groupedPhotos = self.groups.reduce(0) { $0 + $1.records.count }
            }
        }
    }

    /// 只保留仍是选定最佳的成员标记，避免排除后最佳被钉在已隐藏的照片上。
    private func refine(groups: [PhotoGroup]) -> [PhotoGroup] {
        let index = similarityIndex
        let refined = GroupEditor.refine(groups: groups) { lhs, rhs in
            index?.distance(between: lhs, and: rhs)
        }
        for group in refined {
            for companion in rawCompanions where companion.companionOf === group.winner {
                companion.groupID = group.id
            }
        }
        var result = refined
        for offset in result.indices {
            let memberIDs = Set(result[offset].originalRecords.map(ObjectIdentifier.init))
            if let original = groups.first(where: { group in
                !memberIDs.isDisjoint(with: group.records.map(ObjectIdentifier.init))
            }) {
                result[offset].burstAnalysis = original.burstAnalysis
                result[offset].recommendedWinner = original.recommendedWinner ?? original.winner
            }
        }
        _ = FileActions.plannedNames(for: result, companions: rawCompanions)
        return result
    }

    /// 把 RAW 的配对 JPG 建成跟随记录：继承排序位置与组号，但自己不参与选片。
    private func makeCompanions(
        for ordered: [ImageRecord],
        pairing: [String: [URL]],
        folder: URL
    ) -> [ImageRecord] {
        var companions: [ImageRecord] = []
        for record in ordered {
            guard let urls = pairing[record.url.standardizedFileURL.path] else { continue }
            for url in urls {
                let companion = ImageRecord(url: url)
                companion.relativeDirectory = relativeDirectory(of: url, in: folder)
                companion.companionOf = record
                companions.append(companion)
            }
        }
        return companions.sorted { naturalCompare($0.sortKey, $1.sortKey) }
    }

    private func regenerateGroups() {
        groups = refine(groups: baseGroups)
        summary.groups = groups.count
        summary.groupedPhotos = groups.reduce(0) { $0 + $1.records.count }
    }

    func setExcluded(_ record: ImageRecord, excluded: Bool) {
        mutate {
            record.isUserExcluded = excluded
            if excluded {
                record.isUserWinner = false
                record.isUserKept = false
            }
            recordPersisted([record])
            regenerateGroups()
        }
        savePersistedSessions()
    }

    func keep(_ record: ImageRecord, additive: Bool = false) {
        mutate {
            record.isUserKept = true
            record.isUserExcluded = false
            // `keep` 用于红黄标/批量页的“这张要留”，不是“设为组内唯一最佳”。
            // 以前会把同组其他照片的 isUserWinner 全部清掉，导致手动保留后
            // 其余照片变成非最佳而被清理。这里只标记当前照片，不改动组内选择。
            if !additive {
                record.isUserWinner = false
            }
            recordPersisted([record])
            regenerateGroups()
        }
        savePersistedSessions()
    }

    func setWinner(_ record: ImageRecord, additive: Bool = false) {
        mutate {
            guard let group = groups.first(where: { group in
                group.records.contains { $0 === record }
            }) else {
                return
            }
            if additive {
                record.isUserWinner.toggle()
            } else {
                for member in group.records {
                    member.isUserWinner = member === record
                }
            }
            record.isUserExcluded = false
            recordPersisted([record])
            regenerateGroups()
        }
        savePersistedSessions()
    }

    func rotateWinner(of group: PhotoGroup, forward: Bool) {
        mutate {
            let sorted = group.sortedRecords
            guard sorted.count > 1 else { return }
            let current = sorted.firstIndex { $0 === group.winner } ?? 0
            let offset = forward ? 1 : -1
            let next = sorted[(current + offset + sorted.count) % sorted.count]
            for member in sorted {
                member.isUserWinner = member === next
                member.isUserExcluded = false
            }
            regenerateGroups()
        }
    }

    func skipGroup(_ group: PhotoGroup) {
        mutate {
            for member in group.records {
                member.isUserExcluded = true
                member.isUserWinner = false
            }
            recordPersisted(group.records)
            regenerateGroups()
        }
        savePersistedSessions()
    }

    func resetManualSelections() {
        mutate {
            for record in records {
                record.isUserExcluded = false
                record.isUserWinner = false
                record.isUserKept = false
            }
            recordPersisted(records)
            regenerateGroups()
        }
        savePersistedSessions()
    }

    func setRating(_ record: ImageRecord, to rating: Int) {
        mutate {
            record.rating = min(5, max(0, rating))
            recordPersisted([record])
        }
        savePersistedSessions()
    }

    func setRating(_ records: [ImageRecord], to rating: Int) {
        mutate {
            for record in records {
                record.rating = min(5, max(0, rating))
            }
            recordPersisted(records)
        }
        savePersistedSessions()
    }

    /// 偏好学习：记录一次“我更喜欢哪张”，并立即重新打分。
    func recordPreference(winner: ImageRecord, loser: ImageRecord) {
        PreferenceModel.shared.record(winner: winner, loser: loser)
        mutate {
            for record in records where record.isAnalyzed && !record.isCompanion {
                guard let group = baseGroups.first(where: { group in
                    group.records.contains { $0 === record }
                }) else { continue }
                let maxSharpness = group.records.map(\.sharpnessRaw).max() ?? 0
                let relative = maxSharpness > 0
                    ? clamp(sqrt(record.sharpnessRaw / maxSharpness))
                    : record.sharpness
                var breakdown = Scoring.evaluate(
                    record,
                    scene: record.scene,
                    relativeSharpness: relative,
                    personal: PreferenceModel.shared.score(for: record)
                )
                if record.isUtility {
                    breakdown.final = max(0, breakdown.final - 15)
                }
                record.breakdown = breakdown
                record.objectiveScore = breakdown.objective
                record.sceneFitScore = breakdown.sceneFit
                record.personalScore = breakdown.personal
                record.score = clamp(breakdown.final / 100)
                record.selectionScore = record.score
            }
            regenerateGroups()
        }
        savePersistedSessions()
    }

    var preferenceCount: Int {
        PreferenceModel.shared.comparisonCount
    }

    func batchExclude(_ records: [ImageRecord]) {
        mutate {
            for record in records {
                record.isUserExcluded = true
                record.isUserWinner = false
                record.isUserKept = false
            }
            recordPersisted(records)
            regenerateGroups()
        }
        savePersistedSessions()
    }

    func batchKeep(_ records: [ImageRecord]) {
        mutate {
            for record in records {
                record.isUserExcluded = false
                record.isUserKept = true
            }
            recordPersisted(records)
            regenerateGroups()
        }
        savePersistedSessions()
    }

    func clearGroupManualSelection(_ records: [ImageRecord]) {
        mutate {
            for record in records {
                record.isUserExcluded = false
                record.isUserWinner = false
                record.isUserKept = false
            }
            recordPersisted(records)
            regenerateGroups()
        }
        savePersistedSessions()
    }

    private struct PersistedEntry: Codable {
        var excluded = false
        var kept = false
        var winner = false
        var rating = 0
        var sourcePath = ""
        var size: Int64 = 0
        var modified: Double = 0
    }

    private struct PersistedSession: Codable {
        var entries: [String: PersistedEntry] = [:]
    }

    private var persistedSessions = PersistedSession()

    private var reviewStateURL: URL? {
        guard let folder else { return nil }
        let support = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PicPicker/sessions", isDirectory: true)
        let key = folder.standardizedFileURL.path
            .replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return support.appendingPathComponent("\(key).json")
    }

    /// 图片大小或修改时间变了才恢复人工状态；只按文件名匹配会把同名新照片误当成旧照片。
    private func restoredEntry(for record: ImageRecord) -> PersistedEntry? {
        let path = record.relativeDirectory.isEmpty
            ? record.originalName
            : "\(record.relativeDirectory)/\(record.originalName)"
        let values = try? record.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        guard let entry = persistedSessions.entries[path],
              entry.size == size,
              abs(entry.modified - modified) < 0.001 else { return nil }
        return entry
    }

    private func savePersistedSessions() {
        guard let url = reviewStateURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(persistedSessions).write(to: url, options: .atomic)
        } catch {
            visionNote = "人工审阅状态保存失败：\(error.localizedDescription)"
        }
    }

    private func recordPersisted(_ records: [ImageRecord]) {
        for record in records where !record.isCompanion {
            persistedSessions.entries[record.sortKey] = persistedEntry(record)
        }
    }

    private func persistedEntry(_ record: ImageRecord) -> PersistedEntry {
        let values = try? record.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return PersistedEntry(
            excluded: record.isUserExcluded,
            kept: record.isUserKept,
            winner: record.isUserWinner,
            rating: record.rating,
            sourcePath: record.relativeDirectory.isEmpty
                ? record.originalName
                : "\(record.relativeDirectory)/\(record.originalName)",
            size: Int64(values?.fileSize ?? 0),
            modified: values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        )
    }

    func beginApply(preview: Bool) {
        lock.lock()
        guard stage == .reviewing else {
            lock.unlock()
            return
        }
        let flaggedCount = records.filter {
            !$0.isUserExcluded && !$0.isUserKept
                && ($0.isExcludedFromPicking || $0.isBlurry || $0.hasYellowFlag)
        }.count
        guard !groups.isEmpty || flaggedCount > 0 else {
            stage = .finished
            endedAt = Date()
            isPreview = false
            applyReport = nil
            lock.unlock()
            return
        }
        let folder = self.folder
        let groups = self.groups
        let records = self.records
        stage = .applying
        let usePreview = preview || dryRun
        isPreview = usePreview
        progressNote = usePreview ? "正在生成试运行计划…" : "正在重命名并写入 Finder 标签…"
        lock.unlock()

        guard let folder else { return }
        if usePreview {
            let report = FileActions.preview(groups: groups, records: records)
            mutate {
                self.applyReport = report
                self.stage = .finished
                self.endedAt = Date()
                self.progressNote = ""
            }
            return
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let report = try FileActions.apply(
                    groups: groups,
                    folder: folder,
                    records: records
                )
                self.mutate {
                    self.applyReport = report
                    self.stage = .finished
                    self.endedAt = Date()
                    self.progressNote = ""
                }
            } catch {
                self.fail("执行失败: \(error.localizedDescription)")
            }
        }
    }

    func undoLast(folder: URL) {
        mutate {
            self.stage = .applying
            self.folder = folder
            self.progressNote = "正在撤销上一次重命名…"
        }

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let report = try FileActions.undo(folder: folder)
                self.mutate {
                    self.undoReport = report
                    self.stage = .finished
                    self.endedAt = Date()
                    self.progressNote = ""
                }
            } catch {
                self.fail("撤销失败: \(error.localizedDescription)")
            }
        }
    }

    func fail(_ message: String) {
        mutate {
            self.stage = .failed(message)
            self.errorMessage = message
            self.endedAt = Date()
            self.progressNote = ""
        }
    }

    /// 用视觉模型复核“文档/截图”红标；只有模型确认是屏幕/文档的才保留红标。
    private func reviewDocumentFlags(_ analyzed: [ImageRecord]) async {
        guard let assist = visionAssist else { return }
        let flagged = analyzed.filter { record in
            record.redReasons.contains { $0.hasPrefix("文档/截图") }
        }
        guard !flagged.isEmpty else { return }

        self.mutate {
            self.progressNote = "视觉模型复核 \(flagged.count) 张文档/截图判定…"
        }
        let review = await assist.reviewDocumentFlags(flagged) { done, total in
            self.mutate {
                self.progressNote = "视觉模型复核文档判定 \(done)/\(total)…"
            }
        }
        self.mutate {
            var cleared = 0
            for record in flagged where review.realScene.contains(ObjectIdentifier(record)) {
                record.redReasons.removeAll { $0.hasPrefix("文档/截图") }
                record.isDocument = false
                cleared += 1
            }
            var text = "文档/截图复核：撤销 \(cleared) 张、保留 \(review.confirmed) 张"
            if review.failed > 0 {
                text += "、\(review.failed) 张无响应"
            }
            self.visionNote = text
        }
    }

    private static func visionNoteText(_ outcome: VisionOutcome, endpoint: String) -> String {
        let confirmed = outcome.verdicts.values.filter { $0 }.count
        let rejected = outcome.verdicts.count - confirmed
        var text = "视觉模型复核 \(outcome.attempted) 对：确认 \(confirmed)、否决 \(rejected)"
        if outcome.uncertain > 0 {
            text += "、\(outcome.uncertain) 对结论不一致（按像素判定）"
        }
        if outcome.failed > 0 {
            text += "、\(outcome.failed) 对无响应（检查 \(endpoint)）"
        }
        if outcome.truncated {
            text += "，已达调用上限"
        }
        return text
    }

    private var currentThreshold: Double {
        lock.lock()
        defer { lock.unlock() }
        return threshold
    }

    private func mutate(_ block: () -> Void) {
        lock.lock()
        block()
        lock.unlock()
    }

    private func beginBackgroundActivity() {
        lock.lock()
        defer { lock.unlock() }
        backgroundActivityCount += 1
        guard backgroundActivityCount == 1 else { return }
        backgroundActivityToken = ProcessInfo.processInfo.beginActivity(
            options: [
                .userInitiated,
                .idleSystemSleepDisabled,
                .automaticTerminationDisabled,
                .suddenTerminationDisabled
            ],
            reason: "PicPicker 正在分析照片"
        )
    }

    private func endBackgroundActivity() {
        lock.lock()
        defer { lock.unlock() }
        guard backgroundActivityCount > 0 else { return }
        backgroundActivityCount -= 1
        guard backgroundActivityCount == 0, let token = backgroundActivityToken else { return }
        ProcessInfo.processInfo.endActivity(token)
        backgroundActivityToken = nil
    }
}
