// SPDX-License-Identifier: MIT

import SwiftUI

private struct OverlayGlassModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let cornerRadius: CGFloat
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        if reduceTransparency || !interactive {
            content
                .background(AppPalette.bgSurface, in: shape)
                .overlay { shape.strokeBorder(AppPalette.border).allowsHitTesting(false) }
        } else {
            content
                .glassEffect(.regular.interactive(), in: shape)
                .background(AppPalette.bgSurface, in: shape)
        }
    }
}

extension View {
    /// Never depend on a backdrop blur to keep text legible over the message list.
    func mailOverlayGlass(
        cornerRadius: CGFloat = LayoutMetrics.radiusLg,
        interactive: Bool = true
    ) -> some View {
        modifier(
            OverlayGlassModifier(
                cornerRadius: cornerRadius,
                interactive: interactive
            )
        )
    }
}
