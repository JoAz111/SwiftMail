// SPDX-License-Identifier: MIT

import SwiftUI

/// Leave the native split item's glass unobstructed unless a solid backing is requested.
struct SidebarGlassView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            ZenPalette.bgSurface
        }
    }
}
