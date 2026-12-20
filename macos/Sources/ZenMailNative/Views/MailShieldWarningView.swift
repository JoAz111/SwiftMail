// SPDX-License-Identifier: MIT
//
// This file defines the SwiftUI Mail Shield Warning View surface. It owns presentation and interaction wiring for this feature; observable stores own state and engine services own persistence, network, and other side effects.

import SwiftUI

struct MailShieldWarningView: View {
    let verdict: MailShieldVerdict

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(ZenPalette.statusError)
                .frame(width: 28, height: 28)
                .background(ZenPalette.statusError.opacity(0.12), in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verdict.severity == .critical ? "CRITICAL · SWIFTMAIL SHIELD" : "SWIFTMAIL SHIELD")
                        .zenTypography(11, .semibold)
                        .foregroundStyle(ZenPalette.statusError)
                    Text(verdict.title)
                        .zenTypography(15, .semibold)
                        .foregroundStyle(ZenPalette.textPrimary)
                }

                VStack(alignment: .leading, spacing: 5) {
                    ForEach(verdict.signals) { signal in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Circle()
                                .fill(ZenPalette.statusError)
                                .frame(width: 4, height: 4)
                                .accessibilityHidden(true)
                            Text(signal.detail)
                                .zenTypography(12.5)
                                .foregroundStyle(ZenPalette.textSecondary)
                                .textSelection(.enabled)
                        }
                    }
                }

                Text(verdict.recommendation)
                    .zenTypography(12, .medium)
                    .foregroundStyle(ZenPalette.statusError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ZenPalette.statusError.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(ZenPalette.statusError.opacity(0.42), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("SwiftMail Shield. \(verdict.title). \(verdict.recommendation)")
        .accessibilityIdentifier("reading.shield.warning")
    }
}
