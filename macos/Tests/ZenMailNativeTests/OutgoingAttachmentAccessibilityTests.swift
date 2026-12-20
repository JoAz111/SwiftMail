// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Outgoing Attachment Accessibility Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Outgoing attachment accessibility")
struct OutgoingAttachmentAccessibilityTests {
    @Test func surfacesHaveExplicitPickerAndDropDescriptionsWithStableIdentifiers() {
        let composePicker = OutgoingAttachmentAccessibility.picker(
            for: .compose,
            isEnabled: true
        )
        let replyPicker = OutgoingAttachmentAccessibility.picker(
            for: .reply,
            isEnabled: false
        )
        let composeDrop = OutgoingAttachmentAccessibility.dropTarget(
            for: .compose,
            isEnabled: true
        )
        let replyDrop = OutgoingAttachmentAccessibility.dropTarget(
            for: .reply,
            isEnabled: false
        )

        #expect(composePicker.identifier == "compose.attachments.picker")
        #expect(replyPicker.identifier == "reply.attachments.picker")
        #expect(composeDrop.identifier == "compose.attachments.drop-target")
        #expect(replyDrop.identifier == "reply.attachments.drop-target")
        #expect(composePicker.label == "Add attachments to message")
        #expect(replyPicker.label == "Add attachments to reply")
        #expect(composeDrop.label == "Message body and attachment drop target")
        #expect(replyDrop.label == "Reply body and attachment drop target")
        #expect(composePicker.value == "Available")
        #expect(replyPicker.value == "Unavailable while sending")
        #expect(composeDrop.value == "Available")
        #expect(replyDrop.value == "Unavailable while sending")

        for descriptor in [composePicker, replyPicker, composeDrop, replyDrop] {
            #expect(!descriptor.label.isEmpty)
            #expect(!descriptor.hint.isEmpty)
            #expect(!descriptor.value.isEmpty)
            #expect(!descriptor.help.isEmpty)
        }
    }

    @Test func chipAndRemoveDescriptionsUseSafeBasenameSizeAndOpaqueIdentifierOnly() {
        let opaqueID = "2d80ba5d-9cdd-4dfa-96a6-2c73c8779c82"
        let attachment = OutgoingAttachment(
            id: opaqueID,
            filename: #"C:\Users\alice\Private\quarterly-report.pdf"#,
            mimeType: "application/pdf",
            byteCount: 2_048
        )
        let expectedSize = ByteCountFormatter.string(fromByteCount: 2_048, countStyle: .file)

        let chip = OutgoingAttachmentAccessibility.chip(for: attachment, surface: .compose)
        let remove = OutgoingAttachmentAccessibility.remove(
            for: attachment,
            surface: .reply,
            isEnabled: true
        )

        #expect(chip.visibleLabel == "quarterly-report.pdf · \(expectedSize)")
        #expect(chip.label == "Attachment quarterly-report.pdf")
        #expect(chip.value == expectedSize)
        #expect(chip.identifier == "compose.attachments.chip.\(opaqueID)")
        #expect(remove.label == "Remove quarterly-report.pdf")
        #expect(remove.value == expectedSize)
        #expect(remove.identifier == "reply.attachments.remove.\(opaqueID)")

        for identifier in [chip.identifier, remove.identifier] {
            #expect(!identifier.contains("alice"))
            #expect(!identifier.contains("Private"))
            #expect(!identifier.contains("quarterly-report.pdf"))
            #expect(!identifier.contains("/"))
            #expect(!identifier.contains(#"\"#))
        }
    }

    @Test func panelCopyExplainsMultiFileAttachmentSelectionForEachSurface() {
        let compose = OutgoingAttachmentAccessibility.openPanel(for: .compose)
        let reply = OutgoingAttachmentAccessibility.openPanel(for: .reply)

        #expect(compose.title == "Add Attachments")
        #expect(reply.title == "Add Attachments")
        #expect(compose.prompt == "Attach")
        #expect(reply.prompt == "Attach")
        #expect(compose.message == "Choose one or more files to attach to this message.")
        #expect(reply.message == "Choose one or more files to attach to this reply.")
    }

