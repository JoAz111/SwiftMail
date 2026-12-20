// SPDX-License-Identifier: MIT

import SwiftUI

struct MailShieldWarningView: View {
    let verdict: MailShieldVerdict

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(AppPalette.statusError)
                .frame(width: 28, height: 28)
                .background(AppPalette.statusError.opacity(0.12), in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verdict.severity == .critical ? "CRITICAL · SWIFTMAIL SHIELD" : "SWIFTMAIL SHIELD")
                        .mailTypography(11, .semibold)
                        .foregroundStyle(AppPalette.statusError)
                    Text(verdict.title)
                        .mailTypography(15, .semibold)
                        .foregroundStyle(AppPalette.textPrimary)
                }

                VStack(alignment: .leading, spacing: 5) {
                    ForEach(verdict.signals) { signal in
                        HStack(alignment: .firstTextBaseline, spacing: 7) {
                            Circle()
                                .fill(AppPalette.statusError)
                                .frame(width: 4, height: 4)
                                .accessibilityHidden(true)
                            Text(signal.detail)
                                .mailTypography(12.5)
                                .foregroundStyle(AppPalette.textSecondary)
                                .textSelection(.enabled)
                        }
                    }
                }

                Text(verdict.recommendation)
                    .mailTypography(12, .medium)
                    .foregroundStyle(AppPalette.statusError)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppPalette.statusError.opacity(0.075), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .stroke(AppPalette.statusError.opacity(0.42), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("SwiftMail Shield. \(verdict.title). \(verdict.recommendation)")
        .accessibilityIdentifier("reading.shield.warning")
    }
}
