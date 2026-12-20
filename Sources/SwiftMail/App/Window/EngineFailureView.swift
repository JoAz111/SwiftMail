// SPDX-License-Identifier: MIT

// Presents the terminal startup state used when the native engine cannot be created.
// Recovery decisions and error production stay at the engine/app boundary; this file
// deliberately renders the supplied failure without retrying or substituting demo data.

import SwiftUI

/// Terminal error state shown when the native mail engine fails to construct
/// (e.g. the local store cannot be opened). This is deliberately not a
/// loading state — INSTANCY does not apply to a fatal store failure — so
/// there is no spinner, no retry button, no recovery flow. The user sees an
/// honest, permanent message instead of silently landing in a demo mailbox.
struct EngineFailureView: View {
    let error: Error

    var body: some View {
        VStack(spacing: 16) {
            Text("SwiftMail couldn't open its local mail store.")
                .mailTypography(16, .semibold)
                .foregroundStyle(AppPalette.textPrimary)
            Text(error.localizedDescription)
                .mailTypography(13)
                .foregroundStyle(AppPalette.textMuted)
                .multilineTextAlignment(.center)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppPalette.bgPrimary)
    }
}
