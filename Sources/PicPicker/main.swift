import AppKit
import Darwin
import Foundation

private var originalStdout: Int32?
/// stdout 是否已被换成“黑洞”、结果需要走保存下来的原句柄。
var stdoutIsIsolated = false

/// 记录真正的 stdout（`--json` 会写到这里），再把它换成一个只进不出的“黑洞”。
///
/// 系统人脸聚类库（`FaceGroupAnalyzer`）会把逐张进度直接写 stdout，
/// 不隔离的话 `--json` 输出的第一行就是它的日志，脚本解析会直接失败。
func isolateStdoutForNoisyLibraries() {
    fflush(stdout)
    originalStdout = dup(STDOUT_FILENO)
    let null = open("/dev/null", O_WRONLY)
    if null >= 0 {
        dup2(null, STDOUT_FILENO)
        close(null)
        stdoutIsIsolated = true
    }
}

/// 往真正的 stdout 写数据（`--json`、结果输出都用它）。
func writeStdout(_ text: String) {
    let data = Data(text.utf8)
    if let original = originalStdout {
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var written = 0
            while written < buffer.count {
                let result = write(original, base + written, buffer.count - written)
                if result <= 0 { break }
                written += result
            }
        }
    } else {
        // 没有保存到原始句柄时（dup/open 失败）直接写标准输出；
        // 以前这里递归调用自己，会栈溢出崩溃。
        FileHandle.standardOutput.write(data)
    }
}

/// 是否走图形界面：`--gui` 显式指定，或由 Finder 双击启动（无终端、带 bundle）。
func shouldLaunchGUI(options: Options) -> Bool {
    if options.gui { return true }
    guard Bundle.main.bundleIdentifier != nil else { return false }
    return !isatty(STDIN_FILENO).isTTY
}

extension Int32 {
    var isTTY: Bool { self == 1 }
}

