import Foundation
import Testing
@testable import ZenMailCore

@Suite("Versioned mail wire contracts")
struct MailWireTests {
    @Test("Every operation action has a stable explicit round trip")
    func operationRoundTrips() throws {
        let accountID = MailAccountID("person@example.com")
        let threadID = MailThreadID(
            accountID: accountID,
            providerID: "thread-42"
        )
        let until = Date(timeIntervalSince1970: 1_800_000_000)
        let actions: [MailAction] = [
            .done(threadID: threadID),
            .trash(threadID: threadID),
            .later(threadID: threadID, until: until),
            .reply(threadID: threadID, body: "Thursday works."),
            .compose(
                recipients: ["dana@example.com"],
                subject: "Austin visit",
                body: "Thursday works."
            ),
            .restoreInbox(threadID: threadID),
            .restoreTrash(threadID: threadID),
            .archiveLowAttentionBundle(bundleID: "low-attention"),
            .restoreLowAttentionBundle(bundleID: "low-attention"),
            .unsubscribe(senderEmail: "offers@example.com"),
        ]
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for action in actions {
            let operation = MailOperation(
                id: UUID(),
                accountID: accountID,
                createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                action: action
            )

            let data = try encoder.encode(operation)
            let decoded = try decoder.decode(MailOperation.self, from: data)

            #expect(decoded == operation)
        }
    }

    @Test("Legacy thread payloads decode with safe split defaults")
    func legacyThreadPayloadDecodes() throws {
        let original = PreviewMailboxFixtures.danaAustin
        let encoded = try JSONEncoder().encode(original)
        var object = try #require(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any]
        )
        object.removeValue(forKey: "category")
        object.removeValue(forKey: "isUnread")
        object.removeValue(forKey: "isStarred")
        let legacyData = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(
            CompanionThread.self,
            from: legacyData
        )

        #expect(decoded.category == .priority)
        #expect(decoded.isUnread)
        #expect(!decoded.isStarred)
    }

    @Test("Operation decoder rejects unsupported versions")
    func operationRejectsUnsupportedVersion() throws {
        let operation = MailOperation(
            accountID: .preview,
            action: .unsubscribe(senderEmail: "offers@example.com")
        )
        let invalidData = try replacingVersion(
            in: JSONEncoder().encode(operation),
            with: 99
        )

        do {
            _ = try JSONDecoder().decode(
                MailOperation.self,
                from: invalidData
            )
            Issue.record("Expected unsupported operation version to fail")
        } catch let error as MailWireError {
            #expect(
                error == .unsupportedVersion(
                    expected: MailOperation.currentSchemaVersion,
                    actual: 99
                )
            )
        }
    }

    @Test("Watch snapshot and action payloads round trip")
    func watchPayloadsRoundTrip() throws {
        let operationID = try #require(
            UUID(uuidString: "11111111-2222-3333-4444-555555555555")
        )
        let operation = MailOperation(
            id: operationID,
            accountID: PreviewMailboxFixtures.accountID,
            createdAt: Date(timeIntervalSince1970: 1_785_229_200),
            action: .done(
                threadID: PreviewMailboxFixtures.danaAustin.id
            )
        )
        let snapshotPayload = WatchMailboxSnapshotPayload(
            snapshot: PreviewMailboxFixtures.inboxSnapshot,
            acknowledgedOperationIDs: [operationID]
        )
        let actionPayload = WatchMailActionPayload(operation: operation)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        #expect(
            try decoder.decode(
                WatchMailboxSnapshotPayload.self,
                from: encoder.encode(snapshotPayload)
            ) == snapshotPayload
        )
        #expect(
            try decoder.decode(
                WatchMailActionPayload.self,
                from: encoder.encode(actionPayload)
            ) == actionPayload
        )
        #expect(snapshotPayload.priorityThreads.count == 3)
        #expect(snapshotPayload.hasConsistentAccountScope)
    }

    @Test("Watch payload decoder rejects unsupported versions")
    func watchPayloadRejectsUnsupportedVersion() throws {
        let payload = WatchMailboxSnapshotPayload(
            snapshot: PreviewMailboxFixtures.inboxSnapshot
        )
        let invalidData = try replacingVersion(
            in: JSONEncoder().encode(payload),
            with: 7
        )

        do {
            _ = try JSONDecoder().decode(
                WatchMailboxSnapshotPayload.self,
                from: invalidData
            )
            Issue.record("Expected unsupported Watch version to fail")
        } catch let error as MailWireError {
            #expect(
                error == .unsupportedVersion(
                    expected: WatchMailboxSnapshotPayload.currentSchemaVersion,
                    actual: 7
                )
            )
        }
    }

    @Test("Same provider thread ID remains distinct across accounts")
    func accountScopedThreadIdentity() throws {
        let first = MailThreadID(
            accountID: MailAccountID("first@example.com"),
            providerID: "same-provider-id"
        )
        let second = MailThreadID(
            accountID: MailAccountID("second@example.com"),
            providerID: "same-provider-id"
        )

        #expect(first != second)

        let mismatchedOperation = MailOperation(
            accountID: first.accountID,
            action: .done(threadID: second)
        )

        do {
            _ = try JSONEncoder().encode(mismatchedOperation)
            Issue.record("Expected mismatched operation account to fail")
        } catch let error as MailWireError {
            #expect(
                error == .accountMismatch(
                    expected: first.accountID,
                    actual: second.accountID
                )
            )
        }
    }

    private func replacingVersion(in data: Data, with version: Int) throws
        -> Data
    {
        var object = try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        object["schemaVersion"] = version
        return try JSONSerialization.data(withJSONObject: object)
    }
}
