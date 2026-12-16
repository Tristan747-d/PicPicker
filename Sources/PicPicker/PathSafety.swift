import Foundation

/// 项目目录内的路径校验。
///
/// 撤销清单、分析缓存、项目记录都可能来自磁盘或被外部改动，
/// 里面的相对路径不能直接拼到项目目录上：`../`、绝对路径和符号链接
/// 都会让改名/移动作用到项目之外。
enum PathSafety {
    /// 规范化后的相对路径：拒绝绝对路径、空段、`.`、`..` 和 NUL。
    /// 返回 nil 表示不安全，调用方应跳过这一项。
    static func safeRelativePath(_ path: String) -> String? {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty else { return nil }
        for component in components where component.isEmpty || component == "." || component == ".." {
            return nil
        }
        return path
    }

    /// 解析符号链接后仍位于 `root` 内。
    static func isContained(_ url: URL, in root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.resolvingSymlinksInPath().path
        let targetPath = url.standardizedFileURL.resolvingSymlinksInPath().path
        return targetPath == rootPath || targetPath.hasPrefix(rootPath + "/")
    }

    /// 在 root 下拼出相对路径，并确认最终位置没有越界。
    static func resolve(_ relativePath: String, in root: URL) -> URL? {
        guard let safe = safeRelativePath(relativePath) else { return nil }
        let url = root.appendingPathComponent(safe).standardizedFileURL
        return isContained(url, in: root) ? url : nil
    }
}
