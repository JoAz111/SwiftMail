// SPDX-License-Identifier: MIT

#if (ZENMAIL_GOLDENS && DEBUG) || ZENMAIL_WINDOW_SAMPLE
import Darwin
import Foundation
import GoogleAPIClientForREST_Gmail

private struct SampleRepairInterruption: Error {}

/// Local endpoint for the restart journey and isolated window measurements.
/// It has no URLSession, tokens or Gmail adapter.
actor SampleTransport: NativeGmailDraftService, NativeGmailActionService {
    let folder: URL
    let interrupt: Bool
    let windowSample: Bool
    private var deliveryCount = 0
    private var historyPage = 0
    private var expired = false
    private var interruptRepair = false
    private var arrivalReady = true

    private var remoteVersion = 1
    func editOnOtherDevice() { remoteVersion = 3 }
    func currentVersion() -> Int { remoteVersion }
    func createDraft(raw: String, threadID: String?) async throws -> GmailDraftEnvelope {
        try await fetchRawDraft(id: "sample-draft")
    }
    func fetchRawDraft(id: String) async throws -> GmailDraftEnvelope {
        let raw = #"{"id":"\#(id)","message":{"id":"revision-\#(remoteVersion)","threadId":"f000"}}"#
        return try JSONDecoder().decode(GmailDraftEnvelope.self, from: Data(raw.utf8))
    }
    func updateDraft(id: String, raw: String, threadID: String?) async throws -> GmailDraftEnvelope {
        remoteVersion += 1
        return try await fetchRawDraft(id: id)
    }
    func deleteDraft(id: String) async throws { remoteVersion = 0 }
    func listRawDraftPage(rfcMessageID: String, pageToken: String?) async throws -> GmailRawDraftPage {
        try JSONDecoder().decode(GmailRawDraftPage.self, from: Data("{}".utf8))
    }

    func setArrivalReady(_ ready: Bool) { arrivalReady = ready }

    func fetchAccountHistoryID() async throws -> String? { "20" }

    init(folder: URL, interrupt: Bool, windowSample: Bool = false) {
        self.folder = folder
        self.interrupt = interrupt
        self.windowSample = windowSample
    }

    func fetchProfile() async throws -> GTLRGmail_Profile { throw AttachmentUnavailable() }
    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse { throw AttachmentUnavailable() }
    func batchModifyMessages(ids: [String], addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        if windowSample { return }
        throw AttachmentUnavailable()
    }

    func sendRawMessage(_ raw: String, threadID: String?) async throws -> GmailSentMessage {
        guard !windowSample, !raw.isEmpty else { throw AttachmentUnavailable() }
        if interrupt {
            // Simulate process loss after the endpoint received the MIME
            // envelope but before the caller received any acknowledgement.
            try Data("received".utf8).write(to: folder.appendingPathComponent("interrupted"), options: .atomic)
            _exit(0)
        }
        deliveryCount += 1
        return try JSONDecoder().decode(GmailSentMessage.self,
            from: Data(#"{"id":"a801","threadId":"a800","labelIds":["SENT"]}"#.utf8))
    }

    func count() -> Int { deliveryCount }

    func listRawThreadPage(labelIDs: [String], maxResults: Int?, pageToken: String?,
                           query: String?, includeSpamTrash: Bool) async throws -> GmailRawThreadPage {
        guard labelIDs.isEmpty, query == nil, ProcessInfo.processInfo.environment["ZENMAIL_GOLDEN_LARGE"] == "1" else {
            return try JSONDecoder().decode(GmailRawThreadPage.self, from: Data("{}".utf8))
        }
        let start = pageToken.flatMap(Int.init) ?? 0
        let end = min(start + (maxResults ?? 50), 10_000)
        let items = (start..<end).map { #"{"id":"b\#(10000 + $0)"}"# }.joined(separator: ",")
        let next = end == 10_000 ? "" : #""nextPageToken":"\#(end)","#
        let raw = #"{"threads":[\#(items)],\#(next)"resultSizeEstimate":10000}"#
        return try JSONDecoder().decode(GmailRawThreadPage.self, from: Data(raw.utf8))
    }

    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?,
                            historyTypes: [String]) async throws -> GmailRawHistoryPage {
        if startHistoryID == 12 {
            expired = true
            throw GmailServiceError.requestFailed(.init(outcome: .permanentFailure, statusCode: 404, summary: "Expired"))
        }
        if startHistoryID == 20 {
            if !arrivalReady {
                return try JSONDecoder().decode(GmailRawHistoryPage.self, from: Data(#"{"historyId":"20","history":[]}"#.utf8))
            }
            interruptRepair = true
            let raw = """
            {"historyId":"21","history":[{"id":"21","messagesAdded":[
              {"message":{"id":"c101","threadId":"c100"}},
              {"message":{"id":"a801","threadId":"a800"}}
            ]}]}
            """
            return try JSONDecoder().decode(GmailRawHistoryPage.self, from: Data(raw.utf8))
        }
        if startHistoryID == 21 {
            return try JSONDecoder().decode(GmailRawHistoryPage.self, from: Data(#"{"historyId":"21","history":[]}"#.utf8))
        }
        historyPage += 1
        guard startHistoryID == 10, pageToken == (historyPage == 1 ? nil : "next"), historyPage <= 2 else {
            throw AttachmentUnavailable()
        }
        let next = historyPage == 1 ? #""nextPageToken":"next","# : ""
        let raw = """
        {"historyId":"12",\(next)"history":[{"id":"1\(historyPage)","messagesAdded":[
          {"message":{"id":"f00\(historyPage)","threadId":"f000","labelIds":["INBOX"]}}
        ]}]}
        """
        return try JSONDecoder().decode(GmailRawHistoryPage.self, from: Data(raw.utf8))
    }

    func fetchRawThreadMetadata(id: String) async throws -> GmailRawThread {
        if interruptRepair && id == "f000" {
            interruptRepair = false
            throw SampleRepairInterruption()
        }
        return try await fetchRawThread(id: id)
    }

    func fetchAttachment(messageID: String, attachmentID: String) async throws -> Data {
        guard messageID == "c101", attachmentID == "text" else { throw AttachmentUnavailable() }
        return Data([0x63, 0x61, 0x66, 0xe9]) + Data(repeating: 0x78, count: 500)
    }

    func fetchRawThread(id: String) async throws -> GmailRawThread {
        if id == "c100" {
            let raw = """
            {"id":"c100","historyId":"21","messages":[{"id":"c101","threadId":"c100",
            "internalDate":"1735732801000","labelIds":["INBOX","UNREAD"],"snippet":"New arrival",
            "payload":{"mimeType":"multipart/mixed","headers":[{"name":"Subject","value":"New arrival"},
            {"name":"Date","value":"Thu, 01 Jan 1970 00:00:05 +0000"},
            {"name":"From","value":"person@example.test"}],"parts":[
            {"mimeType":"text/plain","headers":[{"name":"Content-Type","value":"text/plain; charset=iso-8859-1"}],
            "body":{"size":504,"attachmentId":"text"}},
            {"mimeType":"text/html","filename":"attached.html","body":{"size":5,"data":"aGVsbG8"}}]}}]}
            """
            return try JSONDecoder().decode(GmailRawThread.self, from: Data(raw.utf8))
        }
        if id.hasPrefix("b"), let n = Int(id.dropFirst()), (10000..<20000).contains(n) {
            // Nearby messages share timestamps to force the ID tie-breaker.
            let date = 1_735_732_800_000 - (n / 7) * 1000
            let isHTML = windowSample && n.isMultiple(of: 2)
            let content = isHTML ? """
            <html><head><style>table{width:100%;border-collapse:collapse}
            td{padding:14px;border-bottom:1px solid #ddd}strong{color:#295693}</style></head>
            <body><table><tr><td><strong>Cache \(n)</strong></td><td align="right">Monthly summary</td></tr>
            <tr><td colspan="2">Synthetic newsletter \(n). All assets are local.</td></tr></table></body></html>
            """ : "Synthetic plain text message \(n)"
            let encoded = Data(content.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            let body = windowSample ? #","body":{"size":\#(content.utf8.count),"data":"\#(encoded)"}"# : ""
            let raw = """
            {"id":"\(id)","historyId":"20","messages":[{"id":"\(id)","threadId":"\(id)",
            "internalDate":"\(date)","labelIds":["INBOX","UNREAD"],"snippet":"Cache \(n)",
            "payload":{"mimeType":"\(isHTML ? "text/html" : "text/plain")","headers":[{"name":"From","value":"team@example.test"},
            {"name":"Subject","value":"Cache \(n)"}]\(body)}}]}
            """
            return try JSONDecoder().decode(GmailRawThread.self, from: Data(raw.utf8))
        }
        let sent = id == "a800"
        guard sent || (id == "f000" && historyPage > 0) else { throw AttachmentUnavailable() }
        let messages = (1...(sent ? 1 : historyPage)).map { index in
            let mid = sent ? "a801" : "f00\(index)"
            let mailbox = sent ? "SENT" : (expired ? "STARRED" : "INBOX")
            return """
            {"id":"\(mid)","threadId":"\(id)","labelIds":["\(mailbox)"],"internalDate":"173573280000\(index)",
             "snippet":"Sample \(index)","payload":{"mimeType":"text/plain","headers":[
             {"name":"From","value":"Person <person@example.test>"},{"name":"Subject","value":"Sample \(index)"},
             {"name":"Message-ID","value":"<\(mid)@example.test>"}],"body":{"size":5,"data":"aGVsbG8"}}}
            """
        }.joined(separator: ",")
        let cursor = expired ? "20" : "1\(historyPage)"
        let raw = #"{"id":"\#(id)","historyId":"\#(cursor)","messages":[\#(messages)]}"#
        return try JSONDecoder().decode(GmailRawThread.self, from: Data(raw.utf8))
    }
}

#endif

#if ZENMAIL_GOLDENS && DEBUG
enum OfflineMailJourney {
    typealias Failure = OffscreenGoldens.Failure
    private static let account = Account(id: "offline", email: "sample@example.test",
                                         displayName: "Sample", avatarColor: "#aaaaaa")

    /// This path may read only the sample store produced by the large-mailbox journey.
    static func launchEngine(folder: URL) throws -> NativeZenMailEngine {
        let url = folder.appendingPathComponent("sample.sqlite")
        guard FileManager.default.fileExists(atPath: url.path),
              FileManager.default.fileExists(atPath: folder.appendingPathComponent("interrupted").path)
        else { throw Failure("Missing sample database") }
        let persistence = try MailPersistenceController(storeURL: url)
        let transport = SampleTransport(folder: folder, interrupt: false)
        return NativeZenMailEngine(
            persistence: persistence,
            tokenStore: OAuthTokenStore(accessService: "sample-access", refreshService: "sample-refresh", idService: "sample-id"),
            gmailServiceFactory: { _ in transport },
            attachmentFileStore: AttachmentFileStore(cacheDirectory: folder, downloadsDirectory: folder),
            outgoingAttachmentStore: OutgoingAttachmentStagingStore(rootURL: folder.appendingPathComponent("files"))
        )
    }

    static func run(folder: URL, interrupt: Bool) async throws {
        let database = try MailPersistenceController(storeURL: folder.appendingPathComponent("sample.sqlite"))
        let transport = SampleTransport(folder: folder, interrupt: interrupt)
        let service = NativeSendService(persistence: database, gmailServiceFactory: { _ in transport },
            attachmentStagingStore: OutgoingAttachmentStagingStore(rootURL: folder.appendingPathComponent("files")))
        let queue = NativeActionQueue(persistence: database, serviceFactory: { _ in transport },
            sendExecutor: { mail, account, id in
                let result = try await service.send(mail, account: account, actionID: id)
                // The queue has not regained control. A crash here must still
                // leave a durable confirmation, never an offer to send twice.
                guard try database.userAction(accountID: account.id, actionID: id)?.status == .completed
                else { throw Failure("Missing confirmed delivery before queue callback") }
                return result
            })
        let message = OutgoingEmail(to: ["nobody@example.test"], subject: "Sample", bodyHTML: "<p>Sample</p>")
        if interrupt {
            try database.upsertAccount(account, makeActive: true)
            _ = try await queue.enqueueSend(message, account: account, executeAfter: .distantPast, requestID: UUID())
            throw Failure("Transport did not interrupt dispatch")
        }

        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("interrupted").path),
              try database.resetRunningActionsToPending() == [account.id] else {
            throw Failure("Interrupted send was lost on restart")
        }
        try await service.reconcilePendingSentMessages(account: account)
        guard try database.metaValues(accountID: account.id, keyPrefix: NativeSendService.reconciliationMetaKeyPrefix).count == 1
        else { throw Failure("Sent reconciliation lost the unresolved dispatch") }

        let files = AttachmentFileStore(cacheDirectory: folder.appendingPathComponent("previews"),
                                        downloadsDirectory: folder.appendingPathComponent("downloads"))
        let staging = OutgoingAttachmentStagingStore(rootURL: folder.appendingPathComponent("files"))
        let engine = NativeZenMailEngine(persistence: database,
            tokenStore: OAuthTokenStore(accessService: "sample-access", refreshService: "sample-refresh", idService: "sample-id"),
            gmailServiceFactory: { _ in transport },
            attachmentFileStore: files, outgoingAttachmentStore: staging,
            removeStoredTokens: { _ in throw Failure("Synthetic Keychain outage") })
        do {
            _ = try await engine.removeAccount(id: account.id)
            throw Failure("Removed an account with uncertain mail")
        } catch is AccountHasUnfinishedWork {}
        guard let uncertain = try await engine.outbox(accountID: account.id).first, uncertain.status == .failedPermanent,
              try await engine.recoverUnconfirmedSend(actionID: uncertain.id, accountID: account.id) == message,
              try await engine.outbox(accountID: account.id).isEmpty, await transport.count() == 0 else {
            throw Failure("Interrupted Outbox recovery sent or lost a message")
        }
        print("Removal blocked → recovered interrupted Outbox message without dispatch")

        let retired = Account(id: "retired", email: "retired@example.test", displayName: "Retired", avatarColor: "#808080")
        try database.upsertAccount(retired, makeActive: false)
        let bytes = Data("sample".utf8)
        let preview = try files.writeCache(bytes, accountID: retired.id, messageID: "e1", attachmentID: "1", filename: "a.txt")
        let saved = try files.writeDownload(bytes, filename: "a.txt")
        let cleanup = NativeZenMailEngine.outgoingAttachmentAccountCleanupMetaKeyPrefix + retired.id
        guard try await engine.removeAccount(id: retired.id).removed,
              try database.metaValue(accountID: "", key: cleanup) != nil else { throw Failure("Lost cleanup obligation") }
        let retry = NativeZenMailEngine(persistence: database, gmailServiceFactory: { _ in transport },
            attachmentFileStore: files, outgoingAttachmentStore: staging, removeStoredTokens: { email in
                guard email == retired.email else { throw Failure("Wrong credential scoped for removal") }
            })
        try await retry.reconcilePendingOutgoingAttachmentAccountCleanup()
        guard !FileManager.default.fileExists(atPath: preview), try Data(contentsOf: URL(fileURLWithPath: saved)) == bytes,
              try database.metaValue(accountID: "", key: cleanup) == nil,
              try database.activeAccountID() == account.id else { throw Failure("Incorrect account cache cleanup") }
        print("Remove second account → credential outage → retry cleanup → preview removed, download preserved")

        await queue.schedulePendingActions(accounts: [account]) { [weak queue] _ in
            await queue?.drainReadyActions(account: account)
        }
        let undo = try await queue.enqueueSend(message, account: account,
                                                executeAfter: Date().addingTimeInterval(0.25), requestID: UUID())
        guard try await queue.cancelPendingSend(accountID: account.id, actionID: undo.actionID) != nil else {
            throw Failure("Cannot undo sample send")
        }
        let deadline = Date().addingTimeInterval(0.55)
        let scheduled = try await queue.enqueueSend(message, account: account, executeAfter: deadline, requestID: UUID())
        for _ in 0..<250 {
            if await transport.count() > 0 && Date() < deadline { throw Failure("Early delivery") }
            if try database.userAction(accountID: account.id, actionID: scheduled.actionID)?.status == .completed,
               try database.threadProjection(accountID: account.id, threadID: "a800") != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard try database.userAction(accountID: account.id, actionID: scheduled.actionID)?.status == .completed,
              try database.threadProjection(accountID: account.id, mailbox: .sent).contains(where: { $0.id == "a800" }),
              await transport.count() == 1 else { throw Failure("Delayed delivery missing or duplicated") }
        print("Restart → hold interrupted dispatch → undo → one scheduled delivery to local transport → Sent")

        try database.markAccountSynced(accountID: account.id, historyID: "10", needsFullSync: false)
        let sync = NativeMailSyncEngine(persistence: database, serviceFactory: { _ in transport })
        try await sync.sync(account: account)
        let ids = try database.messageIDsForThread(accountID: account.id, threadID: "f000")
        guard Set(ids) == ["f001", "f002"],
              try database.accountSyncState(accountID: account.id).historyID == "12" else {
            throw Failure("History lost the second reply or advanced an incorrect cursor")
        }
        print("Two history pages → same conversation → both replies in SQLite, cursor 12")
        try await sync.sync(account: account)
        let starred = try database.threadProjection(accountID: account.id, mailbox: .starred)
        let inbox = try database.threadProjection(accountID: account.id, mailbox: .inbox)
        let hits = try database.searchThreadProjection(accountID: account.id, query: "Sample", limit: 50)
        guard starred.contains(where: { $0.id == "f000" }), !inbox.contains(where: { $0.id == "f000" }),
              hits.contains(where: { $0.id == "f000" }),
              try database.accountSyncState(accountID: account.id).historyID == "20",
              try database.metaValue(accountID: account.id, key: NativeMailSyncEngine.historyRepairKey) == nil
        else { throw Failure("Expired history did not restore cached membership") }
        print("Expired cursor → archived and starred outside recent seed → cached search and cursor 20")
        if ProcessInfo.processInfo.environment["ZENMAIL_GOLDEN_LARGE"] == "1" {
            try await pageArchive(database: database, transport: transport)
        }
        // Resume an unfinished metadata sweep. A failure on old mail must
        // not suppress the notification for an already committed arrival.
        let key = NativeMailSyncEngine.historyRepairKey
        try database.setMetaValue(accountID: account.id, key: key, value: "a800")
        let events = AsyncStream<EngineEvent>.makeStream()
        await sync.observeEvents { events.continuation.yield($0) }
        do {
            try await sync.sync(account: account)
            throw Failure("Sample metadata repair should have been interrupted")
        } catch is SampleRepairInterruption {}
        guard try database.accountSyncState(accountID: account.id).historyID == "21",
              try database.inboxThreadIDs(accountID: account.id).contains("c100"),
              try database.metaValue(accountID: account.id, key: key) == "a800"
        else { throw Failure("Interrupted sweep lost new mail or the repair cursor") }
        guard let arrival = try database.threadProjection(accountID: account.id, threadID: "c100"),
              arrival.snippet.hasPrefix("café"), arrival.snippet.count == 240,
              arrival.date?.timeIntervalSince1970 == 1_735_732_801,
              try database.messageProjection(accountID: account.id, threadID: "c100").first?.bodyHTML.contains(String(repeating: "x", count: 500)) == true
        else { throw Failure("Selected wrong part, timestamp, charset or truncated the reader") }
        guard try await engine.cachedSearch(query: String(repeating: "x", count: 300), accountID: account.id).first?.id == "c100"
        else { throw Failure("Offline search missed text beyond the list preview") }
        print("External Latin-1 body → mixed attachment ignored → bounded list, full reader and offline search")
        try await sync.sync(account: account)
        events.continuation.finish()
        var notices = [String]()
        for await event in events.stream where event.accountID == account.id {
            if NotificationPlanner.plan(for: event) != nil, let id = event.threadID { notices.append(id) }
        }
        guard notices == ["c100"], try database.metaValue(accountID: account.id, key: key) == nil else {
            throw Failure("Expected one new-mail notification across failed repair and retry, got \(notices.count)")
        }
        print("Incoming message → committed cursor → one notification planned despite interrupted repair → recovered")

        // Reopen SQLite before acknowledging the alert. A late acknowledgement
        // from an earlier history page cannot clear this arrival.
        let reopened = try MailPersistenceController(storeURL: folder.appendingPathComponent("sample.sqlite"))
        let replayed = AsyncStream<EngineEvent>.makeStream()
        let recovered = NativeMailSyncEngine(persistence: reopened, serviceFactory: { _ in transport },
                                             onEvent: { replayed.continuation.yield($0) })
        await engine.acknowledgeNotice(EngineEvent(kind: .newMail, accountID: account.id,
                                                  threadID: "c100", newCount: 1, noticeVersion: "20"))
        try await recovered.replayPendingNotices(accountID: account.id)
        replayed.continuation.finish()
        var replayIDs = [String]()
        for await event in replayed.stream {
            if let id = event.threadID { replayIDs.append(id) }
            await engine.acknowledgeNotice(event)
        }
        guard replayIDs == ["c100"],
              try database.metaValues(accountID: account.id, keyPrefix: MailPersistenceController.pendingNoticePrefix).isEmpty
        else { throw Failure("Pending notification lost or left unacknowledged") }
        print("Reopen after cursor commit → stale acknowledgement ignored → pending notification recovered")

        func draft(_ title: String) -> DraftSaveRequest {
            DraftSaveRequest(draftID: "local-draft", mode: .compose, threadID: nil, replyToRFCMessageID: nil,
                             to: message.to, cc: [], bcc: [], subject: title, bodyHTML: message.bodyHTML)
        }
        guard try await engine.saveDraft(draft("First")).syncState == .synced,
              try await engine.saveDraft(draft("Second")).syncState == .synced,
              await transport.currentVersion() == 2 else { throw Failure("Draft update lost its revision") }
        await transport.editOnOtherDevice()
        let retained = try await engine.saveDraft(draft("Local edit"))
        guard retained.syncState == .dirty, retained.subject == "Local edit",
              await transport.currentVersion() == 3 else { throw Failure("Overwrote a newer Gmail draft") }
        try await engine.deleteDraft(id: retained.draftID)
        guard await transport.currentVersion() == 3, try await engine.draft(id: retained.draftID) == nil
        else { throw Failure("Discard erased another editor’s revision") }
        print("Draft create → update → other device edits → local changes retained → remote copy survives discard")
    }

    static func prepareWindowSample(folder: URL) async throws {
        let db = try MailPersistenceController(storeURL: folder.appendingPathComponent("window.sqlite"))
        let transport = SampleTransport(folder: folder, interrupt: false, windowSample: true)
        try await pageArchive(database: db, transport: transport)
        try db.markAccountSynced(accountID: "large", historyID: "21", needsFullSync: false)
        try db.setMetaValue(accountID: "", key: "onboarding_completed", value: "1")
        try db.setMetaValue(accountID: "", key: "window_sample_version", value: "1")
        let engine = NativeZenMailEngine(persistence: db, gmailServiceFactory: { _ in transport })
        guard let snapshot = await LaunchSnapshot.read(from: engine),
              snapshot.accounts.map(\.id) == ["large"], snapshot.activeAccountID == "large",
              snapshot.inbox.threads.count == 50, snapshot.unreadInboxCount == 10_000 else {
            throw Failure("Window measurement seed is incomplete")
        }
        print("Validated synthetic window seed with 10,000 conversations and a 50-row initial page.")
    }

    private static func pageArchive(database: MailPersistenceController, transport: SampleTransport) async throws {
        let owner = Account(id: "large", email: "large@example.test", displayName: "Large", avatarColor: "#808080")
        try database.upsertAccount(owner, makeActive: false)
        let engine = NativeMailSyncEngine(persistence: database, serviceFactory: { _ in transport })
        for page in 0..<200 {
            let result = try await engine.loadRemoteThreadPage(account: owner, scope: .allMail)
            guard result.insertedCount == 50, result.hasMore == (page != 199) else {
                throw Failure("Metadata page mismatch at \(page)")
            }
        }
        var direction = MailThreadPageDirection.newest
        for page in 0..<200 {
            let result = try database.threadProjectionPage(accountID: owner.id, mailbox: .inbox,
                                                            direction: direction, limit: 50)
            let first = 10_000 + page * 50
            guard result.threads.map(\.id) == (first..<(first + 50)).map({ "b\($0)" }),
                  result.hasMore == (page != 199), let last = result.threads.last else {
                throw Failure("Missing or misordered cached ID at page \(page)")
            }
            direction = .older(than: MailThreadCursor(thread: last))
        }
        guard try database.inboxThreadIDs(accountID: account.id).isEmpty,
              try database.searchThreadProjection(accountID: owner.id, query: "Cache 19999", limit: 50).first?.id == "b19999"
        else { throw Failure("Search or mailbox leaked across accounts") }
        print("10,000 conversations → 200 remote pages → 200 ordered local pages with tied dates → isolated search")
        try database.setActiveAccount(id: owner.id)
    }
}
#endif
