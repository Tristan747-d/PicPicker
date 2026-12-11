import AppKit
import SwiftUI

struct PicPickerApp: App {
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
        Window("Picpicker选片 V6", id: "main") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 1080, minHeight: 680)
                .task {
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
            CommandGroup(replacing: .undoRedo) {
                Button("撤销上一次重命名与标签") { model.undo() }
                    .keyboardShortcut("z")
                    .disabled(model.snapshot.stage != .finished)
            }
        }
    }
}

/// 入口由 `main.swift` 判断：Finder 双击或 `--gui` 时进入这里。
enum PicPickerGUI {
    static func launch() -> Never {
        PicPickerApp.main()
        exit(0)
    }
}
