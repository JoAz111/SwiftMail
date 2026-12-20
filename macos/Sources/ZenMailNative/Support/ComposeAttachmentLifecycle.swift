// SPDX-License-Identifier: MIT
//
// This file provides shared Compose Attachment Lifecycle helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation

enum ComposeDraftBodyProvenance: Equatable, Sendable {
    case machineSeed
    case persisted
}

struct ComposeDraftPersistenceCapture: Equatable, Sendable {
    let accountID: Account.ID
    let draftID: String

    func request(
        to: [String],
        cc: [String],
        bcc: [String],
        subject: String,
        bodyHTML: String,
        attachments: [OutgoingAttachment]
    ) -> DraftSaveRequest {
        DraftSaveRequest(
            draftID: draftID,
            mode: .compose,
            threadID: nil,
            replyToRFCMessageID: nil,
            to: to,
            cc: cc,
            bcc: bcc,
            subject: subject,
            bodyHTML: bodyHTML,
            attachments: attachments
        )
    }

    static func hasPersistedUserContent(
        _ request: DraftSaveRequest,
        machineSeedBodyHTML: String,
        bodyProvenance: ComposeDraftBodyProvenance
    ) -> Bool {
        !request.to.isEmpty
            || !request.cc.isEmpty
            || !request.bcc.isEmpty
            || !request.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (bodyProvenance == .persisted
                && !request.bodyHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || request.bodyHTML != machineSeedBodyHTML
            || !request.attachments.isEmpty
    }
}

struct ComposeAttachmentCompletionContext: Equatable, Sendable {
    let generation: UUID
    let accountID: Account.ID
    let draftID: String

    func matches(_ current: Self) -> Bool { self == current }
}

struct PreparedForwardContent: Equatable, Sendable {
    let quotedHTML: String
    let plainTextPreview: String
    let attachments: [OutgoingAttachment]
}

struct ComposeForwardBodyState: Equatable, Sendable {
    var userHTML: String
    private(set) var quotedHTML: String
    private(set) var plainTextPreview: String

    var outgoingHTML: String { userHTML + quotedHTML }

    mutating func replaceMachineQuote(html: String, plainTextPreview: String) {
        quotedHTML = html
        self.plainTextPreview = plainTextPreview
    }

    func outgoingHTML(userHTML: String) -> String { userHTML + quotedHTML }
}

@MainActor
enum ComposeSendOwnership {
    @discardableResult
    static func applyIfCurrent(
        captured: ComposeAttachmentCompletionContext,
        current: ComposeAttachmentCompletionContext?,
        overlayOpen: Bool,
        _ action: () -> Void
    ) -> Bool {
        guard overlayOpen, current.map(captured.matches) == true else { return false }
        action()
        return true
    }
}

/// Applies an asynchronous send result only to the presentation that started
/// it. A reply or compose window may be closed and reopened while Gmail is
/// still responding; in that case the new editor owns all of its state.
@MainActor
enum SendPresentationCompletion {
    static func run(
        captured: ComposeAttachmentCompletionContext,
        operation: () async throws -> Void,
        current: () -> ComposeAttachmentCompletionContext?,
        onSuccess: () -> Void,
        onFailure: (Error) -> Void,
        onFinish: () -> Void
    ) async {
        do {
            try await operation()
            guard current().map(captured.matches) == true else { return }
            onSuccess()
            onFinish()
        } catch {
            guard current().map(captured.matches) == true else { return }
            onFailure(error)
            onFinish()
        }
    }
}

struct ComposeSendCapture: Equatable, Sendable {
    let context: ComposeAttachmentCompletionContext
    let to: [String]
    let cc: [String]
    let bcc: [String]
    let subject: String
    let bodyHTML: String
    /// The From alias at the instant Send was pressed. Keeping it in the
    /// immutable capture prevents later picker changes from affecting an
    /// already-dispatched send.
    let fromIdentity: SendAsIdentity?

    init(
        context: ComposeAttachmentCompletionContext,
        to: [String],
        cc: [String],
        bcc: [String],
        subject: String,
        bodyHTML: String,
        fromIdentity: SendAsIdentity? = nil
    ) {
        self.context = context
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.bodyHTML = bodyHTML
        self.fromIdentity = fromIdentity
    }

    func email(bodyHTML: String? = nil, attachments: [OutgoingAttachment]) -> OutgoingEmail {
        OutgoingEmail(
            to: to,
            cc: cc,
            bcc: bcc,
            subject: subject,
            bodyHTML: bodyHTML ?? self.bodyHTML,
            fromIdentity: fromIdentity,
            draftID: context.draftID,
            attachments: attachments
        )
    }

    /// Builds a forward from the click-time user HTML plus the independently
    /// prepared machine quote. No HTML transform is accepted here by design,
    /// so user-authored CID-looking content and signatures remain untouched.
    func email(
        forwardBody: ComposeForwardBodyState?,
        attachments: [OutgoingAttachment]
    ) -> OutgoingEmail {
        email(
            bodyHTML: forwardBody?.outgoingHTML(userHTML: bodyHTML) ?? bodyHTML,
            attachments: attachments
        )
    }
}

enum ComposeAttachmentMerge {
    static func merge(
        current: [OutgoingAttachment],
        additions: [OutgoingAttachment],
        removedIDs: Set<OutgoingAttachment.ID> = []
    ) throws -> [OutgoingAttachment] {
        var merged = current
        for attachment in additions
        where !removedIDs.contains(attachment.id)
            && !merged.contains(where: { $0.id == attachment.id }) {
            merged.append(attachment)
        }
        try OutgoingAttachmentPolicy.validateSourceBytes(merged)
        return merged
    }
}

enum ComposeAttachmentBatchApplication {
    static func apply(
        current: [OutgoingAttachment],
        additions: [OutgoingAttachment],
        removedIDs: Set<OutgoingAttachment.ID> = [],
        discardAdditions: ([OutgoingAttachment]) async -> Void
    ) async throws -> [OutgoingAttachment] {
        do {
            return try ComposeAttachmentMerge.merge(
                current: current,
                additions: additions,
                removedIDs: removedIDs
            )
        } catch {
            await discardAdditions(additions)
            throw error
        }
    }
}

enum OutgoingAttachmentRemovalTransaction {
    static func run(
        persistManifestRemoval: () async -> Bool,
        deleteStagedBytes: () async -> Void
    ) async -> Bool {
        guard await persistManifestRemoval() else { return false }
        await deleteStagedBytes()
        return true
    }
}

@MainActor
enum ComposeAttachmentSendSnapshot {
    static func capture(
        after preparation: Task<Void, Never>?,
        attachments: () -> [OutgoingAttachment]
    ) async -> [OutgoingAttachment] {
        await preparation?.value
        return attachments()
    }
}