    @Test func malformedAttachmentIDCannotLeakAPathThroughAutomationIdentifiers() {
        let attachment = OutgoingAttachment(
            id: "/Users/alice/Private/report.pdf",
            filename: "report.pdf",
            mimeType: "application/pdf",
            byteCount: 1
        )

        let chip = OutgoingAttachmentAccessibility.chip(for: attachment, surface: .compose)
        let remove = OutgoingAttachmentAccessibility.remove(
            for: attachment,
            surface: .compose,
            isEnabled: true
        )

        #expect(chip.identifier == "compose.attachments.chip.invalid-id")
        #expect(remove.identifier == "compose.attachments.remove.invalid-id")
        #expect(!chip.identifier.contains("Users"))
        #expect(!remove.identifier.contains("report.pdf"))
    }

    @Test func filenameShapedAndNoncanonicalIDsFailClosedInsteadOfLeaking() {
        for unsafeID in [
            "private-payroll",
            "2D80BA5D-9CDD-4DFA-96A6-2C73C8779C82",
            "2d80ba5d9cdd4dfa96a62c73c8779c82",
        ] {
            let attachment = OutgoingAttachment(
                id: unsafeID,
                filename: "private-payroll.pdf",
                mimeType: "application/pdf",
                byteCount: 1
            )

            let chip = OutgoingAttachmentAccessibility.chip(for: attachment, surface: .compose)
            let remove = OutgoingAttachmentAccessibility.remove(
                for: attachment,
                surface: .reply,
                isEnabled: true
            )

            #expect(chip.identifier == "compose.attachments.chip.invalid-id")
            #expect(remove.identifier == "reply.attachments.remove.invalid-id")
            #expect(!chip.identifier.localizedCaseInsensitiveContains("payroll"))
        }
    }

    @Test func sharedPickerChipAndRemoveControlsKeepAccessibilityContracts() throws {
        let source = try AttachmentAccessibilitySourceContract.viewSource("ComposeChrome.swift")
        let toolbar = try AttachmentAccessibilitySourceContract.block(
            startingWith: "struct ComposeFormatToolbar: View",
            in: source
        )
        let picker = try AttachmentAccessibilitySourceContract.block(
            startingWith: "private var attachmentPickerButton: some View",
            in: toolbar
        )
        let chips = try AttachmentAccessibilitySourceContract.block(
            startingWith: "struct OutgoingAttachmentChips: View",
            in: source
        )

        #expect(picker.contains("OutgoingAttachmentAccessibility.picker("))
        #expect(picker.contains("isEnabled: !attachmentPickerDisabled"))
        #expect(picker.contains("Image(systemName: \"paperclip\")"))
        #expect(picker.contains(".disabled(attachmentPickerDisabled)"))
        #expect(AttachmentAccessibilitySourceContract.count(".accessibilityHidden(true)", in: picker) == 1)
        for modifier in [
            ".accessibilityLabel(Text(descriptor.label))",
            ".accessibilityHint(Text(descriptor.hint))",
            ".accessibilityValue(Text(descriptor.value))",
            ".accessibilityIdentifier(descriptor.identifier)",
            ".help(descriptor.help)",
        ] {
            #expect(picker.contains(modifier))
        }

        #expect(chips.contains("OutgoingAttachmentAccessibility.chip("))
        #expect(chips.contains("OutgoingAttachmentAccessibility.remove("))
        #expect(chips.contains("isEnabled: !removalDisabled"))
        #expect(chips.contains(".disabled(removalDisabled)"))
        #expect(chips.contains("Image(systemName: \"paperclip\")"))
        #expect(chips.contains("Image(systemName: \"xmark\")"))
        #expect(AttachmentAccessibilitySourceContract.count(".accessibilityHidden(true)", in: chips) == 2)
        for modifier in [
            ".accessibilityLabel(Text(",
            ".accessibilityHint(Text(",
            ".accessibilityValue(Text(",
            ".accessibilityIdentifier(",
            ".help(",
        ] {
            #expect(AttachmentAccessibilitySourceContract.count(modifier, in: chips) == 2)
        }
    }

    @Test func composeSurfaceKeepsCompleteAttachmentControlWiring() throws {
        try AttachmentAccessibilitySourceContract.expectSurface(
            filename: "Overlays.swift",
            surface: ".compose"
        )
    }

