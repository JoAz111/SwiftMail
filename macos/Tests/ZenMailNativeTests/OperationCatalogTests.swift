// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Operation Catalog Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("OperationCatalogTests")
struct OperationCatalogTests {
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    private let decoder = JSONDecoder()

    @Test func riskCasesHaveExactStableJSONAndRoundTrip() throws {
        let cases: [(MailOperationRisk, String)] = [
            (.read, #""read""#),
            (.draftWrite, #""draftWrite""#),
            (.mailboxMutation, #""mailboxMutation""#),
            (.send, #""send""#),
            (.destructive, #""destructive""#),
            (.securityRestricted, #""securityRestricted""#),
        ]

        for (risk, expectedJSON) in cases {
            let data = try encoder.encode(risk)
            #expect(String(decoding: data, as: UTF8.self) == expectedJSON)
            #expect(try decoder.decode(MailOperationRisk.self, from: data) == risk)
        }
    }

    @Test func actorCasesUseExactFlatTaggedJSONAndRoundTrip() throws {
        let cases: [(MailOperationActor, String)] = [
            (.user, #"{"type":"user"}"#),
            (.notification, #"{"type":"notification"}"#),
            (.appIntent, #"{"type":"appIntent"}"#),
        ]

        for (actor, expectedJSON) in cases {
            let data = try encoder.encode(actor)
            #expect(String(decoding: data, as: UTF8.self) == expectedJSON)
            #expect(try decoder.decode(MailOperationActor.self, from: data) == actor)
        }
    }

    /// Agent Mode is retired: a serialized request claiming an agent actor must be
    /// rejected rather than silently mapped onto a user or intent actor.
    @Test func retiredAgentActorIsRejected() {
        #expect(throws: DecodingError.self) {
            try decoder.decode(
                MailOperationActor.self,
                from: Data(#"{"sessionID":"session-1","type":"agent"}"#.utf8)
            )
        }
    }

    @Test func scopeCasesUseExactFlatTaggedJSONAndRoundTrip() throws {
        let cases: [(MailOperationScope, String)] = [
            (
                .thread(accountID: "account-1", threadID: "thread-1"),
                #"{"accountID":"account-1","threadID":"thread-1","type":"thread"}"#
            ),
            (
                .view(accountID: "account-1", mailbox: "inbox", threadIDs: ["thread-1", "thread-2"]),
                #"{"accountID":"account-1","mailbox":"inbox","threadIDs":["thread-1","thread-2"],"type":"view"}"#
            ),
            (
                .search(accountID: "account-1", query: "from:example.com", threadIDs: ["thread-3"]),
                #"{"accountID":"account-1","query":"from:example.com","threadIDs":["thread-3"],"type":"search"}"#
            ),
            (
                .mailboxReadOnly(accountID: "account-1"),
                #"{"accountID":"account-1","type":"mailboxReadOnly"}"#
            ),
            (
                .draftWrite(accountID: "account-1", draftIDs: ["draft-1", "draft-2"]),
                #"{"accountID":"account-1","draftIDs":["draft-1","draft-2"],"type":"draftWrite"}"#
            ),
        ]

        for (scope, expectedJSON) in cases {
            let data = try encoder.encode(scope)
            #expect(String(decoding: data, as: UTF8.self) == expectedJSON)
            #expect(try decoder.decode(MailOperationScope.self, from: data) == scope)
        }
    }

    @Test func actorAndScopeRejectUnknownTags() throws {
        do {
            _ = try decoder.decode(MailOperationActor.self, from: Data(#"{"type":"futureActor"}"#.utf8))
            Issue.record("Expected unknown actor tag to fail")
        } catch {
            #expect(isDataCorrupted(error))
        }
        do {
            _ = try decoder.decode(MailOperationScope.self, from: Data(#"{"type":"futureScope"}"#.utf8))
            Issue.record("Expected unknown scope tag to fail")
        } catch {
            #expect(isDataCorrupted(error))
        }
    }

    @Test func associatedCasesRequireTheirFields() throws {
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(MailOperationActor.self, from: Data(#"{"type":"agent"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            _ = try decoder.decode(
                MailOperationScope.self,
                from: Data(#"{"accountID":"account-1","type":"thread"}"#.utf8)
            )
        }
    }

    @Test func taggedValuesIgnoreUnrelatedExtraFields() throws {
        let actor = try decoder.decode(
            MailOperationActor.self,
            from: Data(#"{"future":true,"type":"appIntent"}"#.utf8)
        )
        let scope = try decoder.decode(
            MailOperationScope.self,
            from: Data(#"{"accountID":"account-1","future":true,"threadID":"thread-1","type":"thread"}"#.utf8)
        )

        #expect(actor == .appIntent)
        #expect(scope == .thread(accountID: "account-1", threadID: "thread-1"))
    }

    @Test func schemaHasExactKeysAndRoundTrips() throws {
        let schema = MailOperationSchema(name: "searchMail.input", version: 1)
        let data = try encoder.encode(schema)

        #expect(String(decoding: data, as: UTF8.self) == #"{"name":"searchMail.input","version":1}"#)
        #expect(try decoder.decode(MailOperationSchema.self, from: data) == schema)
    }

    @Test func nestedContextUsesCanonicalRequestIDStringAndRoundTrips() throws {
        let requestID = try #require(UUID(uuidString: "e621e1f8-c36c-495a-93fc-0c247a3e6e5f"))
        let context = MailOperationContext(
            accountID: "account-1",
            requestID: requestID,
            actor: .appIntent,
            grantedScope: .search(accountID: "account-1", query: "is:unread", threadIDs: ["thread-1"])
        )
        let data = try encoder.encode(context)

        #expect(
            String(decoding: data, as: UTF8.self) ==
                #"{"accountID":"account-1","actor":{"type":"appIntent"},"grantedScope":{"accountID":"account-1","query":"is:unread","threadIDs":["thread-1"],"type":"search"},"requestID":"E621E1F8-C36C-495A-93FC-0C247A3E6E5F"}"#
        )
        #expect(try decoder.decode(MailOperationContext.self, from: data) == context)
    }

    @Test func contextRejectsInvalidRequestID() throws {
        let json = #"{"accountID":"account-1","actor":{"type":"user"},"grantedScope":{"accountID":"account-1","type":"mailboxReadOnly"},"requestID":"not-a-uuid"}"#
        do {
            _ = try decoder.decode(MailOperationContext.self, from: Data(json.utf8))
            Issue.record("Expected invalid request ID to fail")
        } catch {
            #expect(isDataCorrupted(error))
        }
    }

    @Test func builtInCatalogHasExactOrderedMetadata() {
        let expected: [(String, MailOperationRisk, Int?, String, String)] = [
            ("searchMail", .read, 50, "searchMail.input", "searchMail.output"),
            ("getThread", .read, 1, "getThread.input", "getThread.output"),
            ("getThreadMessages", .read, 50, "getThreadMessages.input", "getThreadMessages.output"),
            ("archiveThread", .mailboxMutation, nil, "archiveThread.input", "archiveThread.output"),
            ("markRead", .mailboxMutation, nil, "markRead.input", "markRead.output"),
            ("markUnread", .mailboxMutation, nil, "markUnread.input", "markUnread.output"),
            ("snoozeThread", .mailboxMutation, nil, "snoozeThread.input", "snoozeThread.output"),
            ("setFollowUpReminder", .mailboxMutation, nil, "setFollowUpReminder.input", "setFollowUpReminder.output"),
            ("trashThread", .mailboxMutation, nil, "trashThread.input", "trashThread.output"),
            ("untrashThread", .mailboxMutation, nil, "untrashThread.input", "untrashThread.output"),
            ("markSpam", .mailboxMutation, nil, "markSpam.input", "markSpam.output"),
            ("unmarkSpam", .mailboxMutation, nil, "unmarkSpam.input", "unmarkSpam.output"),
            ("starThread", .mailboxMutation, nil, "starThread.input", "starThread.output"),
            ("unstarThread", .mailboxMutation, nil, "unstarThread.input", "unstarThread.output"),
            ("applyLabel", .mailboxMutation, nil, "applyLabel.input", "applyLabel.output"),
            ("removeLabel", .mailboxMutation, nil, "removeLabel.input", "removeLabel.output"),
            ("createDraft", .draftWrite, nil, "createDraft.input", "createDraft.output"),
            ("updateDraft", .draftWrite, nil, "updateDraft.input", "updateDraft.output"),
            ("deleteDraft", .destructive, nil, "deleteDraft.input", "deleteDraft.output"),
            ("sendMail", .send, nil, "sendMail.input", "sendMail.output"),
            ("respondToInvite", .send, nil, "respondToInvite.input", "respondToInvite.output"),
            ("undoSend", .draftWrite, nil, "undoSend.input", "undoSend.output"),
        ]
        let descriptors = MailOperationCatalog.builtIn.descriptors

        #expect(descriptors.count == expected.count)
        for (descriptor, contract) in zip(descriptors, expected) {
            #expect(descriptor.id == contract.0)
            #expect(descriptor.risk == contract.1)
            #expect(descriptor.maximumResultCount == contract.2)
            #expect(descriptor.inputSchema == MailOperationSchema(name: contract.3, version: 1))
            #expect(descriptor.outputSchema == MailOperationSchema(name: contract.4, version: 1))
        }
    }

    @Test func builtInCatalogContainsOnlyApprovedOperations() {
        let approvedIDs = Set([
            "searchMail", "getThread", "getThreadMessages", "archiveThread", "markRead",
            "markUnread", "snoozeThread", "setFollowUpReminder", "createDraft", "updateDraft", "deleteDraft",
            "trashThread", "untrashThread", "markSpam", "unmarkSpam",
            "starThread", "unstarThread",
            "applyLabel", "removeLabel",
            "sendMail", "respondToInvite", "undoSend",
        ])
        let actualIDs = MailOperationCatalog.builtIn.descriptors.map(\.id)

        #expect(Set(actualIDs) == approvedIDs)
        #expect(Set(actualIDs).count == actualIDs.count)
    }

    @Test func catalogLookupReturnsDescriptorAndMissingIDsReturnNil() {
        let catalog = MailOperationCatalog.builtIn

        #expect(catalog.descriptor(id: "archiveThread")?.risk == .mailboxMutation)
        #expect(catalog.descriptor(id: "sendMail")?.risk == .send)
        #expect(catalog.descriptor(id: "respondToInvite")?.risk == .send)
        #expect(catalog.descriptor(id: "applyLabel")?.risk == .mailboxMutation)
        #expect(catalog.descriptor(id: "removeLabel")?.risk == .mailboxMutation)
        #expect(catalog.descriptor(id: "undoSend")?.risk == .draftWrite)
        #expect(catalog.descriptor(id: "oauth") == nil)
        #expect(catalog.descriptor(id: "license") == nil)
        #expect(catalog.descriptor(id: "keychain") == nil)
    }

    @Test func catalogRejectsFirstDuplicateID() throws {
        let first = descriptor(id: "first")
        let second = descriptor(id: "second")

        #expect(throws: MailOperationCatalogError.duplicateID("second")) {
            _ = try MailOperationCatalog(descriptors: [first, second, second, first])
        }
    }

    @Test func readDescriptorsAreBoundedAndMutationDescriptorsAreUnbounded() {
        let descriptors = MailOperationCatalog.builtIn.descriptors
        let readDescriptors = descriptors.filter { $0.risk == .read }
        let mutationDescriptors = descriptors.filter { $0.risk != .read }

        #expect(readDescriptors.allSatisfy { ($0.maximumResultCount ?? 0) > 0 })
        #expect(mutationDescriptors.allSatisfy { $0.maximumResultCount == nil })
        #expect(descriptors.allSatisfy { $0.inputSchema.version == 1 && $0.outputSchema.version == 1 })
    }

    private func descriptor(id: String) -> MailOperationDescriptor {
        MailOperationDescriptor(
            id: id,
            risk: .read,
            inputSchema: MailOperationSchema(name: "\(id).input", version: 1),
            outputSchema: MailOperationSchema(name: "\(id).output", version: 1),
            maximumResultCount: 1
        )
    }

    private func isDataCorrupted(_ error: Error) -> Bool {
        if case DecodingError.dataCorrupted = error {
            return true
        }
        return false
    }
}
