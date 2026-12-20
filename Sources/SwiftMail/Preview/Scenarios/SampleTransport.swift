// SPDX-License-Identifier: MIT

#if (SWIFTMAIL_GOLDENS && DEBUG) || SWIFTMAIL_WINDOW_SAMPLE
import Darwin
import Foundation
import GoogleAPIClientForREST_Gmail

struct SampleRepairInterruption: Error {}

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
        guard labelIDs.isEmpty, query == nil, ProcessInfo.processInfo.environment["SWIFTMAIL_GOLDEN_LARGE"] == "1" else {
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
