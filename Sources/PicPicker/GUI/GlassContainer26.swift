import AppKit
import SwiftUI

/// AppKit 液态玻璃容器：把 SwiftUI 内容塞进 `NSGlassEffectView`。
///
/// SwiftUI 的 `.glassEffect()` 在纯色窗口背景上不会显出玻璃（半透明但背后无内容可折射，
/// 视觉上和实心卡片一样）。AppKit 的 `NSGlassEffectView` 是系统原生实现，
/// 直接在窗口背景上做折射，视觉上更接近 macOS 26 的原生玻璃。
@available(macOS 26.0, *)
struct GlassContainerView<Content: View>: NSViewRepresentable {
    var cornerRadius: CGFloat
    var tint: NSColor?
    /// 交互反馈（按钮等）打开后玻璃会有按压形变。
    var interactive: Bool = false
    @ViewBuilder var content: () -> Content

    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        view.cornerRadius = cornerRadius
        view.style = .regular
        if let tint { view.tintColor = tint }
        if #available(macOS 27.0, *) { view.effectIsInteractive = interactive }
        view.contentView = NSHostingView(rootView: content())
        return view
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        nsView.cornerRadius = cornerRadius
        if let tint { nsView.tintColor = tint }
        if #available(macOS 27.0, *) { nsView.effectIsInteractive = interactive }
        // 内容更新：重建宿主视图，保留玻璃容器本身。
        if let hosting = nsView.contentView as? NSHostingView<Content> {
            hosting.rootView = content()
        }
    }
}
