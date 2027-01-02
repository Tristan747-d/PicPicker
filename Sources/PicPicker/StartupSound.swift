import AVFoundation
import Foundation

/// 启动音效：App 启动时播放内置的 startup.m4a。
///
/// 音效文件打包在 App 资源里；找不到时静默跳过，不影响任何功能。
enum StartupSound {
    static let resourceName = "startup.m4a"

    /// 播放一次启动音效。失败或文件缺失时什么都不做。
    static func play() {
        guard let url = resourceURL() else { return }
        let player = try? AVAudioPlayer(contentsOf: url)
        guard let player else { return }
        player.prepareToPlay()
        player.play()
    }

    /// 从 App 资源里找音效文件。
    static func resourceURL() -> URL? {
        if let res = Bundle.main.resourceURL {
            let path = res.appendingPathComponent(resourceName)
            if FileManager.default.fileExists(atPath: path.path) { return path }
        }
        // 开发模式下直接运行源码目录时，回退到源码树里的文件。
        let fallback = FileManager.default.currentDirectoryPath
            + "/startup.m4a"
        if FileManager.default.fileExists(atPath: fallback) {
            return URL(fileURLWithPath: fallback)
        }
        return nil
    }
}
