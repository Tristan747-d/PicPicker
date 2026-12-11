import SwiftUI

struct ApplyReportBar: View {
    @EnvironmentObject private var model: AppViewModel
    let report: ApplyReport

    @State private var showFailures = false

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 14) {
                Image(systemName: report.failures.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(report.failures.isEmpty ? .green : .orange)

                Text(summary)
                    .font(.callout)
                    .lineLimit(2)

                Spacer()

                if !report.failures.isEmpty {
                    Button("查看 \(report.failures.count) 条问题") {
                        showFailures = true
                    }
                }

                if let undoURL = report.undoURL {
                    Button("显示撤销记录") {
                        NSWorkspace.shared.activateFileViewerSelecting([undoURL])
                    }
                }

                Button("在 Finder 中显示") { model.revealFolder() }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(.bar)
        }
        .sheet(isPresented: $showFailures) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("未完成的操作")
                        .font(.headline)
                    Spacer()
                    Button("关闭") { showFailures = false }
                        .keyboardShortcut(.cancelAction)
                }
                .padding()
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(report.failures.enumerated()), id: \.offset) { _, failure in
                            Text(failure)
                                .font(.callout)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding()
                }
            }
            .frame(width: 620, height: 420)
        }
    }

    private var summary: String {
        var parts: [String] = []
        if report.renamedCount > 0 { parts.append("重命名 \(report.renamedCount) 个文件") }
        if report.taggedCount > 0 { parts.append("写入 \(report.taggedCount) 个标签") }
        if report.movedToBlurryCount > 0 { parts.append("移入虚焦 \(report.movedToBlurryCount) 张") }
        if report.highISOMarkedCount > 0 { parts.append("高 ISO 红标 \(report.highISOMarkedCount) 张") }
        if parts.isEmpty { parts.append("没有需要修改的文件") }
        var text = parts.joined(separator: " · ")
        if !report.failures.isEmpty {
            text += " · \(report.failures.count) 项未完成"
        }
        return text
    }
}
