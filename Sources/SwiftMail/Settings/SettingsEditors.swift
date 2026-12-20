// SPDX-License-Identifier: MIT

import SwiftUI
import InfomaniakRichHTMLEditor

struct AIPane: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        VStack(alignment: .leading, spacing: 38) {
            SettingsSectionBlock(
                title: "On-device features",
                blurb: "Private intelligence that runs locally on this Mac."
            ) {
                SettingsGroup {
                    switch settings.mailIntelligenceAvailability {
                    case .available:
                        SettingsCard(
                            title: "Thread Summaries",
                            detail: "Create concise summaries on demand using Apple Intelligence on this Mac."
                        ) {
                            SettingSwitch(label: "Thread Summaries", isOn: Binding(
                                get: { settings.ai.summariesEnabled },
                                set: { settings.setSummariesEnabled($0) }
                            ))
                        }
                    case .appleIntelligenceDisabled:
                        unavailable("Enable Apple Intelligence in System Settings to use on-device smart features.")
                    case .modelNotReady:
                        unavailable("The on-device model is not ready yet. Try again after its download completes.")
                    case .unavailable:
                        unavailable("On-device smart features are not available on this Mac.")
                    }
                }

                InlineError(message: settings.lastError)
            }
        }
    }

    private func unavailable(_ text: String) -> some View {
        SettingsCard(title: "Smart features unavailable", detail: text) { EmptyView() }
    }
}

// MARK: - Shortcuts

struct ShortcutsPane: View {
    private static let groups: [(title: String, rows: [(keys: String, action: String)])] = [
        ("Navigation", [
            ("J / K", "Navigate emails"),
            ("Tab / ⇧Tab", "Cycle inbox tabs"),
            ("⌘K", "Search"),
            ("G then I", "Open Inbox"),
            ("G then D", "Open Drafts"),
            ("G then T", "Open Sent"),
            ("G then S", "Open Starred"),
            ("G then H", "Open Snoozed"),
            ("G then A", "Open All Mail"),
            ("G then !", "Open Spam"),
            ("⌘S", "Toggle sidebar"),
            ("Esc", "Close modal / palette"),
        ]),
        ("Actions", [
            ("E", "Archive (Done)"),
            ("H", "Snooze"),
            ("U", "Mark unread"),
            ("#", "Move to Trash"),
            ("R", "Reply"),
            ("↵", "Reply all"),
            ("F", "Forward"),
            ("C", "Compose"),
            ("⌘↵", "Send"),
            ("Z", "Zen Mode"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 38) {
            ForEach(Self.groups, id: \.title) { group in
                SettingsSectionBlock(title: group.title) {
                    SettingsStackCard {
                        VStack(spacing: 0) {
                            ForEach(Array(group.rows.enumerated()), id: \.element.action) { index, row in
                                HStack {
                                    Text(row.action)
                                        .mailTypography(13)
                                        .foregroundStyle(AppPalette.textPrimary)
                                    Spacer()
                                    Text(row.keys)
                                        .font(AppTypography.mono(11))
                                        .foregroundStyle(AppPalette.textSecondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(
                                            AppPalette.bgHover,
                                            in: RoundedRectangle(cornerRadius: 5)
                                        )
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 5)
                                                .stroke(AppPalette.border, lineWidth: 1)
                                        }
                                }
                                .padding(.vertical, 6)

                                if index < group.rows.count - 1 {
                                    Divider().overlay(AppPalette.border.opacity(0.6))
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Rich text editor (signature / vacation body)

/// Shared minimal rich-text editor used by the Signature and Vacation panes,
/// themed like the compose editor.
struct SettingsRichTextEditor: View {
    let label: String
    @Binding var html: String
    @ObservedObject var attributes: TextAttributes

    var body: some View {
        RichHTMLEditor(html: $html, textAttributes: attributes)
            .editorCSS(Self.editorCSS)
            .introspectEditor { editorView in
                editorView.webView.setValue(false, forKey: "drawsBackground")
            }
            .frame(minHeight: 140)
            .accessibilityLabel(label)
            .padding(8)
            .background(
                AppPalette.bgHover,
                in: RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)
            )
            .overlay {
                RoundedRectangle(cornerRadius: LayoutMetrics.navigationRadius)
                    .stroke(AppPalette.border, lineWidth: 1)
            }
    }

    private static let editorCSS = """
    :root { color-scheme: light dark; }
    html, body { height: 100%; margin: 0; padding: 0; background: transparent; }
    #swift-rich-html-editor { min-height: 100%; box-sizing: border-box; outline: none; \
    color: #1c1c1e; caret-color: #1c1c1e; \
    font-family: -apple-system, system-ui, "SF Pro Text", sans-serif; \
    font-size: 13px; line-height: 1.55; }
    @media (prefers-color-scheme: dark) { #swift-rich-html-editor { color: #f2f2f7; caret-color: #f2f2f7; } }
    a { color: #2563eb; }
    @media (prefers-color-scheme: dark) { a { color: #6ea0ff; } }
    ::selection { background: rgba(127,127,127,0.28); }
    """
}

// MARK: - Appearance Picker