/// 把封面帧时间点写进文件，方便 shell 里接着调用 `ffmpeg -ss` 抽帧。
func writeCoverNote(_ frame: VideoKeyFrame?, to path: String?) throws {
    guard let frame, let path else { return }
    try String(format: "%.2f", frame.seconds)
        .write(toFile: (path as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
}

let options = Options.parse(CommandLine.arguments)

// Finder 双击 .app 或显式 --gui 时进入 SwiftUI 界面；
// 从终端运行时保持原有 TUI / CLI 行为不变。
if shouldLaunchGUI(options: options) {
    PicPickerGUI.launch()
}

// 必须在隔离 stdout 前记录真实终端状态：隔离后 STDOUT_FILENO 指向 /dev/null，
// 否则无参数启动会被误判为非交互模式。
let isInteractiveTerminal = isInteractive
isolateStdoutForNoisyLibraries()
Preprocess.isoLimit = options.isoLimit
Preprocess.blurRelativeCutoff = options.blurRatio
Preprocess.eyeClosedRatio = options.eyeRatio
// `--no-people` 当作“轻量模式”：连文档文字识别和镜片污渍检测一起跳过。
ImageAnalyzer.skipsExtraMetrics = options.noPeople
// 命令行模式：`--backend` 显式开启；GUI 模式在 PicPickerApp 里默认开启。
if options.backend {
    BackendClient.enabled = true
}
BackendClient.endpoint = options.backendEndpoint

if options.showHelp {
    writeStdout(Options.usage + "\n")
    exit(0)
}

if options.dryRun && options.apply {
    FileHandle.standardError.write(Data("--dry-run 与 --apply 不能同时使用\n".utf8))
    exit(2)
}

signal(SIGPIPE, SIG_IGN)

let videoPath = options.videoPath.map {
    URL(fileURLWithPath: $0).standardizedFileURL.path
}

if videoPath != nil && (options.folder != nil || options.undo) {
    FileHandle.standardError.write(Data("--video 不能和 --folder / --undo 一起使用\n".utf8))
    exit(2)
}

// 不在启动时猜当前目录：无参数时直接进入界面选文件夹；
// 非交互模式没有文件夹选择界面，必须用 --folder 明确指定。
var folder = options.folder

// `--video` 模式不需要 AppModel；用 `if videoPath == nil` 判断后直接退出。
let model = AppModel(
    threshold: options.threshold,
    autoApply: options.apply || (!isInteractiveTerminal && !options.dryRun && !options.exportXMP && !options.statistics),
    jsonOutput: options.json,
    dryRun: options.dryRun || options.exportXMP || options.statistics,
    preferRaw: options.preferRaw,
    cameraBlur: !options.globalBlur,
    visionConfiguration: options.vlmEndpoint.map {
        VisionConfiguration(
            endpoint: $0,
            model: options.vlmModel,
            verifiesPairs: options.vlmPairs,
            reviewsAtReview: options.vlmReview
        )
    },
    dumpPairsPath: options.dumpPairsPath,
    groupingProfile: GroupingProfile.load(path: options.profilePath),
    peopleClustering: !options.noPeople
)

if folder == nil, !isInteractiveTerminal, !options.undo, videoPath == nil {
    FileHandle.standardError.write(Data("非交互模式需要使用 --folder 指定文件夹\n".utf8))
    exit(2)
}

if options.undo {
    guard let folder = folder ?? (isInteractiveTerminal ? TUI.defaultFolder() : nil) else {
        FileHandle.standardError.write(Data("撤销需要 --folder 指定文件夹\n".utf8))
        exit(2)
    }
    do {
        let report = try FileActions.undo(folder: folder)
        if report.failures.isEmpty {
            writeStdout("已撤销 \(report.restored.count) 个文件名。\n")
        } else {
            writeStdout("已撤销 \(report.restored.count) 个文件，\(report.failures.count) 个失败：\n")
            for failure in report.failures {
                writeStdout("  - \(failure)\n")
            }
            exit(1)
        }
    } catch {
        FileHandle.standardError.write(Data("撤销失败: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
    exit(0)
}

if options.clearCache {
    guard let folder = folder else {
        FileHandle.standardError.write(Data("--clear-cache 需要 --folder 指定文件夹\n".utf8))
        exit(2)
    }
    AnalysisCacheStore.shared.clear(folder: folder)
    try? FileManager.default.removeItem(at: ProjectPaths.projectURL(for: folder))
    writeStdout("已清空 \(folder.lastPathComponent) 的分析缓存。\n")
    exit(0)
}

if let videoPath {
    let url = URL(fileURLWithPath: videoPath)
    let report = await VideoAnalyzer.analyze(url: url, cadence: options.videoFPS)

    if options.videoJSON {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.keyEncodingStrategy = .convertToSnakeCase
        if let data = try? encoder.encode(report),
           let text = String(data: data, encoding: .utf8) {
            writeStdout(text + "\n")
        }
        if report.failure != nil { exit(1) }
        try? writeCoverNote(report.coverFrame, to: options.videoNote)
        exit(0)
    }

    writeStdout("视频 \(url.lastPathComponent)\n")
    if report.duration > 0 {
        writeStdout("  时长 \(String(format: "%.1f", report.duration)) 秒 · 分析 \(report.frames) 帧"
            + (report.framesPerSecond.map { String(format: " · 源帧率 %.2f fps", $0) } ?? "") + "\n")
    } else {
        writeStdout("  分析 \(report.frames) 帧\n")
    }
    for note in report.notes {
        writeStdout("  \(note)\n")
    }
    if let failure = report.failure {
        FileHandle.standardError.write(Data("视频分析失败: \(failure)\n".utf8))
        exit(1)
    }
    for keyFrame in report.keyFrames.sorted(by: { $0.score > $1.score }).prefix(5) {
        let mark = keyFrame.seconds == report.coverFrame?.seconds ? " → 封面帧" : ""
        writeStdout(
            String(
                format: "  %6.2fs  美学 %+.2f%@%@\n",
                keyFrame.seconds,
                keyFrame.score,
                keyFrame.isUtility ? "（工具类画面）" : "",
                mark
            )
        )
    }
    try? writeCoverNote(report.coverFrame, to: options.videoNote)
    exit(0)
}

if let folder {
    let isDirectory = (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    guard isDirectory else {
        FileHandle.standardError.write(Data("不是有效文件夹: \(folder.path)\n".utf8))
        exit(2)
    }
    model.start(folder: folder)
}

let status = TUI.runMain(model: model, options: options)
exit(status)
