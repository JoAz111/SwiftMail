// SPDX-License-Identifier: MIT

import SwiftUI

private struct ZenOverlayGlassModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let cornerRadius: CGFloat
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        if reduceTransparency || !interactive {
            content
                .background(ZenPalette.bgSurface, in: shape)
                .overlay { shape.strokeBorder(ZenPalette.border).allowsHitTesting(false) }
        } else {
            content
                .glassEffect(.regular.interactive(), in: shape)
                .background(ZenPalette.bgSurface, in: shape)
        }
    }
}

extension View {
    /// Never depend on a backdrop blur to keep text legible over the message list.
    func zenOverlayGlass(
        cornerRadius: CGFloat = ZenMetrics.radiusLg,
        interactive: Bool = true
    ) -> some View {
        modifier(
            ZenOverlayGlassModifier(
                cornerRadius: cornerRadius,
                interactive: interactive
            )
        )
    }
}
