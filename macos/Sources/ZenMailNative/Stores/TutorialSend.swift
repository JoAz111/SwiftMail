// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    @MainActor
    func tutorialSend(_ email: OutgoingEmail) async -> SentMessageResult {
        let body = email.bodyHTML.isEmpty ? "<p>Sounds good!</p>" : email.bodyHTML
        if let threadID = email.threadID {
            let messageID = "msg-user-\(Int(Date().timeIntervalSince1970 * 1000))"
            let message = MailMessage(
                id: messageID,
                threadID: threadID,
                senderName: "You",
                senderEmail: "you@swiftmail.example",
                subject: email.subject,
                timestamp: Int64(Date().timeIntervalSince1970),
                bodyHTML: body,
                bodyText: nil,
                recipients: email.to.map { MessageRecipient(name: nil, email: $0, kind: "to") }
                    + email.cc.map { MessageRecipient(name: nil, email: $0, kind: "cc") }
            )
            tutorialMessages[threadID, default: []].append(message)
            if openedThreadID == threadID {
                openedMessages = tutorialMessages[threadID] ?? []
            }
            completeTutorialSendStep(.sendReply, requiredThreadID: "tut-sarah", actualThreadID: threadID)
            return SentMessageResult(
                gmailMessageID: messageID, threadID: threadID,
                date: Date(timeIntervalSince1970: TimeInterval(message.timestamp)),
                senderEmail: message.senderEmail ?? "", bodyHTML: body, subject: email.subject,
                rfcMessageID: message.rfcMessageID ?? ""
            )
        }

        let id = "tut-sent-\(Int(Date().timeIntervalSince1970 * 1000))"
        let subject = email.subject.isEmpty ? "No subject" : email.subject
        let sent = MailThread(
            id: id,
            sender: "You",
            senderEmail: "you@swiftmail.example",
            subject: subject,
            snippet: body.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            dateLabel: "",
            categories: [],
            avatarText: "Y",
            isUnread: false,
            bodyPreview: "",
            bodyHTML: body,
            date: Date()
        )
        tutorialSent.insert(sent, at: 0)
        tutorialMessages[id] = [
            MailMessage(
                id: "msg-\(id)",
                threadID: id,
                senderName: "You",
                senderEmail: "you@swiftmail.example",
                subject: subject,
                timestamp: Int64(Date().timeIntervalSince1970),
                bodyHTML: body,
                bodyText: nil,
                recipients: email.to.map { MessageRecipient(name: nil, email: $0, kind: "to") }
            ),
        ]
        completeTutorialSendStep(.sendCompose, requiredThreadID: nil, actualThreadID: nil)
        return SentMessageResult(
            gmailMessageID: "msg-\(id)", threadID: id, date: Date(),
            senderEmail: "you@swiftmail.example", bodyHTML: body, subject: subject,
            rfcMessageID: ""
        )
    }

    private func completeTutorialSendStep(
        _ step: TutorialStepID,
        requiredThreadID: MailThread.ID?,
        actualThreadID: MailThread.ID?
    ) {
        guard isTutorialMode,
              currentTutorialStep.id == step,
              requiredThreadID == nil || requiredThreadID == actualThreadID,
              completedTutorialSendSteps.insert(step.rawValue).inserted
        else { return }
        // The editor closes immediately after a successful send. Move to the
        // matching close/next step in that same turn so a fast Escape or key
        // press cannot observe the stale send step.
        advanceTutorialStep(animated: false)
    }
}
