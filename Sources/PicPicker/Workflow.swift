import Foundation

/// 只写 sidecar，不碰原始 RAW/JPG。文件名沿用原文件名 + `.xmp`。
enum XMPExporter {
    struct Report {
        var written = 0
        var skipped = 0
        var failures: [String] = []
    }

    static func export(
        folder: URL,
        groups: [PhotoGroup],
        records: [ImageRecord]
    ) throws -> Report {
        var report = Report()
        let bestIDs = Set(groups.filter { $0.id != 0 && !$0.isReviewBatch }
            .map { ObjectIdentifier($0.recommendedWinner ?? $0.winner) })

        for record in records where !record.isCompanion && record.isAnalyzed {
            let isBest = bestIDs.contains(ObjectIdentifier(record))
            let rating = record.rating > 0
                ? record.rating
                : (isBest ? 5 : (record.isUserExcluded ? 1 : 3))
            let label = isBest ? "Green" : (record.isUserExcluded ? "Red" : "Yellow")
            let xmp = document(for: record, rating: rating, label: label)
            let target = record.url.deletingPathExtension().appendingPathExtension("xmp")
            // 已有第三方 XMP（用户在 Lightroom 里改过）时不覆盖，避免误删别人写的元数据。
            if FileManager.default.fileExists(atPath: target.path) {
                let existing = (try? String(contentsOf: target, encoding: .utf8)) ?? ""
                if !existing.contains("picpicker:") {
                    report.skipped += 1
                    report.failures.append("\(record.originalName): 已存在非 PicPicker 的 XMP，跳过")
                    continue
                }
            }
            // RAW 与 JPG 同名时，JPG 的 sidecar 会覆盖 RAW 的；只给每组最佳/RAW 写。
            if record.isJPG, records.contains(where: {
                $0 !== record
                    && $0.url.deletingPathExtension().standardizedFileURL
                        == record.url.deletingPathExtension().standardizedFileURL
                    && $0.isRaw
            }) {
                report.skipped += 1
                continue
            }
            do {
                // 先写临时文件再原子替换：中途崩溃不会留下半截 sidecar。
                try xmp.write(to: target, atomically: true, encoding: .utf8)
                report.written += 1
            } catch {
                report.failures.append("\(record.originalName): \(error.localizedDescription)")
            }
        }
        return report
    }

    private static func document(for record: ImageRecord, rating: Int, label: String) -> String {
        let date = record.captureDate.map { iso.string(from: $0) } ?? ""
        return """
        <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
            xmlns:xmp="http://ns.adobe.com/xap/1.0/"
            xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
            xmlns:picpicker="https://github.com/tristan747/PicPicker/ns/1.0/">
           <xmp:Rating>\(rating)</xmp:Rating>
           <xmp:Label>\(label)</xmp:Label>
           <xmp:CreateDate>\(Self.xmlEscape(date))</xmp:CreateDate>
           <photoshop:Instructions>PicPicker 选片</photoshop:Instructions>
           <picpicker:Score>\(String(format: "%.3f", record.score))</picpicker:Score>
           <picpicker:Objective>\(String(format: "%.1f", record.objectiveScore))</picpicker:Objective>
           <picpicker:Scene>\(Self.xmlEscape(record.scene.displayName))</picpicker:Scene>
           <picpicker:Personal>\(record.personalScore.map { String(format: "%.1f", $0) } ?? "untrained")</picpicker:Personal>
          </rdf:Description>
         </rdf:RDF>
        </x:xmpmeta>
        <?xpacket end="w"?>
        """
    }

