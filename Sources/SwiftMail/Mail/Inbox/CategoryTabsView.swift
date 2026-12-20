// SPDX-License-Identifier: MIT

// Renders inbox category navigation from category names and counts supplied by its
// parent. Category derivation stays in `CategoryMapper`; this file only presents the
// horizontal selector and writes the chosen category through its binding.

import SwiftUI

struct CategoryTabsView: View {
    let tabs: [String]
    let counts: [String: Int]
    @Binding var active: String
    var body: some View {
        ViewThatFits(in: .horizontal) {
            MailSegments(choices: tabs, selection: $active) { tab in
                Text(tab)
                    .fixedSize()
                    .padding(.horizontal, 13)
                    .help("\(tab) · \(counts[tab, default: 0]) messages")
                    .accessibilityIdentifier("category.\(tab)")
                    .accessibilityValue("\(counts[tab, default: 0]) messages")
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Inbox categories")

            Menu {
                Picker("Category", selection: $active) {
                    ForEach(tabs, id: \.self) { tab in
                        Text(counts[tab, default: 0] > 0 ? "\(tab) (\(counts[tab, default: 0]))" : tab).tag(tab)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Text(active).lineLimit(1).font(.system(size: 13, weight: .medium))
            }
            .fixedSize()
            .accessibilityLabel("Category, \(active)")
        }
    }
}