    @Test func replySurfaceKeepsCompleteAttachmentControlWiring() throws {
        try AttachmentAccessibilitySourceContract.expectSurface(
            filename: "ReadingPaneView.swift",
            surface: ".reply"
        )
    }
}

private enum AttachmentAccessibilitySourceContract {
    enum ContractError: Error {
        case missingMarker(String)
        case unbalancedBlock(String)
    }

    static func viewSource(_ filename: String) throws -> String {
        let testsURL = URL(fileURLWithPath: #filePath)
        let sourceURL = testsURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative/Views")
            .appendingPathComponent(filename)
        return try String(contentsOf: sourceURL, encoding: .utf8)
    }

    /// Extracts only the declaration that owns the contract. Brace matching
    /// keeps these tests independent of unrelated changes elsewhere in a view.
    static func block(startingWith marker: String, in source: String) throws -> String {
        guard let markerRange = source.range(of: marker),
              let openingBrace = source[markerRange.upperBound...].firstIndex(of: "{")
        else { throw ContractError.missingMarker(marker) }

        var depth = 0
        var index = openingBrace
        while index < source.endIndex {
            switch source[index] {
            case "{":
                depth += 1
            case "}":
                depth -= 1
                if depth == 0 {
                    return String(source[markerRange.lowerBound...index])
                }
            default:
                break
            }
            index = source.index(after: index)
        }
        throw ContractError.unbalancedBlock(marker)
    }

    static func segment(from start: String, through end: String, in source: String) throws -> String {
        guard let startRange = source.range(of: start),
              let endRange = source.range(
                of: end,
                range: startRange.lowerBound..<source.endIndex
              )
        else { throw ContractError.missingMarker("\(start) … \(end)") }
        return String(source[startRange.lowerBound..<endRange.upperBound])
    }

    static func count(_ needle: String, in source: String) -> Int {
        source.components(separatedBy: needle).count - 1
    }

    static func expectSurface(filename: String, surface: String) throws {
        let source = try viewSource(filename)
        let drop = try segment(
            from: ".dropDestination(for: URL.self",
            through: ".help(attachmentDropDescriptor.help)",
            in: source
        )
        let chips = try segment(
            from: "OutgoingAttachmentChips(",
            through: "removalDisabled: isSending",
            in: source
        )
        let toolbar = try segment(
            from: "ComposeFormatToolbar(",
            through: "attachmentPickerDisabled: isSending",
            in: source
        )
        let panel = try block(startingWith: "private func chooseAttachments()", in: source)

        #expect(drop.contains(".dropDestination(for: URL.self, isEnabled: !isSending)"))
        #expect(drop.contains("guard !urls.isEmpty else { return }"))
        #expect(drop.contains(".accessibilityElement(children: .contain)"))
        #expect(drop.contains(".accessibilityLabel(Text(attachmentDropDescriptor.label))"))
        #expect(drop.contains(".accessibilityHint(Text(attachmentDropDescriptor.hint))"))
        #expect(drop.contains(".accessibilityValue(Text(attachmentDropDescriptor.value))"))
        #expect(drop.contains(".accessibilityIdentifier(attachmentDropDescriptor.identifier)"))
        #expect(!drop.contains("return true"))

        #expect(chips.contains("surface: \(surface)"))
        #expect(chips.contains("onRemove: removeAttachment"))
        #expect(chips.contains("removalDisabled: isSending"))
        #expect(toolbar.contains("onAttach: chooseAttachments"))
        #expect(toolbar.contains("attachmentSurface: \(surface)"))
        #expect(toolbar.contains("attachmentPickerDisabled: isSending"))

        #expect(panel.contains("guard !isSending else { return }"))
        #expect(panel.contains("OutgoingAttachmentAccessibility.openPanel(for: \(surface))"))
        #expect(panel.contains("panel.title = descriptor.title"))
        #expect(panel.contains("panel.prompt = descriptor.prompt"))
        #expect(panel.contains("panel.message = descriptor.message"))
        #expect(panel.contains("panel.allowsMultipleSelection = true"))
        #expect(panel.contains("panel.canChooseDirectories = false"))
        #expect(panel.contains("panel.canChooseFiles = true"))
        #expect(panel.contains("panel.allowedContentTypes = [.data]"))
    }
}