    /// XML 特殊字符转义：文件名/相机名等用户可控文本不能直接进 XMP。
    private static func xmlEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static let iso: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

enum SelectionExporter {
    static func writeCSV(url: URL, groups: [PhotoGroup], records: [ImageRecord]) throws {
        let best = Dictionary(uniqueKeysWithValues: groups
            .filter { $0.id != 0 && !$0.isReviewBatch }
            .map { (ObjectIdentifier($0.winner), $0.id) })
        var lines = ["路径,组号,是否最佳,评分,客观分,个人分,场景,星级,排除,相机,镜头,ISO,快门"]
        for record in records where !record.isCompanion {
            let groupID = best[ObjectIdentifier(record)] ?? 0
            let fields = [
                record.sortKey,
                "\(groupID)",
                groupID > 0 ? "yes" : "",
                String(format: "%.3f", record.score),
                String(format: "%.1f", record.objectiveScore),
                record.personalScore.map { String(format: "%.1f", $0) } ?? "",
                record.scene.displayName,
                "\(record.rating)",
                record.isUserExcluded ? "yes" : "",
                record.camera ?? "",
                record.lens ?? "",
                record.iso.map(String.init) ?? "",
                record.shutterSeconds.map { String(format: "%.5f", $0) } ?? ""
            ]
            lines.append(fields.map(csvEscape).joined(separator: ","))
        }
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// CSV 转义：引号、逗号、换行之外，还要防公式注入。
    /// 以 `= + - @ \t \r` 开头的单元格在 Excel/Numbers 里会被当成公式，
    /// 文件名/相机名等用户可控文本必须前缀一个单引号中和掉。
    /// 同时用于首列路径：文件名可能以 `=` 开头，Excel 会把整格当公式。
    static func csvEscape(_ value: String) -> String {
        var safe = value.replacingOccurrences(of: "\r", with: "")
        safe = safe.replacingOccurrences(of: "\t", with: " ")
        let needsQuote = safe.contains(",") || safe.contains("\"") || safe.contains("\n")
        if safe.isEmpty { return "" }
        let dangerousPrefix = ["=", "+", "-", "@"]
        if let first = safe.first, dangerousPrefix.contains(String(first)) {
            safe = "'" + safe
        }
        guard needsQuote else { return safe }
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// V11：HTML 选片报告。带分组概览、每张的评分/技术指标/理由与图片路径，
    /// 可直接在浏览器打开，供交付或回看。不引用外链，纯自包含。
    static func writeHTMLReport(
        url: URL,
        groups: [PhotoGroup],
        records: [ImageRecord],
        folder: URL
    ) throws {
        var html = """
        <!DOCTYPE html>
        <html lang="zh-CN"><head><meta charset="utf-8">
        <title>PicPicker 选片报告</title>
        <style>
        body{font-family:-apple-system,"PingFang SC",sans-serif;margin:32px;color:#1c1c1e;}
        h1{font-size:20px;} h2{font-size:16px;margin-top:28px;border-bottom:1px solid #e5e5e7;padding-bottom:6px;}
        table{border-collapse:collapse;width:100%;font-size:13px;}
        th,td{border:1px solid #e5e5e7;padding:5px 8px;text-align:left;vertical-align:top;}
        th{background:#f5f5f7;}
        .group{margin:20px 0;}
        .muted{color:#8a8a8e;}
        .tag{display:inline-block;padding:1px 6px;border-radius:4px;font-size:12px;margin-right:4px;}
        .red{background:#ffd5d5;} .yellow{background:#fff3cd;} .green{background:#d4f0c0;}
        </style></head><body>
        """
        html += "<h1>PicPicker 选片报告</h1>"
        html += "<p class=\"muted\">文件夹：\(htmlEscape(folder.lastPathComponent))</p>"
        let keepCount = records.filter { !$0.isUserExcluded && !$0.isExcludedFromPicking }.count
        html += "<p>共 \(records.count) 张 · 建议保留 \(keepCount) 张 · 重复组 \(groups.filter { $0.id != 0 && !$0.isReviewBatch }.count) 个</p>"
        html += "<table><tr><th>路径</th><th>组</th><th>角色</th><th>评分</th><th>客观</th><th>场景</th><th>星级</th><th>说明</th></tr>"
        for record in records where !record.isCompanion {
            let groupID = groups.first { $0.records.contains { $0 === record } }?.id ?? 0
            let role = groupID > 0 && groups.first { $0.id == groupID }?.winner === record ? "最佳" : (groupID > 0 ? "重复" : "")
            let reasons = record.redReasonText.isEmpty ? record.yellowReasonText : record.redReasonText
            html += "<tr><td>\(htmlEscape(record.sortKey))</td><td>\(groupID)</td><td>\(role)</td><td>\(String(format: "%.2f", record.score * 100))</td><td>\(String(format: "%.1f", record.objectiveScore))</td><td>\(record.scene.displayName)</td><td>\(record.rating)</td><td>\(htmlEscape(reasons))</td></tr>"
        }
        html += "</table></body></html>\n"
        try html.write(to: url, atomically: true, encoding: .utf8)
    }

    /// V11：集合导出清单（Markdown）。按连拍组、人物、场景把选片结果分组列出，
    /// 便于建立集合或导入 Lightroom。只输出路径与角色，不改原文件。
    static func writeCollections(
        url: URL,
        groups: [PhotoGroup],
        records: [ImageRecord]
    ) throws {
        var md = "# PicPicker 集合清单\n\n"
        // 按人物分组
        let distinctPersons = Array(Set(records.compactMap(\.personID))).sorted()
        var personSections: [(Int, [ImageRecord])] = []
        for personID in distinctPersons {
            let members = records.filter { $0.personID == personID }
            if !members.isEmpty { personSections.append((personID, members)) }
        }
        md += "## 按人物\n\n"
        if personSections.isEmpty {
            md += "_未识别到可分组的人物_\n\n"
        } else {
            for (personID, members) in personSections {
                md += "### 人物 \(personID)\n"
                for record in members { md += "- \(record.sortKey)\n" }
                md += "\n"
            }
        }
        // 按连拍组
        md += "## 按重复组\n\n"
        let dupGroups = groups.filter { $0.id != 0 && !$0.isReviewBatch }
        if dupGroups.isEmpty {
            md += "_无重复组_\n\n"
        } else {
            for group in dupGroups {
                md += "### 组 \(group.id)\n"
                for record in group.records { md += "- \(record.sortKey)\n" }
                md += "\n"
            }
        }
        // 按场景
        md += "## 按场景\n\n"
        var byScene: [String: [ImageRecord]] = [:]
        for record in records {
            byScene[record.scene.displayName, default: []].append(record)
        }
        for (scene, members) in byScene {
            md += "### \(scene)\n"
            for record in members { md += "- \(record.sortKey)\n" }
            md += "\n"
        }
        try md.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func htmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

struct StatisticsSnapshot: Sendable {
    struct Bucket: Identifiable {
        var id: String { name }
        let name: String
        let total: Int
        let kept: Int
        var rate: Double { total > 0 ? Double(kept) / Double(total) : 0 }
    }

    let total: Int
    let kept: Int
    let duplicates: Int
    let reviewed: Int
    let rawCount: Int
    let cameras: [Bucket]
    let lenses: [Bucket]
    let scenes: [Bucket]
    let focalLengths: [Bucket]
    let shutter: [Bucket]
    let iso: [Bucket]
    let preferenceComparisons: Int
    let agreement: Double?
}

struct StatisticsExport: Encodable {
    struct Bucket: Encodable {
        let name: String
        let total: Int
        let kept: Int
        let rate: Double
    }

    let total: Int
    let kept: Int
    let duplicates: Int
    let reviewed: Int
    let rawCount: Int
    let cameras: [Bucket]
    let lenses: [Bucket]
    let scenes: [Bucket]
    let focalLengths: [Bucket]
    let shutter: [Bucket]
    let iso: [Bucket]
    let preferenceComparisons: Int
    let agreement: Double?

    init(_ snapshot: StatisticsSnapshot) {
        total = snapshot.total
        kept = snapshot.kept
        duplicates = snapshot.duplicates
        reviewed = snapshot.reviewed
        rawCount = snapshot.rawCount
        cameras = snapshot.cameras.map(Bucket.init)
        lenses = snapshot.lenses.map(Bucket.init)
        scenes = snapshot.scenes.map(Bucket.init)
        focalLengths = snapshot.focalLengths.map(Bucket.init)
        shutter = snapshot.shutter.map(Bucket.init)
        iso = snapshot.iso.map(Bucket.init)
        preferenceComparisons = snapshot.preferenceComparisons
        agreement = snapshot.agreement
    }
}

extension StatisticsExport.Bucket {
    init(_ bucket: StatisticsSnapshot.Bucket) {
        name = bucket.name
        total = bucket.total
        kept = bucket.kept
        rate = (bucket.rate * 1000).rounded() / 1000
    }
}

enum StatisticsBuilder {
    static func build(records: [ImageRecord], groups: [PhotoGroup]) -> StatisticsSnapshot {
        let usable = records.filter { !$0.isCompanion && $0.isAnalyzed }
        // 自动最佳（用于「自动/人工一致率」）。
        let bestIDs = Set(groups.filter { $0.id != 0 && !$0.isReviewBatch }
            .map { ObjectIdentifier($0.recommendedWinner ?? $0.winner) })

        // V12：统计口径改为「排除」——实际流程是按 X 排除废片，而不是逐张按 P 挑好片。
        // 保留率 = 100% - 排除率；被排除的包括人工排除、红黄标与虚焦（它们都会被清走）。
        func isExcludedPhoto(_ record: ImageRecord) -> Bool {
            record.isUserExcluded
                || record.isExcludedFromPicking
                || record.isDeadWhite
                || record.isDeadBlack
                || record.isBlurry
                || record.hasYellowFlag
        }
        let excludedIDs = Set(usable.filter(isExcludedPhoto).map(ObjectIdentifier.init))

        func bucket(_ name: String, _ members: [ImageRecord]) -> StatisticsSnapshot.Bucket {
            let excludedCount = members.filter { excludedIDs.contains(ObjectIdentifier($0)) }.count
            // kept 字段保留语义位置，这里存「未排除数」，即保留率分子。
            return StatisticsSnapshot.Bucket(name: name, total: members.count, kept: members.count - excludedCount)
        }

        func buckets(_ key: (ImageRecord) -> String?, minimum: Int = 1) -> [StatisticsSnapshot.Bucket] {
            Dictionary(grouping: usable) { key($0) ?? "未知" }
                .filter { $0.value.count >= minimum }
                .map { bucket($0.key, $0.value) }
                .sorted { $0.total > $1.total }
        }

        let cameras = buckets { $0.camera }
        let lenses = buckets { $0.lens }
        let scenes = SceneKind.allCases.map { scene in
            bucket(scene.displayName, usable.filter { $0.scene == scene })
        }.filter { $0.total > 0 }
        let focal = buckets({ record in
            guard let value = record.focalLength else { return nil }
            let rounded = Int((value / 10).rounded()) * 10
            return "\(rounded) mm"
        })
        let shutter = buckets({ record in
            guard let value = record.shutterSeconds, value > 0 else { return nil }
            if value >= 1 { return "≥1 s" }
            let denominator = Int((1 / value).rounded())
            let bucket = denominator < 60 ? "≤1/60" : "1/\(max(60, (denominator / 250) * 250))"
            return bucket
        })
        let iso = buckets({ record in
            guard let value = record.iso else { return nil }
            if value <= 400 { return "≤400" }
            if value <= 1600 { return "401–1600" }
            if value <= 6400 { return "1601–6400" }
            return ">6400"
        })

        let autoWinners = usable.filter { bestIDs.contains(ObjectIdentifier($0)) }
        let agreement: Double? = autoWinners.isEmpty ? nil : {
            let pinned = usable.filter(\.isUserWinner)
            guard !pinned.isEmpty else { return nil }
            let overlap = pinned.filter { bestIDs.contains(ObjectIdentifier($0)) }.count
            return Double(overlap) / Double(pinned.count)
        }()

        return StatisticsSnapshot(
            total: usable.count,
            kept: usable.count - excludedIDs.count,
            duplicates: groups.filter { $0.id != 0 && !$0.isReviewBatch }
                .reduce(0) { $0 + max(0, $1.records.count - 1) },
            reviewed: usable.filter { $0.isUserExcluded || $0.isUserKept || $0.isUserWinner || $0.rating > 0 }.count,
            rawCount: usable.filter(\.isRaw).count,
            cameras: cameras,
            lenses: lenses,
            scenes: scenes,
            focalLengths: focal,
            shutter: shutter,
            iso: iso,
            preferenceComparisons: PreferenceModel.shared.comparisonCount,
            agreement: agreement
        )
    }
}
