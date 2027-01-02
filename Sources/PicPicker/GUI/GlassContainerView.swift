import AppKit
import SwiftUI

/// 视图修饰符：把内容包进液态玻璃容器。
/// macOS 26+ 用系统 `NSGlassEffectView`；旧系统回退到半透明材质。
extension View {
    func glassContainer(
        cornerRadius: CGFloat = 16,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        if #available(macOS 26.0, *) {
            AnyView(
                GlassContainerView(
                    cornerRadius: cornerRadius,
                    tint: tint.map { NSColor($0) },
                    interactive: interactive
                ) {
                    self
                }
            )
        } else {
            AnyView(
                self.background(
                    (tint ?? Color(nsColor: .controlBackgroundColor)).opacity(tint == nil ? 0.85 : 1),
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
            )
        }
    }
}
