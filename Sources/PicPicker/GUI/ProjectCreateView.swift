import AppKit
import Foundation
import SwiftUI

/// 项目创建页：选文件夹、填项目名、调分组与判定阈值、选后端，然后开始分析。
///
/// 取代原来只放一个「选择照片文件夹」按钮的欢迎页，把项目初始化的参数
/// 集中到一个表单，启动分析前一次性设定，不再靠工具栏事后调节。
struct ProjectCreateView: View {
    @EnvironmentObject private var model: AppViewModel

    @State private var pickedFolder: URL?
    @State private var projectName = ""
    @State private var threshold = 0.28
    @State private var preferRaw = false
    @State private var cameraBlur = true
    @State private var peopleClustering = true
    @State private var isoLimit = 16_000
    @State private var blurRatio = 0.50
    @State private var eyeRatio = 0.20
    @State private var useBackend = true
    @State private var isoText = "16000"
    @State private var blurText = "0.50"
    @State private var eyeText = "0.20"
    @State private var isTargeted = false

    private var canStart: Bool { pickedFolder != nil }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 22) {
                Image(systemName: "photo.stack")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(.tint)

                Text(AppVersion.displayName)
                    .font(.system(size: 28, weight: .semibold, design: .rounded))

                Text("新建选片项目")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                folderPicker
                nameField

                settingsCard

                if !model.recentProjects.isEmpty {
                    VStack(spacing: 4) {
                        Text("最近项目")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ForEach(model.recentProjects, id: \.folder) { project in
                            Button {
                                model.open(folder: URL(fileURLWithPath: project.folder, isDirectory: true))
                            } label: {
                                HStack {
                                    Image(systemName: "clock.arrow.circlepath")
                                    Text(URL(fileURLWithPath: project.folder).lastPathComponent)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(project.analyzedCount) 张")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 320)
                            }
                            .buttonStyle(.link)
                        }
                    }
                }

                startButton
            }
            .padding(30)
            .frame(maxWidth: 560)
            .glassContainer(cornerRadius: 20)
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                      isDirectory.boolValue else { return false }
                pickedFolder = url
                return true
            } isTargeted: { isTargeted = $0 }

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 玻璃是半透明的：背后必须有可见内容才折射得出来。
        // 纯色窗口背景会让玻璃退化成实心卡片，所以铺一层低饱和彩色。
        .background {
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                RadialGradient(
                    colors: [Color.accentColor.opacity(0.35), .clear],
                    center: .topLeading,
                    startRadius: 0,
                    endRadius: 700
                )
                RadialGradient(
                    colors: [Color.purple.opacity(0.22), .clear],
                    center: .bottomTrailing,
                    startRadius: 0,
                    endRadius: 700
                )
            }
        }
    }

    private var folderPicker: some View {
        FolderPickerRow(
            pickedFolder: $pickedFolder,
            projectName: $projectName,
            onChoose: chooseFolder
        )
    }

    private var nameField: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("项目名")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("默认使用文件夹名", text: $projectName)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 380)
        }
    }

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("分组")
            thresholdRow
            Toggle("同名 RAW+JPG 只分析 RAW", isOn: $preferRaw)
            Toggle("按机型校准虚焦", isOn: $cameraBlur)
            Toggle("人像分组", isOn: $peopleClustering)

            sectionHeader("判定阈值")
            HStack(spacing: 10) {
                Text("ISO 红标")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                TextField("ISO 上限", text: $isoText)
                    .onSubmit(commitIso)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
            }
            HStack(spacing: 10) {
                Text("虚焦阈值")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                TextField("相对阈值", text: $blurText)
                    .onSubmit(commitBlur)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
            }
            HStack(spacing: 10) {
                Text("闭眼 EAR")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 70, alignment: .leading)
                TextField("EAR 上限", text: $eyeText)
                    .onSubmit(commitEye)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
            }

            sectionHeader("性能")
            Toggle("启用本地视觉加速后端", isOn: $useBackend)
        }
        .padding(16)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var thresholdRow: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("分组严格度")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(String(format: "%.2f", threshold))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.primary)
                    .frame(width: 44, alignment: .trailing)
            }
            Slider(value: $threshold, in: 0.10...0.60)
                .tint(.accentColor)
            Text("越小越严格：只合并更接近的照片")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.tertiary)
            .padding(.top, 2)
    }

    private var startButton: some View {
        Button(action: startProject) {
            Label("开始分析", systemImage: "play.fill")
                .font(.system(size: 16, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!canStart)
        .keyboardShortcut(.defaultAction)
    }

    // MARK: - 状态绑定

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        panel.message = "选择要整理的照片文件夹"
        panel.directoryURL = model.defaultFolder()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let name = url.lastPathComponent
        pickedFolder = url
        if projectName.isEmpty {
            projectName = name
        }
    }

    private func startProject() {
        guard let pickedFolder else { return }
        applyConfiguration()
        model.open(folder: pickedFolder, projectName: projectName.isEmpty ? nil : projectName)
    }

    private func applyConfiguration() {
        model.configuration.threshold = threshold
        model.configuration.preferRaw = preferRaw
        model.configuration.cameraBlur = cameraBlur
        model.configuration.peopleClustering = peopleClustering
        model.configuration.isoLimit = isoLimit
        model.configuration.blurRatio = blurRatio
        model.configuration.eyeRatio = eyeRatio
        BackendClient.enabled = useBackend
    }

    // MARK: - 阈值文本绑定

    private func commitIso() {
        if let v = Double(isoText), v > 0 { isoLimit = Int(v) }
    }
    private func commitBlur() {
        if let v = Double(blurText) { blurRatio = min(0.95, max(0.10, v)) }
    }
    private func commitEye() {
        if let v = Double(eyeText) { eyeRatio = min(0.45, max(0.05, v)) }
    }
}

/// 文件夹选择行：单独一个视图，避免在复杂闭包里让类型检查器过早推断 @State 的类型。
private struct FolderPickerRow: View {
    @Binding var pickedFolder: URL?
    @Binding var projectName: String
    let onChoose: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onChoose) {
                Label("选择照片文件夹", systemImage: "folder.fill")
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)

            if let folder = pickedFolder {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.lastPathComponent)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(folder.path)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    pickedFolder = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
    }
}
