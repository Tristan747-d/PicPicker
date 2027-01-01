import Foundation

/// V11（P2）：自然语言选片。
///
/// 把「找出所有睁眼、表情自然的合影」这类指令解析成结构化筛选条件，
/// 交给现有 `ReviewFilter` 执行；不调用大模型评价照片，只做条件解析。
enum NLFilter {
    struct ParseResult {
        var filter: ReviewFilter
        /// 无法识别的部分，供 UI 提示。
        var unmatched: [String] = []
    }

    static func parse(_ text: String) -> ParseResult {
        var filter = ReviewFilter()
        var unmatched: [String] = []
        let lower = text.lowercased()

        // 场景
        for scene in SceneKind.allCases {
            let name = scene.displayName
            if lower.contains(name.lowercased()) {
                filter.scene = scene
                break
            }
        }
        // 人脸/人数
        if lower.contains("合影") || lower.contains("多人") {
            filter.minFaceCount = max(filter.minFaceCount ?? 0, 3)
        } else if lower.contains("人像") || lower.contains("单人") {
            filter.minFaceCount = max(filter.minFaceCount ?? 0, 1)
        }
        // 闭眼
        if lower.contains("睁眼") || lower.contains("张开眼") || lower.contains("没闭眼") || lower.contains("无闭眼") {
            filter.maxClosedEyes = 0
        } else if lower.contains("闭眼") {
            filter.mode = .flagged
        }
        // 清晰度
        if lower.contains("清晰") || lower.contains("对焦准确") {
            filter.minSubjectSharpness = 0.55
            filter.minEyeSharpness = 0.50
        } else if lower.contains("最清晰") {
            filter.minSubjectSharpness = 0.70
            filter.minEyeSharpness = 0.60
        }
        // 曝光
        if lower.contains("曝光正常") || lower.contains("曝光准确") || lower.contains("不过曝") {
            filter.minSubjectSharpness = filter.minSubjectSharpness ?? 0
        }
        // 各组最佳 / 连拍最佳
        if lower.contains("最佳") || lower.contains("最好") || lower.contains("连拍组") {
            filter.onlyGroupBest = true
        }
        // 未审核
        if lower.contains("未审核") || lower.contains("未处理") || lower.contains("还没看") {
            filter.mode = .unprocessed
        }
        // 星级
        let starPatterns: [(String, Int)] = [("五星", 5), ("四星", 4), ("三星", 3), ("两星", 2), ("一星", 1)]
        for (keyword, stars) in starPatterns where lower.contains(keyword) {
            filter.minRating = max(filter.minRating, stars)
        }
        // 未匹配词提示：简单截取名词性短语
        var known = ["合影", "多人", "人像", "单人", "睁眼", "张开眼", "闭眼", "清晰", "对焦",
                     "最清晰", "曝光", "最佳", "最好", "连拍", "未审核", "未处理", "五星",
                     "四星", "三星", "两星", "一星"]
        for scene in SceneKind.allCases { known.append(scene.displayName) }
        var remainder = lower
        for word in known { remainder = remainder.replacingOccurrences(of: word, with: "") }
        let leftovers = remainder
            .replacingOccurrences(of: "找出", with: "")
            .replacingOccurrences(of: "所有", with: "")
            .replacingOccurrences(of: "照片", with: "")
            .replacingOccurrences(of: "的", with: "")
            .split(whereSeparator: { " ，。、".contains($0) })
            .filter { !$0.isEmpty }
        unmatched = leftovers.map(String.init)
        return ParseResult(filter: filter, unmatched: unmatched)
    }
}
