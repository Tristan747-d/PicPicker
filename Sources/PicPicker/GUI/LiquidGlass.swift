import SwiftUI

/// V12：液态玻璃（Liquid Glass）统一封装。
///
/// macOS 26+ 使用系统 `.glassEffect()`；旧系统（macOS 15/25）回退到
/// 现有材质（`.controlBackgroundColor`），保证界面在所有目标版本可用。
enum LiquidGlass {
    /// 是否运行在支持液态玻璃的系统。
    static var supported: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }
}

/// 便捷封装：将视图变为液态玻璃浮层（圆角矩形）。
struct GlassView<Content: View>: View {
    let content: Content
    let cornerRadius: CGFloat
    /// 玻璃透明度；1 = 完全透明，0 = 不透明（仅旧系统回退使用）。
    var opacity: Double = 0.72
    /// 玻璃着色：叠加在内容后的色调，用于让浅色玻璃上的文字仍可读。
    var tint: Color?

    var body: some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(
                    tint.map { .regular.tint($0) } ?? .regular,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
        } else {
            content.background(
                (tint ?? Color(nsColor: .controlBackgroundColor)).opacity(tint == nil ? opacity : 1),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        }
    }
}

extension View {
    /// 液态玻璃浮层（圆角矩形）。`tint` 用于玻璃着色。
    func glass(cornerRadius: CGFloat = 16, opacity: Double = 0.72, tint: Color? = nil) -> some View {
        GlassView(content: self, cornerRadius: cornerRadius, opacity: opacity, tint: tint)
    }
}
