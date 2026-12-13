import SwiftUI

/// 分组严格度调节：放在工具栏，避免占用照片区域。
struct ThresholdControl: View {
    @EnvironmentObject private var model: AppViewModel

    var body: some View {
        HStack(spacing: 8) {
            Toggle("场景阈值", isOn: $model.useSceneAdaptation)
                .toggleStyle(.checkbox)
                .font(.caption)
                .help("按照片亮度/反差微调门槛；默认开启，可随时回退")
            Text("严格度")
                .font(.caption)
                .foregroundStyle(.secondary)
            Slider(
                value: Binding(
                    get: { model.configuration.threshold },
                    set: { newValue in
                        model.adjustThreshold(by: newValue - model.snapshot.threshold)
                    }
                ),
                in: 0.10...0.60
            )
            .frame(width: 120)
            Text(String(format: "%.2f", model.snapshot.threshold))
                .font(.caption.monospacedDigit())
                .frame(width: 32, alignment: .trailing)
        }
        .help("数值越小越严格：只合并更像的照片")
    }
}
