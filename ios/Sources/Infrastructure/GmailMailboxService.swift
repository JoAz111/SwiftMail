import Foundation
import ZenMailCore

/// Adapts authenticated Gmail REST calls to the provider-neutral mailbox
/// contract shared by iPhone, App Intents, and Apple Watch.
actor GmailMailboxService: MailboxServing {
    private let accountEmail: String
    private let accountID: MailAccountID
    private let client: GmailRESTClient

    private var fetchedThreads: [MailThreadID: GmailThread] = [:]
    private var completedOperationIDs: Set<UUID> = []
    private var revision: UInt64 = 0

    init(accountEmail: String, client: GmailRESTClient) {
        let normalizedEmail = accountEmail
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        self.accountEmail = normalizedEmail
        accountID = MailAccountID(normalizedEmail)
        self.client = client
    }

    func fetchInbox() async throws -> MailboxSnapshot {
        let page = try await client.listInboxThreads(maxResults: 30)
        let client = client

        let indexedThreads = try await withThrowingTaskGroup(
            of: (Int, GmailThread).self
        ) { group in
            var nextIndex = 0
            let initialCount = min(6, page.threads.count)

            for index in 0..<initialCount {
                let reference = page.threads[index]
                group.addTask {
                    (
                        index,
                        try await client.getThread(
                            id: reference.id,
                            format: .full
                        )
                    )
                }
                nextIndex += 1
            }

            var results: [(Int, GmailThread)] = []
            while let result = try await group.next() {
                results.append(result)

                if nextIndex < page.threads.count {
                    let index = nextIndex
                    let reference = page.threads[index]
                    group.addTask {
                        (
                            index,
                            try await client.getThread(
                                id: reference.id,
                                format: .full
                            )
                        )
                    }
                    nextIndex += 1
                }
            }
            return results.sorted { $0.0 < $1.0 }
        }

        let mappedThreads = indexedThreads.compactMap { _, thread in
            map(thread)
        }
        fetchedThreads = Dictionary(
            uniqueKeysWithValues: indexedThreads.map { _, thread in
                (
                    MailThreadID(
                        accountID: accountID,
                        providerID: thread.id
                    ),
                    thread
                )
            }
        )
        revision &+= 1

        return MailboxSnapshot(
            accountID: accountID,
            inboxThreads: mappedThreads,
            revision: revision,
            totalCount: max(
                page.resultSizeEstimate ?? mappedThreads.count,
                mappedThreads.count
            ),
            nextPageToken: page.nextPageToken
        )
    }

    func perform(_ operation: MailOperation) async throws {
        guard operation.accountID == accountID else {
            throw MailWireError.accountMismatch(
                expected: accountID,
                actual: operation.accountID
            )
        }
        guard operation.hasConsistentAccountScope else {
            throw GmailMailboxServiceError.inconsistentOperation
        }
        guard completedOperationIDs.insert(operation.id).inserted else {
            return
        }

        do {
            try await perform(operation.action, id: operation.id)
            revision &+= 1
        } catch {
            completedOperationIDs.remove(operation.id)
            throw error
        }
    }

    private func perform(_ action: MailAction, id: UUID) async throws {
        switch action {
        case let .done(threadID):
            try await setInboxLabel(false, threadID: threadID)

        case let .later(threadID, _):
            guard fetchedThreads[threadID] != nil else {
                throw GmailMailboxServiceError.threadNotCached
            }
            throw GmailMailboxServiceError.snoozeRequiresDurableScheduler

        case let .reply(threadID, target, body):
            try await sendReply(body, threadID: threadID, target: target, id: id)

        case let .compose(recipients, subject, body):
            try await sendMessage(
                id: id, recipients: recipients,
                subject: subject,
                body: body
            )

        case let .restoreInbox(threadID):
            try await setInboxLabel(true, threadID: threadID)

        case let .trash(threadID):
            try await setTrashState(true, threadID: threadID)

        case let .restoreTrash(threadID):
            try await setTrashState(false, threadID: threadID)

        case .archiveLowAttentionBundle:
            throw GmailMailboxServiceError.bundleRequiresClassifier

        case .restoreLowAttentionBundle:
            throw GmailMailboxServiceError.bundleRequiresClassifier

        case .unsubscribe:
            throw GmailMailboxServiceError.unsubscribeRequiresListHeader
        }
    }

    private func setInboxLabel(
        _ isInInbox: Bool,
        threadID: MailThreadID
    ) async throws {
        guard threadID.accountID == accountID else {
            throw MailWireError.accountMismatch(
                expected: accountID,
                actual: threadID.accountID
            )
        }
        try await client.setInboxLabel(
            threadID: threadID.providerID,
            isInInbox: isInInbox
        )
    }

    private func setTrashState(
        _ isTrashed: Bool,
        threadID: MailThreadID
    ) async throws {
        guard threadID.accountID == accountID else {
            throw MailWireError.accountMismatch(
                expected: accountID,
                actual: threadID.accountID
            )
        }

        if isTrashed {
            try await client.trashThread(id: threadID.providerID)
        } else {
            try await client.untrashThread(id: threadID.providerID)
        }
    }

    private func sendReply(
        _ body: String,
        threadID: MailThreadID, target: String, id: UUID
    ) async throws {
        guard threadID.accountID == accountID else {
            throw MailWireError.accountMismatch(
                expected: accountID,
                actual: threadID.accountID
            )
        }
        guard let thread = fetchedThreads[threadID],
              let replyMessage = thread.messages.reversed().first(where: {
                  guard $0.id == target, let payload = $0.payload,
                        let from = header("From", in: payload),
                        let senderEmail = MailHeaderAddress.email(from: from)
                  else {
                      return false
                  }

                  return senderEmail.caseInsensitiveCompare(accountEmail)
                      != .orderedSame
              }),
              let payload = replyMessage.payload
        else {
            throw GmailMailboxServiceError.threadNotCached
        }

        let recipient = header("Reply-To", in: payload)
            ?? header("From", in: payload)
        guard let recipient, !recipient.isEmpty else {
            throw GmailMailboxServiceError.missingReplyRecipient
        }

        let originalSubject = header("Subject", in: payload) ?? ""
        let subject = originalSubject.range(
            of: "re:",
            options: [.anchored, .caseInsensitive]
        ) != nil
            ? originalSubject
            : "Re: \(originalSubject)"
        let messageID = header("Message-ID", in: payload)
            ?? header("Message-Id", in: payload)

        let message = try RFC822MessageBuilder.makeReply(
            from: accountEmail,
            to: recipient,
            subject: subject,
            body: body,
            inReplyTo: messageID
        )
        try Self.reserveSend(id)
        try await client.sendRFC822(
            message,
            threadID: threadID.providerID
        )
    }

    private func sendMessage(
        id: UUID, recipients: [String],
        subject: String,
        body: String
    ) async throws {
        let message = try RFC822MessageBuilder.makeMessage(
            from: accountEmail,
            to: recipients,
            subject: subject,
            body: body
        )
        try Self.reserveSend(id)
        try await client.sendRFC822(message)
    }

    // A repeated Watch transfer can outlive this process. Keep only recent
    // operation IDs. Never retry a write after an ambiguous network failure.
    private static let receiptLock = NSLock()

    private static func reserveSend(_ id: UUID) throws {
        try receiptLock.withLock {
            let folder = try FileManager.default.url(for: .applicationSupportDirectory,
                in: .userDomainMask, appropriateFor: nil, create: true)
            let file = folder.appendingPathComponent("send-receipts.json")
            var ids: [UUID]
            do { ids = try JSONDecoder().decode([UUID].self, from: Data(contentsOf: file)) }
            catch CocoaError.fileReadNoSuchFile { ids = [] }
            guard !ids.contains(id) else { throw GmailMailboxServiceError.previousSend }
            ids.append(id)
            try JSONEncoder().encode(ids.suffix(512)).write(to: file,
                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func map(_ thread: GmailThread) -> CompanionThread? {
        guard let latestMessage = thread.messages.last,
              let payload = latestMessage.payload
        else {
            return nil
        }

        let senderHeader = header("From", in: payload) ?? "Unknown sender"
        let sender = MailHeaderAddress.displayName(from: senderHeader)
        let senderEmail = MailHeaderAddress.email(from: senderHeader)
        let subject = header("Subject", in: payload) ?? "(No subject)"
        let recipients = MailHeaderAddress.addresses(
            from: header("To", in: payload) ?? ""
        )
        let body = PlainTextMailBody.extract(from: payload)
            ?? latestMessage.snippet
            ?? ""
        let receivedAt = latestMessage.internalDate
            .flatMap(Double.init)
            .map { Date(timeIntervalSince1970: $0 / 1_000) }
            ?? .now
        let normalizedLabels = Set(
            thread.messages
                .flatMap(\.labelIds)
                .map { $0.uppercased() }
        )
        let isStarred = normalizedLabels.contains("STARRED")
        let isUnread = normalizedLabels.contains("UNREAD")
        let isImportant = normalizedLabels.contains("IMPORTANT")
        let priority: MailPriority = isStarred || isImportant
            ? .high
            : .normal
        let urgencyReason: String? = if isStarred {
            "Starred in Gmail"
        } else if isImportant {
            "Marked important in Gmail"
        } else {
            nil
        }
        let hasListUnsubscribe = thread.messages.contains { message in
            guard let payload = message.payload,
                  let value = header("List-Unsubscribe", in: payload)
            else {
                return false
            }
            return !value.trimmingCharacters(
                in: .whitespacesAndNewlines
            ).isEmpty
        }
        let category = MailCategoryClassifier.classify(
            senderName: sender,
            senderEmail: senderEmail,
            subject: subject,
            preview: latestMessage.snippet ?? "",
            body: body,
            labels: normalizedLabels.sorted(),
            hasListUnsubscribe: hasListUnsubscribe
        )

        return CompanionThread(
            id: thread.id,
            accountID: accountID,
            sender: sender,
            senderEmail: senderEmail,
            subject: subject,
            body: body,
            preview: latestMessage.snippet ?? body,
            recipients: recipients,
            priority: priority,
            category: category,
            isUnread: isUnread,
            isStarred: isStarred,
            urgencyReason: urgencyReason,
            receivedAt: receivedAt,
            replyMessageID: latestMessage.id
        )
    }

    private func header(
        _ name: String,
        in payload: GmailMessagePart
    ) -> String? {
        payload.headers.first {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }?.value
    }
}

private enum PlainTextMailBody {
    static func extract(from part: GmailMessagePart) -> String? {
        if part.mimeType?.caseInsensitiveCompare("text/plain") == .orderedSame,
           let encoded = part.body?.data,
           let data = decodeBase64URL(encoded),
           let text = String(data: data, encoding: .utf8)
        {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        for child in part.parts {
            if let text = extract(from: child), !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private static func decodeBase64URL(_ value: String) -> Data? {
        var base64 = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder != 0 {
            base64.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: base64)
    }
}

private enum MailHeaderAddress {
    static func displayName(from value: String) -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let opening = value.lastIndex(of: "<") else {
            return value
        }

        let name = String(value[..<opening])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return name.isEmpty ? email(from: value) ?? value : name
    }

    static func email(from value: String) -> String? {
        guard let opening = value.lastIndex(of: "<"),
              let closing = value[opening...].firstIndex(of: ">")
        else {
            let candidate = value.trimmingCharacters(
                in: .whitespacesAndNewlines
            )
            return candidate.contains("@") ? candidate : nil
        }

        let address = value[value.index(after: opening)..<closing]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return address.contains("@") ? address : nil
    }

    static func addresses(from value: String) -> [String] {
        value.split(separator: ",").compactMap {
            email(from: String($0))
        }
    }
}

private enum RFC822MessageBuilder {
    static func makeReply(
        from: String,
        to: String,
        subject: String,
        body: String,
        inReplyTo: String?
    ) throws -> Data {
        let safeFrom = try headerValue(from)
        let safeTo = try headerValue(to)
        let safeSubject = try headerValue(subject)
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else {
            throw GmailMailboxServiceError.emptyReply
        }

        var lines = [
            "From: \(safeFrom)",
            "To: \(safeTo)",
            "Subject: \(safeSubject)",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: 8bit",
        ]

        if let inReplyTo, !inReplyTo.isEmpty {
            let safeMessageID = try headerValue(inReplyTo)
            lines.append("In-Reply-To: \(safeMessageID)")
            lines.append("References: \(safeMessageID)")
        }

        lines.append("")
        lines.append(
            trimmedBody.replacingOccurrences(of: "\n", with: "\r\n")
        )
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    static func makeMessage(
        from: String,
        to recipients: [String],
        subject: String,
        body: String
    ) throws -> Data {
        let normalizedRecipients = recipients
            .map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
        guard !normalizedRecipients.isEmpty else {
            throw GmailMailboxServiceError.missingComposeRecipient
        }

        let safeRecipients = try normalizedRecipients.map(headerValue)
        let safeFrom = try headerValue(from)
        let safeSubject = try headerValue(subject)
        let trimmedBody = body.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        guard !trimmedBody.isEmpty else {
            throw GmailMailboxServiceError.emptyReply
        }

        let lines = [
            "From: \(safeFrom)",
            "To: \(safeRecipients.joined(separator: ", "))",
            "Subject: \(safeSubject)",
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: 8bit",
            "",
            trimmedBody.replacingOccurrences(of: "\n", with: "\r\n"),
        ]
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    private static func headerValue(_ value: String) throws -> String {
        guard !value.contains("\r"), !value.contains("\n") else {
            throw GmailMailboxServiceError.invalidHeader
        }
        return value
    }
}

private enum GmailMailboxServiceError: LocalizedError {
    case bundleRequiresClassifier
    case emptyReply
    case inconsistentOperation
    case previousSend
    case invalidHeader
    case missingComposeRecipient
    case missingReplyRecipient
    case snoozeRequiresDurableScheduler
    case threadNotCached
    case unsubscribeRequiresListHeader

    var errorDescription: String? {
        switch self {
        case .bundleRequiresClassifier:
            "Low-attention bundle actions need ZenMail’s classifier state."
        case .emptyReply:
            "A reply cannot be empty."
        case .previousSend:
            "This send was already attempted. Check Gmail’s Sent folder before trying again."
        case .inconsistentOperation:
            "The mail operation is not scoped to this Gmail account."
        case .invalidHeader:
            "The reply contains an invalid mail header."
        case .missingComposeRecipient:
            "Add at least one recipient before sending."
        case .missingReplyRecipient:
            "Gmail did not provide a reply address for this message."
        case .snoozeRequiresDurableScheduler:
            "Later needs ZenMail’s durable local scheduler before it can change Gmail."
        case .threadNotCached:
            "Refresh this thread before changing it."
        case .unsubscribeRequiresListHeader:
            "This sender did not provide a verified unsubscribe action."
        }
    }
}
