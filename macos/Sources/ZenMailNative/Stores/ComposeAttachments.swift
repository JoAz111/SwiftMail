// SPDX-License-Identifier: MIT

import Foundation
import UniformTypeIdentifiers

extension MailStore {
    var composeAccountID: String? { visibleAccountID }

    func stageOutgoingFiles(
        _ urls: [URL],
        existing: [OutgoingAttachment] = [],
        accountID: String,
        draftID: String
    ) async throws -> [OutgoingAttachment] {
        var staged: [OutgoingAttachment] = []
        do {
            for url in urls {
                let mimeType = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                let attachment = try await engine.stageOutgoingAttachment(
                    fileURL: url,
                    filename: url.lastPathComponent,
                    mimeType: mimeType,
                    accountID: accountID,
                    draftID: draftID
                )
                staged.append(attachment)
                try OutgoingAttachmentPolicy.validateSourceBytes(existing + staged)
            }
            return staged
        } catch {
            for attachment in staged {
                try? await engine.discardStagedOutgoingAttachment(
                    attachment,
                    accountID: accountID,
                    draftID: draftID
                )
            }
            throw error
        }
    }

    func consumePreparedAttachments(accountID: String, draftID: String) async throws -> [OutgoingAttachment] {
        try await consumePreparedForward(accountID: accountID, draftID: draftID).attachments
    }

    func consumePreparedForward(accountID: String, draftID: String) async throws -> PreparedForwardContent {
        let key = DraftOperationKey(accountID: accountID, draftID: draftID)
        guard var preparation = attachmentPreparationTasks[key], !preparation.consumed else {
            return PreparedForwardContent(quotedHTML: "", plainTextPreview: "", attachments: [])
        }
        preparation.consumed = true
        attachmentPreparationTasks[key] = preparation
        do {
            let result = try await preparation.task.value
            if attachmentPreparationTasks[key]?.token == preparation.token {
                attachmentPreparationTasks.removeValue(forKey: key)
            }
            return result
        } catch {
            if attachmentPreparationTasks[key]?.token == preparation.token {
                attachmentPreparationTasks.removeValue(forKey: key)
            }
            throw error
        }
    }

    func beginComposeSend(_ context: ComposeAttachmentCompletionContext) -> Bool {
        // A locally disabled editor prevents duplicate dispatch for the same
        // presentation. A later generation must not be trapped behind an old
        // Gmail request that outlived the window which started it.
        guard composeSendOwner != context else { return false }
        composeSendOwner = context
        return true
    }

    func finishComposeSend(_ context: ComposeAttachmentCompletionContext) {
        guard composeSendOwner == context else { return }
        composeSendOwner = nil
    }

    func cancelAttachmentPreparation(accountID: String, draftID: String) async {
        let key = DraftOperationKey(accountID: accountID, draftID: draftID)
        guard let preparation = attachmentPreparationTasks.removeValue(forKey: key) else { return }
        preparation.task.cancel()
        // Once a consumer has claimed a successful result it owns the staged
        // files. Otherwise cancellation owns any result that crossed the finish
        // line before cancellation was observed and must release those bytes.
        do {
            let prepared = try await preparation.task.value
            guard !preparation.consumed else { return }
            await discardOutgoingAttachments(
                prepared.attachments,
                accountID: accountID,
                draftID: draftID
            )
        } catch {
            // The preparation task owns rollback of any partial result. Awaiting
            // it here makes that cleanup part of cancellation's completion.
        }
    }

    func discardOutgoingAttachment(
        _ attachment: OutgoingAttachment,
        accountID: String,
        draftID: String
    ) async {
        try? await engine.discardStagedOutgoingAttachment(
            attachment,
            accountID: accountID,
            draftID: draftID
        )
    }

    func discardOutgoingAttachments(
        _ attachments: [OutgoingAttachment],
        accountID: String,
        draftID: String
    ) async {
        for attachment in attachments {
            await discardOutgoingAttachment(attachment, accountID: accountID, draftID: draftID)
        }
    }

    func discardOutgoingDraftStaging(accountID: String, draftID: String) async {
        await cancelAttachmentPreparation(accountID: accountID, draftID: draftID)
        try? await engine.discardStagedOutgoingDraft(accountID: accountID, draftID: draftID)
    }

    /// Forward a natural-language snooze phrase to the backend parser.
    func parseSnoozeDate(_ input: String) async -> SnoozeOption? {
        (try? await engine.parseSnoozeDate(input)) ?? nil
    }
}
