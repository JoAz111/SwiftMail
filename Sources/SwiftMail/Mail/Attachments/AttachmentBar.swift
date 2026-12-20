// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Compact attachment chips below the email body. Click downloads to the cache
/// and presents Quick Look; the context menu saves to ~/Downloads and reveals
/// in Finder.
private struct AttachmentBar: View {
    @Bindable var store: MailStore
    let threadID: MailThread.ID
    let attachments: [MessageAttachment]
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State private var busyID: MessageAttachment.PresentationID?
    @State private var operationToken: UUID?
    @State private var operationTask: Task<Void, Never>?
    @State var errorMessage: String?
    @State private var showsAllAttachments = false
    @State private var quickLookRequest: AttachmentQuickLookRequest?
    @State private var hoveredID: MessageAttachment.PresentationID?
    @FocusState private var focusedID: MessageAttachment.PresentationID?

    private let columns = [
        GridItem(.adaptive(minimum: 160, maximum: 280), spacing: 6, alignment: .leading)
    ]

    private var visibleAttachments: [MessageAttachment] {
        ThreadAttachmentPresentation.visible(attachments, expanded: showsAllAttachments)
    }

    private var hiddenAttachmentCount: Int {
        ThreadAttachmentPresentation.hiddenCount(attachments, expanded: showsAllAttachments)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
                ForEach(visibleAttachments, id: \.presentationID) { attachment in
                    card(attachment)
                }
            }

            if attachments.count > ThreadAttachmentPresentation.collapsedLimit {
                Button {
                    showsAllAttachments.toggle()
                } label: {
                    Text(
                        showsAllAttachments
                            ? "Show fewer attachments"
                            : "Show \(hiddenAttachmentCount) more attachments"
                    )
                    .mailTypography(11.5, .medium)
                    .foregroundStyle(AppPalette.textSecondary)
                }
                .buttonStyle(MailButtonStyle(.action))
                .accessibilityIdentifier("reading.attachments.disclosure")
            }
        }
        .padding(.top, 10)
        .overlay(alignment: .bottomLeading) {
            if let errorMessage {
                Text(errorMessage)
                    .mailTypography(11)
                    .foregroundStyle(AppPalette.textSecondary)
                    .padding(.top, 6)
                    .offset(y: 20)
            }
        }
        .padding(.bottom, errorMessage == nil ? 0 : 20)
        .background {
            AttachmentQuickLookHost(request: quickLookRequest)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .onChange(of: threadID) { _, _ in
            cancelOperation()
            showsAllAttachments = false
            quickLookRequest = nil
            hoveredID = nil
            focusedID = nil
        }
        .onDisappear { cancelOperation() }
    }

    func card(_ attachment: MessageAttachment) -> some View {
        let presentationID = attachment.presentationID
        let isHovered = hoveredID == presentationID
        let isFocused = focusedID == presentationID
        let isBusy = busyID == presentationID

        return Button {
            run(attachment, failureMessage: "This attachment could not be opened.") { path in
                guard let request = AttachmentQuickLookRequest(path: path) else {
                    return false
                }
                quickLookRequest = request
                return true
            } action: {
                try await store.openAttachment(attachment)
            }
        } label: {
            HStack(spacing: 7) {
                Image(nsImage: NSWorkspace.shared.icon(
                    for: ThreadAttachmentPresentation.contentType(for: attachment)
                ))
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 18, height: 18)
                .opacity(isBusy ? 0.58 : 1)
                .accessibilityHidden(true)

                Text(attachment.filename)
                    .mailTypography(13)
                    .foregroundStyle(AppPalette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 232, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(AttachmentChipButtonStyle(
            isHovered: isHovered,
            isFocused: isFocused,
            isBusy: isBusy,
            reduceMotion: reduceMotion
        ))
        .focused($focusedID, equals: presentationID)
        .onHover { hovered in
            if hovered {
                hoveredID = presentationID
            } else if hoveredID == presentationID {
                hoveredID = nil
            }
        }
        .accessibilityLabel(Text(attachment.filename))
        .accessibilityHint(Text("Opens in Quick Look"))
        .accessibilityValue(Text(isBusy ? "Opening, \(attachment.detailLabel)" : attachment.detailLabel))
        .help("\(attachment.filename) · \(attachment.detailLabel)")
        .contextMenu {
            Button("Save to Downloads") {
                run(attachment, failureMessage: "This attachment could not be saved.") { path in
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    return true
                } action: {
                    try await store.saveAttachmentToDownloads(attachment)
                }
            }
            .disabled(busyID != nil)
        }
        .disabled(busyID != nil)
    }

    /// Shared busy-guarded download flow for open/save.
    func run(
        _ attachment: MessageAttachment,
        failureMessage: String,
        onSuccess: @escaping (String) -> Bool,
        action: @escaping () async throws -> String
    ) {
        guard busyID == nil else { return }
        let token = UUID()
        operationToken = token
        busyID = attachment.presentationID
        errorMessage = nil
        operationTask = Task { @MainActor in
            do {
                let path = try await action()
                try Task.checkCancellation()
                guard operationToken == token,
                      store.openedThreadID == threadID
                else { return }
                if !onSuccess(path) {
                    errorMessage = failureMessage
                }
            } catch is CancellationError {
                return
            } catch {
                guard operationToken == token,
                      store.openedThreadID == threadID
                else { return }
                errorMessage = failureMessage
            }
            if operationToken == token {
                busyID = nil
                operationToken = nil
                operationTask = nil
            }
        }
    }

    private func cancelOperation() {
        operationTask?.cancel()
        operationTask = nil
        operationToken = nil
        busyID = nil
        errorMessage = nil
    }
}

private struct AttachmentChipButtonStyle: ButtonStyle {
    let isHovered: Bool
    let isFocused: Bool
    let isBusy: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        configuration.label
            .background {
                shape.fill(
                    configuration.isPressed || isBusy
                        ? AppPalette.bgActive
                        : (isHovered ? AppPalette.bgHover : AppPalette.bgSurface)
                )
            }
            .overlay {
                shape.stroke(
                    isFocused
                        ? AppPalette.textSecondary.opacity(0.75)
                        : AppPalette.textMuted.opacity(isHovered ? 0.62 : 0.45),
                    lineWidth: isFocused ? 2 : 1
                )
            }
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.08),
                value: configuration.isPressed
            )
    }
}
