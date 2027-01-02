import AppKit
import SwiftUI

@MainActor
final class PicPickerAppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.filter { $0.scheme == "picpicker" && $0.host == "open" }
            .forEach(PicPickerOpenFolderRouter.receive)
    }
}

@MainActor
enum PicPickerOpenFolderRouter {
    private(set) static var pendingFolder: URL?

    static func receive(_ url: URL) {
        guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "path" })?.value else { return }
        pendingFolder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        NotificationCenter.default.post(name: .picPickerOpenFolder, object: nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func takePendingFolder() -> URL? {
        defer { pendingFolder = nil }
        return pendingFolder
    }
}

private extension Notification.Name {
    static let picPickerOpenFolder = Notification.Name("PicPickerOpenFolder")
}

struct PicPickerApp: App {
    @NSApplicationDelegateAdaptor(PicPickerAppDelegate.self) private var appDelegate
    @StateObject private var model = AppViewModel()
    /// Finder 双击或 `--gui --folder <路径>` 启动时自动开始分析。
    private let startupFolder: URL? = ProcessInfo.processInfo.arguments
        .firstIndex(of: "--folder")
        .flatMap { index in
            ProcessInfo.processInfo.arguments.count > index + 1
                ? URL(fileURLWithPath: ProcessInfo.processInfo.arguments[index + 1]).standardizedFileURL
                : nil
        }

    var body: some Scene {
        Window(AppVersion.displayName, id: "main") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 1080, minHeight: 680)
                .onReceive(NotificationCenter.default.publisher(for: .picPickerOpenFolder)) { _ in
                    if let folder = PicPickerOpenFolderRouter.takePendingFolder() {
                        model.open(folder: folder)
                    }
                }
                .task {
                    BackendClient.ensureStarted()
                    if let folder = PicPickerOpenFolderRouter.takePendingFolder() {
                        model.open(folder: folder)
                        return
                    }
                    if let startupFolder, model.folder == nil, model.snapshot.stage == .menu {
                        model.open(folder: startupFolder)
                    }
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开文件夹…") { model.chooseFolder() }
                    .keyboardShortcut("o")
                Button("重新扫描") { model.restart() }
                    .keyboardShortcut("r")
                    .disabled(model.folder == nil)
            }
        }
    }
}

/// 入口由 `main.swift` 判断：Finder 双击或 `--gui` 时进入这里。
enum PicPickerGUI {
    static func launch() -> Never {
        // 启动时播放启动音效；音效缺失或失败静默跳过。
        StartupSound.play()
        PicPickerApp.main()
        exit(0)
    }
}
