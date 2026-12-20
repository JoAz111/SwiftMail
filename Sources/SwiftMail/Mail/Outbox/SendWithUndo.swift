// SPDX-License-Identifier: MIT

import MailFormats
import Foundation

extension MailStore {
    /// Send an email through the backend. Throws on failure so the compose UI
    /// can keep the draft on screen instead of losing it. A send issued while
    /// another is in flight is ignored.
    @discardableResult
    func send(_ email: OutgoingEmail) async throws -> SentMessageResult {
        if isTutorialMode {
            return await tutorialSend(email)
        }
        guard !isSending else {
            return SentMessageResult(
                gmailMessageID: "",
                threadID: email.threadID ?? "",
                date: Date(),
                senderEmail: "",
                bodyHTML: email.bodyHTML,
                subject: email.subject,
                rfcMessageID: ""
            )
        }
        isSending = true
        defer { isSending = false }
        let result: SentMessageResult
        if let accountID = visibleAccountID {
            result = try await engine.send(email, accountID: accountID)
        } else {
            result = try await engine.send(email)
        }
        if email.draftID != nil {
            removeSentDraftThread(result.threadID)
        }
        return result
    }

    func send(_ email: OutgoingEmail, accountID: String) async throws -> SentMessageResult {
        if isTutorialMode { return await tutorialSend(email) }
        guard !isSending else { throw OutgoingAttachmentError.unavailable }
        isSending = true
        defer { isSending = false }
        let result = try await engine.send(email, accountID: accountID)
        if email.draftID != nil {
            removeSentDraftThread(result.threadID)
        }
        return result
    }

    /// Persists a send through the shared operation executor. A non-zero undo
    /// window closes compose immediately while the durable queue waits to
    /// dispatch; zero seconds preserves immediate-send behavior.
    @discardableResult
    func sendWithUndo(
        _ email: OutgoingEmail, accountID: String, delaySeconds: Int
    ) async throws -> PendingSendPresentation? {
        if isTutorialMode {
            _ = await tutorialSend(email)
            return nil
        }
        guard !isSending else { throw OutgoingAttachmentError.unavailable }
        guard email.draftID?.isEmpty == false else { throw SendOperationError.missingDraft }

        let requestID = uuid()
        let createdAt = Date()
        let presentationID = requestID
        pendingSends.append(PendingSendPresentation(
            id: presentationID, actionID: nil, accountID: accountID, createdAt: createdAt,
            executeAfter: createdAt.addingTimeInterval(TimeInterval(max(0, delaySeconds))),
            email: email,
            phase: delaySeconds > 0 ? .scheduling : .dispatching
        ))
        isSending = true
        defer { isSending = false }
        let envelope = await operations.executeDirectUserSend(
            SendMailInput(schemaVersion: 1, email: email, delaySeconds: delaySeconds),
            accountID: accountID,
            requestID: requestID
        )
        guard case .success(_, let output) = envelope.outcome,
              case .send(let actionID, let executeAfterMilliseconds, let isPending) = output
        else {
            pendingSends.removeAll { $0.id == presentationID }
            throw SendOperationError.failed
        }

        let presentation = PendingSendPresentation(
            id: presentationID,
            actionID: actionID,
            accountID: accountID,
            createdAt: createdAt,
            executeAfter: Date(timeIntervalSince1970: TimeInterval(executeAfterMilliseconds) / 1_000),
            email: email,
            phase: isPending
                ? (executeAfterMilliseconds > Int64(Date().timeIntervalSince1970 * 1_000) ? .undoable : .dispatching)
                : .awaitingConfirmation
        )
        if let index = pendingSends.firstIndex(where: { $0.id == presentationID }) {
            pendingSends[index] = presentation
        }

        if presentation.phase == .dispatching {
            // A due action can still be running or retrying. It has no undo
            // window and Gmail has not yet acknowledged delivery.
            showNotice("Delivery pending. Check Message → Outbox.")
            return presentation
        }
        guard isPending else {
            guard let threadID = email.threadID, !threadID.isEmpty else {
                pendingSends.removeAll { $0.id == presentationID }
                return nil
            }
            if threadID == openedThreadID, accountID == visibleAccountID {
                loadMessages(for: threadID, force: true)
            } else {
                pendingSends.removeAll { $0.id == presentationID }
            }
            return nil
        }
        return presentation
    }

    @MainActor
    func calendarResponse(for message: MailMessage) -> ICSRSVPResponse? {
        if let response = calendarResponses[message.id] { return response }
        guard let accountEmail = activeAccountEmail,
              let status = message.calendarInvite?.attendees.first(where: {
                  $0.email.caseInsensitiveCompare(accountEmail) == .orderedSame
              })?.participationStatus else { return nil }
        switch status {
        case .accepted: return .accepted
        case .tentative: return .tentative
        case .declined: return .declined
        case .needsAction, .delegated: return nil
        }
    }

    /// Applies the response optimistically, then sends through the exact
    /// account/thread-scoped privileged operation. A failed operation rolls
    /// back only the response started by this call so a later action wins.
    @MainActor
    @discardableResult
    func respondToInvite(
        _ message: MailMessage,
        response: ICSRSVPResponse
    ) -> Task<Bool, Never> {
        guard let accountID = visibleAccountID,
              let messageID = message.gmailMessageID,
              !messageID.isEmpty,
              message.calendarInvite?.method == .request,
              message.calendarInvite?.organizer != nil,
              calendarResponse(for: message) == nil else {
            return Task { false }
        }
        calendarResponses[message.id] = response
        let requestID = uuid()
        return Task { @MainActor [operations] in
            let envelope = await operations.executeDirectUserInviteResponse(
                RespondToInviteInput(
                    schemaVersion: 1,
                    threadID: message.threadID,
                    messageID: messageID,
                    response: response
                ),
                accountID: accountID,
                requestID: requestID
            )
            guard case .success(_, .send) = envelope.outcome else {
                if self.calendarResponses[message.id] == response {
                    self.calendarResponses[message.id] = nil
                }
                return false
            }
            return true
        }
    }
}
