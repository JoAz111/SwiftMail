// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Attachment Engine Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Darwin
import Foundation
import GoogleAPIClientForREST_Gmail
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeAttachmentEngineTests {
    @Test func staleAttachment404RepairsPersistsAndUsesFreshIDOnNextOpen() async throws {
        let persistence = try seededAttachmentRepairPersistence()
        let raw = try attachmentRawMessage([
            (id: "fresh-id", filename: "report.pdf", mime: "application/pdf", cid: "<logo@example.test>"),
        ])
        let service = AttachmentRepairGmailService(rawMessage: raw)
        let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })

        #expect(try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id") == Data("fresh".utf8))
        #expect(try persistence.attachments(accountID: "acct-1", messageID: "msg-1").map(\.id) == ["fresh-id"])

        #expect(try await engine.attachmentData(messageID: "msg-1", attachmentID: "fresh-id") == Data("fresh".utf8))
        #expect(await service.attachmentIDs == ["stale-id", "fresh-id", "fresh-id"])
        #expect(await service.rawFetchCount == 1)
    }

    @Test(arguments: [400, 404])
    func eligibleStatusesRepair(status: Int) async throws {
        let persistence = try seededAttachmentRepairPersistence()
        let service = AttachmentRepairGmailService(
            rawMessage: try attachmentRawMessage([(id: "fresh-id", filename: "report.pdf", mime: "APPLICATION/PDF", cid: "logo@example.test")]),
            initialBehavior: .request(status)
        )
        let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })

        #expect(try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id") == Data("fresh".utf8))
        #expect(await service.rawFetchCount == 1)
    }

    @Test(arguments: [401, 403, 429, 500, 503])
    func ineligibleHTTPStatusesNeverFetchRawMessage(status: Int) async throws {
        let persistence = try seededAttachmentRepairPersistence()
        let service = AttachmentRepairGmailService(
            rawMessage: try attachmentRawMessage([]),
            initialBehavior: .request(status)
        )
        let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })

        do {
            _ = try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id")
            Issue.record("expected typed request failure")
        } catch let error as GmailServiceError {
            guard case .requestFailed(let failure) = error else { Issue.record("unexpected error"); return }
            #expect(failure.statusCode == status)
        }
        #expect(await service.rawFetchCount == 0)
    }

    @Test(arguments: ["transport", "cancellation", "invalid-payload"])
    func ineligibleNonHTTPFailuresNeverFetchRawMessage(kind: String) async throws {
        let behavior: AttachmentFetchBehavior = switch kind {
        case "transport": .transport
        case "cancellation": .cancellation
        default: .invalidPayload
        }
        let persistence = try seededAttachmentRepairPersistence()
        let service = AttachmentRepairGmailService(rawMessage: try attachmentRawMessage([]), initialBehavior: behavior)
        let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })

        switch kind {
        case "transport":
            await #expect(throws: GmailServiceError.transportFailed("offline")) {
                _ = try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id")
            }
        case "cancellation":
            await #expect(throws: CancellationError.self) {
                _ = try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id")
            }
        default:
            await #expect(throws: GmailServiceError.invalidPayload("invalid attachment data")) {
                _ = try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id")
            }
        }
        #expect(await service.attachmentIDs == ["stale-id"])
        #expect(await service.rawFetchCount == 0)
    }

    @Test func initialSuccessDoesNotFetchRawMessage() async throws {
        let persistence = try seededAttachmentRepairPersistence()
        let service = AttachmentRepairGmailService(rawMessage: try attachmentRawMessage([]), initialBehavior: .success)
        let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })

        #expect(try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id") == Data("fresh".utf8))
        #expect(await service.rawFetchCount == 0)
    }

    @Test func missingStoredRecordPassesOriginalFailureWithoutRepair() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(attachmentTestAccount, makeActive: true)
        let service = AttachmentRepairGmailService(rawMessage: try attachmentRawMessage([]))
        let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })

        await #expect(throws: GmailServiceError.self) {
            _ = try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id")
        }
        #expect(await service.rawFetchCount == 0)
    }

    @Test func duplicateCIDUsesFilenameAndMIMETiebreak() async throws {
        let raw = try attachmentRawMessage([
            (id: "wrong-id", filename: "other.pdf", mime: "application/pdf", cid: "logo@example.test"),
            (id: "fresh-id", filename: "report.pdf", mime: "APPLICATION/PDF", cid: "<LOGO@example.test>"),
        ])
        try await expectRepairSuccess(raw: raw, expectedID: "fresh-id")
    }

    @Test func missingCIDMatchFallsBackToExactFilenameAndCaseInsensitiveMIME() async throws {
        let raw = try attachmentRawMessage([
            (id: "fresh-id", filename: "report.pdf", mime: "APPLICATION/PDF", cid: "different@example.test"),
        ])
        try await expectRepairSuccess(raw: raw, expectedID: "fresh-id")
    }

    @Test func noStoredCIDUsesFilenameAndMIMEFallback() async throws {
        let raw = try attachmentRawMessage([
            (id: "fresh-id", filename: "report.pdf", mime: "APPLICATION/PDF", cid: nil),
        ])
        try await expectRepairSuccess(raw: raw, expectedID: "fresh-id", storedCID: nil)
    }

    @Test func ambiguousCIDFailsWithoutRetryOrPersistence() async throws {
        try await expectRepairFailure(
            raw: attachmentRawMessage([
                (id: "one", filename: "report.pdf", mime: "application/pdf", cid: "logo@example.test"),
                (id: "two", filename: "report.pdf", mime: "application/pdf", cid: "logo@example.test"),
            ]),
            expectedError: .ambiguous
        )
    }

    @Test func ambiguousFilenameAndMIMEFailsWithoutRetryOrPersistence() async throws {
        try await expectRepairFailure(
            raw: attachmentRawMessage([
                (id: "one", filename: "report.pdf", mime: "application/pdf", cid: nil),
                (id: "two", filename: "report.pdf", mime: "application/pdf", cid: nil),
            ]),
            expectedError: .ambiguous,
            storedCID: nil
        )
    }

    @Test func noCandidateMatchFailsWithoutRetryOrPersistence() async throws {
        try await expectRepairFailure(
            raw: attachmentRawMessage([(id: "other", filename: "Report.pdf", mime: "application/pdf", cid: nil)]),
            expectedError: .noMatch,
            storedCID: nil
        )
    }

    @Test func emptyAndSameFreshIDsFailWithoutRetryOrPersistence() async throws {
        try await expectRepairFailure(
            raw: attachmentRawMessage([(id: "", filename: "report.pdf", mime: "application/pdf", cid: nil)]),
            expectedError: .emptyFreshID,
            storedCID: nil
        )
        try await expectRepairFailure(
            raw: attachmentRawMessage([(id: "stale-id", filename: "report.pdf", mime: "application/pdf", cid: nil)]),
            expectedError: .unchangedID,
            storedCID: nil
        )
    }

    @Test func parserAndRawFetchFailuresPassThroughWithoutRetry() async throws {
        let missingPayload = try JSONDecoder().decode(GmailRawMessage.self, from: Data(#"{"id":"msg-1"}"#.utf8))
        let persistence = try seededAttachmentRepairPersistence()
        let parserService = AttachmentRepairGmailService(rawMessage: missingPayload)
        let parserEngine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in parserService })
        await #expect(throws: GmailMessageParserError.missingPayload) {
            _ = try await parserEngine.attachmentData(messageID: "msg-1", attachmentID: "stale-id")
        }
        #expect(await parserService.attachmentIDs == ["stale-id"])

        let rawService = AttachmentRepairGmailService(rawMessage: missingPayload, rawFailure: .transport)
        let rawEngine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in rawService })
        await #expect(throws: GmailServiceError.transportFailed("raw-unavailable")) {
            _ = try await rawEngine.attachmentData(messageID: "msg-1", attachmentID: "stale-id")
        }
        #expect(await rawService.attachmentIDs == ["stale-id"])
    }

    @Test func retryFailurePassesThroughAndDoesNotPersist() async throws {
        let persistence = try seededAttachmentRepairPersistence()
        let service = AttachmentRepairGmailService(
            rawMessage: try attachmentRawMessage([(id: "fresh-id", filename: "report.pdf", mime: "application/pdf", cid: "logo@example.test")]),
            retryBehavior: .request(503)
        )
        let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })

        do {
            _ = try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id")
            Issue.record("expected retry failure")
        } catch let error as GmailServiceError {
            guard case .requestFailed(let failure) = error else { Issue.record("unexpected error"); return }
            #expect(failure.statusCode == 503)
        }
        #expect(try persistence.attachments(accountID: "acct-1", messageID: "msg-1").map(\.id) == ["stale-id"])
    }

    @Test func persistenceFailureAfterSuccessfulRetryPassesThrough() async throws {
        let persistence = try seededAttachmentRepairPersistence()
        let service = AttachmentRepairGmailService(
            rawMessage: try attachmentRawMessage([(id: "fresh-id", filename: "report.pdf", mime: "application/pdf", cid: "logo@example.test")])
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            attachmentIDReplacer: { _, _ in throw AttachmentTestError.persistenceWriteFailed }
        )

        await #expect(throws: AttachmentTestError.persistenceWriteFailed) {
            _ = try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id")
        }
        #expect(await service.attachmentIDs == ["stale-id", "fresh-id"])
        #expect(try persistence.attachments(accountID: "acct-1", messageID: "msg-1").map(\.id) == ["stale-id"])
    }

    @Test(arguments: ["bytes", "cache", "downloads"])
    func everyPublicBytePathUsesRepair(route: String) async throws {
        let persistence = try seededAttachmentRepairPersistence()
        let service = AttachmentRepairGmailService(rawMessage: try attachmentRawMessage([(id: "fresh-id", filename: "report.pdf", mime: "application/pdf", cid: "logo@example.test")]))
        let cache = try makeTemporaryDirectory()
        let downloads = try makeTemporaryDirectory()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            attachmentFileStore: AttachmentFileStore(cacheDirectory: cache, downloadsDirectory: downloads)
        )

        switch route {
        case "bytes":
            #expect(try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id") == Data("fresh".utf8))
        case "cache":
            let path = try await engine.downloadAttachment(messageID: "msg-1", attachmentID: "stale-id", filename: "report.pdf")
            expectAccountScopedCachePath(
                path,
                root: cache,
                messageID: "msg-1",
                attachmentID: "fresh-id",
                pathExtension: "pdf"
            )
        default:
            let path = try await engine.saveAttachmentToDownloads(messageID: "msg-1", attachmentID: "stale-id", filename: "report.pdf")
            #expect(try Data(contentsOf: URL(filePath: path)) == Data("fresh".utf8))
        }
        #expect(await service.attachmentIDs == ["stale-id", "fresh-id"])
        #expect(await service.rawFetchCount == 1)
    }

    @Test func cancellationAtFirstFailureGatePreventsRawFetch() async throws {
        let gate = AttachmentRepairGate()
        let persistence = try seededAttachmentRepairPersistence()
        let service = AttachmentRepairGmailService(
            rawMessage: try attachmentRawMessage([(id: "fresh-id", filename: "report.pdf", mime: "application/pdf", cid: "logo@example.test")]),
            staleGate: gate
        )
        let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })
        let task = Task { try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id") }

        await gate.waitUntilEntered()
        task.cancel()
        await gate.open()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await service.rawFetchCount == 0)
        #expect(try persistence.attachments(accountID: "acct-1", messageID: "msg-1").map(\.id) == ["stale-id"])
    }

    @Test func cancellationDuringRawFetchPreventsFreshRetry() async throws {
        let gate = AttachmentRepairGate()
        let persistence = try seededAttachmentRepairPersistence()
        let service = AttachmentRepairGmailService(
            rawMessage: try attachmentRawMessage([(id: "fresh-id", filename: "report.pdf", mime: "application/pdf", cid: "logo@example.test")]),
            rawGate: gate
        )
        let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })
        let task = Task { try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id") }

        await gate.waitUntilEntered()
        task.cancel()
        await gate.open()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await service.attachmentIDs == ["stale-id"])
        #expect(try persistence.attachments(accountID: "acct-1", messageID: "msg-1").map(\.id) == ["stale-id"])
    }

    @Test func cancellationDuringFreshRetryPreventsPersistence() async throws {
        let gate = AttachmentRepairGate()
        let persistence = try seededAttachmentRepairPersistence()
        let service = AttachmentRepairGmailService(
            rawMessage: try attachmentRawMessage([(id: "fresh-id", filename: "report.pdf", mime: "application/pdf", cid: "logo@example.test")]),
            retryGate: gate
        )
        let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })
        let task = Task { try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id") }

        await gate.waitUntilEntered()
        task.cancel()
        await gate.open()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await service.attachmentIDs == ["stale-id", "fresh-id"])
        #expect(try persistence.attachments(accountID: "acct-1", messageID: "msg-1").map(\.id) == ["stale-id"])
    }

    @Test func accountSwitchDuringRepairKeepsOriginalAccountRecordAndService() async throws {
        let gate = AttachmentRepairGate()
        let persistence = try seededAttachmentRepairPersistence()
        let secondAccount = Account(id: "acct-2", email: "two@example.test", displayName: nil, avatarColor: "#505058")
        try persistence.upsertAccount(secondAccount, makeActive: false)
        let firstService = AttachmentRepairGmailService(
            rawMessage: try attachmentRawMessage([(id: "fresh-id", filename: "report.pdf", mime: "application/pdf", cid: "logo@example.test")]),
            rawGate: gate
        )
        let secondService = AttachmentRepairGmailService(rawMessage: try attachmentRawMessage([]), initialBehavior: .success)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { account in account.id == "acct-1" ? firstService : secondService }
        )
        let task = Task { try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id") }

        await gate.waitUntilEntered()
        do {
            try persistence.setActiveAccount(id: "acct-2")
        } catch {
            task.cancel()
            await gate.open()
            _ = try? await task.value
            throw error
        }
        await gate.open()

        #expect(try await task.value == Data("fresh".utf8))
        #expect(await firstService.attachmentIDs == ["stale-id", "fresh-id"])
        #expect(await secondService.attachmentIDs.isEmpty)
        #expect(try persistence.attachments(accountID: "acct-1", messageID: "msg-1").map(\.id) == ["fresh-id"])
    }

    @Test(arguments: ["raw", "retry", "persistence"])
    func cancellationAtRepairStagesPassesThroughWithoutLaterCalls(stage: String) async throws {
        let persistence = try seededAttachmentRepairPersistence()
        let service = AttachmentRepairGmailService(
            rawMessage: try attachmentRawMessage([(id: "fresh-id", filename: "report.pdf", mime: "application/pdf", cid: "logo@example.test")]),
            retryBehavior: stage == "retry" ? .cancellation : .success,
            rawFailure: stage == "raw" ? .cancellation : .none
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            attachmentIDReplacer: { record, freshID in
                if stage == "persistence" { throw CancellationError() }
                try persistence.replaceAttachmentID(record: record, freshID: freshID)
            }
        )

        await #expect(throws: CancellationError.self) {
            _ = try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id")
        }
        #expect(await service.rawFetchCount == 1)
        #expect(await service.attachmentIDs == (stage == "raw" ? ["stale-id"] : ["stale-id", "fresh-id"]))
        #expect(try persistence.attachments(accountID: "acct-1", messageID: "msg-1").map(\.id) == ["stale-id"])
    }

    @Test(arguments: ["missing-payload", "ambiguous"])
    func cancellationAfterNoncooperativeRawFetchWinsBeforeSelection(kind: String) async throws {
        let gate = AttachmentRepairGate()
        let raw = if kind == "missing-payload" {
            try JSONDecoder().decode(GmailRawMessage.self, from: Data(#"{"id":"msg-1"}"#.utf8))
        } else {
            try attachmentRawMessage([
                (id: "one", filename: "report.pdf", mime: "application/pdf", cid: "logo@example.test"),
                (id: "two", filename: "report.pdf", mime: "application/pdf", cid: "logo@example.test"),
            ])
        }
        let persistence = try seededAttachmentRepairPersistence()
        let service = AttachmentRepairGmailService(rawMessage: raw, rawGate: gate)
        let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })
        let task = Task { try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id") }

        await gate.waitUntilEntered()
        task.cancel()
        await gate.open()

        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(await service.rawFetchCount == 1)
        #expect(await service.attachmentIDs == ["stale-id"])
        #expect(try persistence.attachments(accountID: "acct-1", messageID: "msg-1").map(\.id) == ["stale-id"])
    }
    @Test func downloadAttachmentWritesFetchedBytesToCachePath() async throws {
        let cache = try makeTemporaryDirectory()
        let downloads = try makeTemporaryDirectory()
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(attachmentTestAccount, makeActive: true)
        let service = AttachmentGmailServiceStub(data: Data("cached-pdf".utf8))
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            attachmentFileStore: AttachmentFileStore(cacheDirectory: cache, downloadsDirectory: downloads)
        )

        let path = try await engine.downloadAttachment(messageID: "msg-1", attachmentID: "att-1", filename: "report.pdf")

        expectAccountScopedCachePath(
            path,
            root: cache,
            messageID: "msg-1",
            attachmentID: "att-1",
            pathExtension: "pdf"
        )
        #expect(try Data(contentsOf: URL(filePath: path)) == Data("cached-pdf".utf8))
    }

    @Test func realLengthGmailAttachmentIDFitsTheFilesystemNameLimit() throws {
        let cache = try makeTemporaryDirectory()
        let store = AttachmentFileStore(
            cacheDirectory: cache,
            downloadsDirectory: try makeTemporaryDirectory()
        )
        let attachmentID = String(repeating: "a", count: 426)

        let path = try store.writeCache(
            Data("cached".utf8),
            accountID: "account-a",
            messageID: "1234567890abcdef",
            attachmentID: attachmentID,
            filename: "quarterly-report.pdf"
        )
        let file = URL(filePath: path)

        #expect(file.lastPathComponent.utf8.count <= Int(NAME_MAX))
        #expect(file.pathExtension == "pdf")
        #expect(try Data(contentsOf: file) == Data("cached".utf8))
        #expect(store.cachedFileURL(
            accountID: "account-a",
            messageID: "1234567890abcdef",
            attachmentID: attachmentID,
            filename: "quarterly-report.pdf",
            expectedByteCount: 6
        ) == file)
    }

    @Test func secondAttachmentOpenUsesTheVerifiedCacheWithoutAnotherGmailFetch() async throws {
        let cache = try makeTemporaryDirectory()
        let downloads = try makeTemporaryDirectory()
        let persistence = try seededAttachmentRepairPersistence()
        let service = ForwardAttachmentGmailService(data: Data("cached-pdf".utf8))
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            attachmentFileStore: AttachmentFileStore(cacheDirectory: cache, downloadsDirectory: downloads)
        )

        let first = try await engine.downloadAttachment(
            messageID: "msg-1",
            attachmentID: "stale-id",
            filename: "report.pdf"
        )
        let second = try await engine.downloadAttachment(
            messageID: "msg-1",
            attachmentID: "stale-id",
            filename: "report.pdf"
        )

        #expect(first == second)
        #expect(await service.fetchCount == 1)
    }

    @Test func attachmentCacheIsAccountScopedWithoutExposingAccountIdentifiers() async throws {
        let cache = try makeTemporaryDirectory()
        let downloads = try makeTemporaryDirectory()
        let persistence = try MailPersistenceController(inMemory: true)
        let firstAccount = Account(
            id: "private-account-a@example.test",
            email: "first@example.test",
            displayName: nil,
            avatarColor: "#505058"
        )
        let secondAccount = Account(
            id: "private-account-b@example.test",
            email: "second@example.test",
            displayName: nil,
            avatarColor: "#505058"
        )
        try persistence.upsertAccount(firstAccount, makeActive: true)
        try persistence.upsertAccount(secondAccount, makeActive: false)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { account in
                AttachmentGmailServiceStub(data: Data(account.id == firstAccount.id ? "first".utf8 : "second".utf8))
            },
            attachmentFileStore: AttachmentFileStore(cacheDirectory: cache, downloadsDirectory: downloads)
        )

        let firstPath = try await engine.downloadAttachment(
            messageID: "shared-message",
            attachmentID: "shared-attachment",
            filename: "shared.pdf"
        )
        try persistence.setActiveAccount(id: secondAccount.id)
        let secondPath = try await engine.downloadAttachment(
            messageID: "shared-message",
            attachmentID: "shared-attachment",
            filename: "shared.pdf"
        )

        #expect(firstPath != secondPath)
        #expect(try Data(contentsOf: URL(filePath: firstPath)) == Data("first".utf8))
        #expect(try Data(contentsOf: URL(filePath: secondPath)) == Data("second".utf8))
        for (path, account) in [(firstPath, firstAccount), (secondPath, secondAccount)] {
            let accountDirectory = URL(filePath: path).deletingLastPathComponent().lastPathComponent
            #expect(accountDirectory.count == 64)
            #expect(accountDirectory.allSatisfy { $0.isHexDigit && !$0.isUppercase })
            #expect(!path.contains(account.id))
            #expect(!path.contains(account.email))
        }
    }

    @Test func explicitAttachmentOpenAndSaveIgnoreTheAmbientActiveAccount() async throws {
        let cache = try makeTemporaryDirectory()
        let downloads = try makeTemporaryDirectory()
        let persistence = try MailPersistenceController(inMemory: true)
        let firstAccount = Account(
            id: "account-a",
            email: "first@example.test",
            displayName: nil,
            avatarColor: "#505058"
        )
        let secondAccount = Account(
            id: "account-b",
            email: "second@example.test",
            displayName: nil,
            avatarColor: "#505058"
        )
        try persistence.upsertAccount(firstAccount, makeActive: false)
        try persistence.upsertAccount(secondAccount, makeActive: true)
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { account in
                AttachmentGmailServiceStub(data: Data(account.id.utf8))
            },
            attachmentFileStore: AttachmentFileStore(
                cacheDirectory: cache,
                downloadsDirectory: downloads
            )
        )

        let cachePath = try await engine.downloadAttachment(
            messageID: "shared-message",
            attachmentID: "shared-attachment",
            filename: "open.txt",
            accountID: firstAccount.id
        )
        let savedPath = try await engine.saveAttachmentToDownloads(
            messageID: "shared-message",
            attachmentID: "shared-attachment",
            filename: "save.txt",
            accountID: firstAccount.id
        )

        #expect(try Data(contentsOf: URL(filePath: cachePath)) == Data(firstAccount.id.utf8))
        #expect(try Data(contentsOf: URL(filePath: savedPath)) == Data(firstAccount.id.utf8))
        #expect(try await engine.activeAccountID() == secondAccount.id)
    }

    @Test func exactAccountScopedRegularCacheEntryIsReusable() throws {
        let cache = try makeTemporaryDirectory()
        let store = AttachmentFileStore(
            cacheDirectory: cache,
            downloadsDirectory: try makeTemporaryDirectory()
        )
        let path = try store.writeCache(
            Data("cached".utf8),
            accountID: "account-a",
            messageID: "message",
            attachmentID: "attachment",
            filename: "report.pdf"
        )

        let reusable = store.cachedFileURL(
            accountID: "account-a",
            messageID: "message",
            attachmentID: "attachment",
            filename: "report.pdf",
            expectedByteCount: 6
        )

        #expect(reusable?.path == path)
    }

    @Test func cacheWritesKeepMailContentPrivateAndExcludedFromBackups() throws {
        let cache = try makeTemporaryDirectory()
        let store = AttachmentFileStore(
            cacheDirectory: cache,
            downloadsDirectory: try makeTemporaryDirectory()
        )

        let path = try store.writeCache(
            Data("cached".utf8),
            accountID: "account-a",
            messageID: "message",
            attachmentID: "attachment",
            filename: "report.pdf"
        )

        let fileURL = URL(filePath: path)
        let accountDirectory = fileURL.deletingLastPathComponent()
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let directoryAttributes = try FileManager.default.attributesOfItem(atPath: accountDirectory.path)
        #expect((fileAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect((directoryAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect(try fileURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try accountDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func cacheWritesCarryEmailAttachmentQuarantineProvenance() throws {
        let store = AttachmentFileStore(
            cacheDirectory: try makeTemporaryDirectory(),
            downloadsDirectory: try makeTemporaryDirectory()
        )

        let path = try store.writeCache(
            Data("cached".utf8),
            accountID: "account-a",
            messageID: "message",
            attachmentID: "attachment",
            filename: "report.pdf"
        )
        let properties = try #require(URL(filePath: path).resourceValues(
            forKeys: [.quarantinePropertiesKey]
        ).quarantineProperties)

        #expect(!properties.isEmpty)
        #expect(try extendedAttribute("com.apple.quarantine", at: URL(filePath: path)) != nil)

        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/ZenMailNative/Services/NativeZenMailEngine.swift"),
            encoding: .utf8
        )
        #expect(source.contains("kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment"))
        #expect(source.contains("kLSQuarantineAgentNameKey as String: \"ZenMail\""))
        #expect(source.contains("scheduleAttachmentCachePrune()"))
    }

    @Test func cachePruningRemovesOnlyRegularFilesOlderThanThirtyDays() throws {
        let cache = try makeTemporaryDirectory()
        let store = AttachmentFileStore(
            cacheDirectory: cache,
            downloadsDirectory: try makeTemporaryDirectory()
        )
        let oldPath = try store.writeCache(
            Data("old".utf8),
            accountID: "account-a",
            messageID: "old-message",
            attachmentID: "attachment",
            filename: "old.pdf"
        )
        let recentPath = try store.writeCache(
            Data("recent".utf8),
            accountID: "account-a",
            messageID: "recent-message",
            attachmentID: "attachment",
            filename: "recent.pdf"
        )
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-31 * 86_400)],
            ofItemAtPath: oldPath
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-29 * 86_400)],
            ofItemAtPath: recentPath
        )

        try store.pruneCache(olderThan: now.addingTimeInterval(-30 * 86_400))

        #expect(!FileManager.default.fileExists(atPath: oldPath))
        #expect(FileManager.default.fileExists(atPath: recentPath))
    }

    @Test(arguments: ["stale-size", "symlink", "directory"])
    func invalidAccountScopedCacheEntriesAreNotReusable(kind: String) throws {
        let cache = try makeTemporaryDirectory()
        let store = AttachmentFileStore(
            cacheDirectory: cache,
            downloadsDirectory: try makeTemporaryDirectory()
        )
        let path = try store.writeCache(
            Data("cached".utf8),
            accountID: "account-a",
            messageID: "message",
            attachmentID: "attachment",
            filename: "report.pdf"
        )
        let url = URL(filePath: path)
        let expectedByteCount: Int64
        switch kind {
        case "stale-size":
            expectedByteCount = 7
        case "symlink":
            expectedByteCount = 6
            try FileManager.default.removeItem(at: url)
            let target = cache.appending(path: "untrusted")
            try Data("cached".utf8).write(to: target)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        default:
            expectedByteCount = 6
            try FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }

        #expect(store.cachedFileURL(
            accountID: "account-a",
            messageID: "message",
            attachmentID: "attachment",
            filename: "report.pdf",
            expectedByteCount: expectedByteCount
        ) == nil)
    }

    @Test func missingAndLegacyUnscopedCacheEntriesAreNotReusable() throws {
        let cache = try makeTemporaryDirectory()
        let store = AttachmentFileStore(
            cacheDirectory: cache,
            downloadsDirectory: try makeTemporaryDirectory()
        )
        let legacy = cache.appending(path: "message-attachment-report.pdf")
        try Data("legacy".utf8).write(to: legacy)

        #expect(store.cachedFileURL(
            accountID: "account-a",
            messageID: "message",
            attachmentID: "attachment",
            filename: "report.pdf",
            expectedByteCount: 6
        ) == nil)
        #expect(store.cachedFileURL(
            accountID: "account-a",
            messageID: "missing",
            attachmentID: "missing",
            filename: "report.pdf",
            expectedByteCount: 0
        ) == nil)
    }

    @Test func validForwardCacheHitStagesThroughFileCloneWithoutFetchingGmail() async throws {
        let cache = try makeTemporaryDirectory()
        let downloads = try makeTemporaryDirectory()
        let stagingRoot = try makeTemporaryDirectory()
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(attachmentTestAccount, makeActive: true)
        let fileStore = AttachmentFileStore(cacheDirectory: cache, downloadsDirectory: downloads)
        let cachedPath = try fileStore.writeCache(
            Data("cached".utf8),
            accountID: attachmentTestAccount.id,
            messageID: "message",
            attachmentID: "attachment",
            filename: "report.pdf"
        )
        let gmail = ForwardAttachmentGmailService(data: Data("network".utf8))
        let cloneRecorder = LockedCacheCloneRecorder()
        let stagingStore = OutgoingAttachmentStagingStore(
            rootURL: stagingRoot,
            makeID: { "forwarded" },
            startSecurityScopedAccess: { _ in false },
            cloneFile: { source, destination in
                try cloneRecorder.clone(source: source, destination: destination)
                return true
            }
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in gmail },
            attachmentFileStore: fileStore,
            outgoingAttachmentStore: stagingStore
        )
        let metadata = MessageAttachment(
            id: "attachment",
            messageID: "message",
            filename: "report.pdf",
            mimeType: "application/pdf",
            sizeBytes: 6
        )

        let staged = try await engine.stageForwardedAttachment(
            metadata,
            filename: metadata.filename,
            accountID: attachmentTestAccount.id,
            draftID: "forward-draft"
        )

        #expect(await gmail.fetchCount == 0)
        #expect(cloneRecorder.sources == [URL(filePath: cachedPath)])
        #expect(staged.byteCount == 6)
        #expect(try stagingStore.data(
            for: staged,
            accountID: attachmentTestAccount.id,
            draftID: "forward-draft"
        ) == Data("cached".utf8))
    }

    @Test func cacheMutationBetweenValidationAndCloneFallsBackToGmail() async throws {
        let cache = try makeTemporaryDirectory()
        let downloads = try makeTemporaryDirectory()
        let stagingRoot = try makeTemporaryDirectory()
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(attachmentTestAccount, makeActive: true)
        let fileStore = AttachmentFileStore(cacheDirectory: cache, downloadsDirectory: downloads)
        _ = try fileStore.writeCache(
            Data("cached".utf8),
            accountID: attachmentTestAccount.id,
            messageID: "message",
            attachmentID: "attachment",
            filename: "report.pdf"
        )
        let gmail = ForwardAttachmentGmailService(data: Data("remote".utf8))
        let stagingStore = OutgoingAttachmentStagingStore(
            rootURL: stagingRoot,
            makeID: { "forwarded-after-cache-race" },
            startSecurityScopedAccess: { _ in false },
            cloneFile: { source, destination in
                // The cache was valid when the engine inspected it, then a
                // concurrent replacement changed it before the staged copy.
                try Data("changed".utf8).write(to: source, options: .atomic)
                try FileManager.default.copyItem(at: source, to: destination)
                return true
            }
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in gmail },
            attachmentFileStore: fileStore,
            outgoingAttachmentStore: stagingStore
        )
        let metadata = MessageAttachment(
            id: "attachment",
            messageID: "message",
            filename: "report.pdf",
            mimeType: "application/pdf",
            sizeBytes: 6
        )

        let staged = try await engine.stageForwardedAttachment(
            metadata,
            filename: metadata.filename,
            accountID: attachmentTestAccount.id,
            draftID: "forward-draft"
        )

        #expect(await gmail.fetchCount == 1)
        #expect(staged.byteCount == 6)
        #expect(try stagingStore.data(
            for: staged,
            accountID: attachmentTestAccount.id,
            draftID: "forward-draft"
        ) == Data("remote".utf8))
    }

    @Test(arguments: ["missing", "stale-size", "symlink", "directory", "legacy"])
    func invalidForwardCacheEntryFallsBackToExplicitAccountGmail(kind: String) async throws {
        let cache = try makeTemporaryDirectory()
        let downloads = try makeTemporaryDirectory()
        let stagingRoot = try makeTemporaryDirectory()
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(attachmentTestAccount, makeActive: true)
        let fileStore = AttachmentFileStore(cacheDirectory: cache, downloadsDirectory: downloads)
        if kind == "stale-size" || kind == "symlink" || kind == "directory" {
            let path = try fileStore.writeCache(
                kind == "stale-size" ? Data("cached".utf8) : Data("network".utf8),
                accountID: attachmentTestAccount.id,
                messageID: "message",
                attachmentID: "attachment",
                filename: "report.pdf"
            )
            if kind == "symlink" {
                let url = URL(filePath: path)
                try FileManager.default.removeItem(at: url)
                let target = cache.appending(path: "untrusted-network")
                try Data("network".utf8).write(to: target)
                try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
            } else if kind == "directory" {
                let url = URL(filePath: path)
                try FileManager.default.removeItem(at: url)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            }
        } else if kind == "legacy" {
            try Data("network".utf8).write(to: cache.appending(path: "message-attachment-report.pdf"))
        }
        let gmail = ForwardAttachmentGmailService(data: Data("network".utf8))
        let cloneRecorder = LockedCacheCloneRecorder()
        let stagingStore = OutgoingAttachmentStagingStore(
            rootURL: stagingRoot,
            makeID: { "fallback-\(kind)" },
            startSecurityScopedAccess: { _ in false },
            cloneFile: { source, destination in
                try cloneRecorder.clone(source: source, destination: destination)
                return true
            }
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { account in
                #expect(account.id == attachmentTestAccount.id)
                return gmail
            },
            attachmentFileStore: fileStore,
            outgoingAttachmentStore: stagingStore
        )
        let metadata = MessageAttachment(
            id: "attachment",
            messageID: "message",
            filename: "report.pdf",
            mimeType: "application/pdf",
            sizeBytes: 7
        )

        let staged = try await engine.stageForwardedAttachment(
            metadata,
            filename: metadata.filename,
            accountID: attachmentTestAccount.id,
            draftID: "forward-draft"
        )

        #expect(await gmail.fetchCount == 1)
        #expect(cloneRecorder.sources.isEmpty)
        #expect(try stagingStore.data(
            for: staged,
            accountID: attachmentTestAccount.id,
            draftID: "forward-draft"
        ) == Data("network".utf8))
    }

    @Test func saveAttachmentCopiesFetchedBytesToInjectedDownloadsDirectory() async throws {
        let cache = try makeTemporaryDirectory()
        let downloads = try makeTemporaryDirectory()
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(attachmentTestAccount, makeActive: true)
        let service = AttachmentGmailServiceStub(data: Data("download-pdf".utf8))
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            attachmentFileStore: AttachmentFileStore(cacheDirectory: cache, downloadsDirectory: downloads)
        )

        let path = try await engine.saveAttachmentToDownloads(messageID: "msg-1", attachmentID: "att-1", filename: "report.pdf")

        #expect(path == downloads.appending(path: "report.pdf").path)
        #expect(try Data(contentsOf: URL(filePath: path)) == Data("download-pdf".utf8))
        #expect(try extendedAttribute("com.apple.quarantine", at: URL(filePath: path)) != nil)
        let properties = try #require(URL(filePath: path).resourceValues(
            forKeys: [.quarantinePropertiesKey]
        ).quarantineProperties)
        #expect(!properties.isEmpty)
    }

    @Test func saveAttachmentDoesNotOverwriteExistingDownload() async throws {
        let cache = try makeTemporaryDirectory()
        let downloads = try makeTemporaryDirectory()
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(attachmentTestAccount, makeActive: true)
        let service = AttachmentGmailServiceStub(data: Data("download-pdf".utf8))
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            attachmentFileStore: AttachmentFileStore(cacheDirectory: cache, downloadsDirectory: downloads)
        )

        let first = try await engine.saveAttachmentToDownloads(messageID: "msg-1", attachmentID: "att-1", filename: "report.pdf")
        let second = try await engine.saveAttachmentToDownloads(messageID: "msg-1", attachmentID: "att-1", filename: "report.pdf")

        #expect(first == downloads.appending(path: "report.pdf").path)
        #expect(second == downloads.appending(path: "report 2.pdf").path)
        #expect(try Data(contentsOf: URL(filePath: first)) == Data("download-pdf".utf8))
        #expect(try Data(contentsOf: URL(filePath: second)) == Data("download-pdf".utf8))
    }

    @Test func filenamesAreBasenamesInsideDestination() async throws {
        let cache = try makeTemporaryDirectory()
        let downloads = try makeTemporaryDirectory()
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(attachmentTestAccount, makeActive: true)
        let service = AttachmentGmailServiceStub(data: Data("safe".utf8))
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            attachmentFileStore: AttachmentFileStore(cacheDirectory: cache, downloadsDirectory: downloads)
        )

        let path = try await engine.saveAttachmentToDownloads(messageID: "msg-1", attachmentID: "att-1", filename: "../escape.pdf")

        #expect(path == downloads.appending(path: "escape.pdf").path)
        #expect(path.hasPrefix(downloads.path))
    }

    @Test(arguments: ["", ".", "..", "../"])
    func dotIshFilenamesFallBackToAttachment(filename: String) async throws {
        let cache = try makeTemporaryDirectory()
        let downloads = try makeTemporaryDirectory()
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(attachmentTestAccount, makeActive: true)
        let service = AttachmentGmailServiceStub(data: Data("safe".utf8))
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in service },
            attachmentFileStore: AttachmentFileStore(cacheDirectory: cache, downloadsDirectory: downloads)
        )

        let path = try await engine.saveAttachmentToDownloads(messageID: "msg-1", attachmentID: "att-1", filename: filename)

        #expect(path == downloads.appending(path: "attachment").path)
    }

    @Test func identitiesSurfaceLocalCacheWriteFailureAfterGmailSuccess() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(attachmentTestAccount, makeActive: true)
        try persistence.upsertIdentity(
            accountID: attachmentTestAccount.id,
            identity: SendAsIdentity(email: "stale@example.com", displayName: nil, signatureHTML: "<p>stale</p>", isPrimary: true)
        )
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in AttachmentGmailServiceStub(
                data: Data(),
                identities: [SendAsIdentity(email: "fresh@example.com", displayName: nil, signatureHTML: "<p>fresh</p>", isPrimary: true)]
            ) },
            identityCacheWriter: { _, _ in throw AttachmentTestError.cacheWriteFailed }
        )

        await #expect(throws: AttachmentTestError.cacheWriteFailed) {
            _ = try await engine.identities()
        }
    }

    @Test func identitiesPruneStaleLocalRowsAfterSuccessfulGmailRefresh() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(attachmentTestAccount, makeActive: true)
        try persistence.upsertIdentity(
            accountID: attachmentTestAccount.id,
            identity: SendAsIdentity(email: "kept@example.com", displayName: nil, signatureHTML: "<p>old</p>", isPrimary: false)
        )
        try persistence.upsertIdentity(
            accountID: attachmentTestAccount.id,
            identity: SendAsIdentity(email: "removed@example.com", displayName: nil, signatureHTML: "<p>removed</p>", isPrimary: true)
        )
        let remote = [SendAsIdentity(email: "kept@example.com", displayName: "Kept", signatureHTML: "<p>new</p>", isPrimary: true)]
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { _ in AttachmentGmailServiceStub(data: Data(), identities: remote) }
        )

        #expect(try await engine.identities() == remote)
        #expect(try persistence.identities(accountID: attachmentTestAccount.id) == remote)
    }
}

private let attachmentTestAccount = Account(id: "acct-1", email: "person@example.com", displayName: "Person", avatarColor: "#505058")

private struct AttachmentGmailServiceStub: NativeGmailAccountService {
    let data: Data
    var identities: [SendAsIdentity] = []

    func fetchProfile() async throws -> GTLRGmail_Profile { GTLRGmail_Profile() }
    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse { GTLRGmail_ListLabelsResponse() }
    func listRawThreadPage(labelIDs: [String], maxResults: Int?, pageToken: String?, query: String?, includeSpamTrash: Bool) async throws -> GmailRawThreadPage {
        throw CancellationError()
    }
    func fetchRawThread(id: String) async throws -> GmailRawThread {
        throw CancellationError()
    }
    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage {
        throw CancellationError()
    }
    func fetchAttachment(messageID: String, attachmentID: String) async throws -> Data {
        data
    }

    func fetchSendAsIdentities() async throws -> [SendAsIdentity] {
        identities
    }
}

private actor ForwardAttachmentGmailService: NativeGmailAccountService {
    let data: Data
    private(set) var fetchCount = 0

    init(data: Data) {
        self.data = data
    }

    func fetchProfile() async throws -> GTLRGmail_Profile { GTLRGmail_Profile() }
    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse { GTLRGmail_ListLabelsResponse() }
    func listRawThreadPage(
        labelIDs: [String],
        maxResults: Int?,
        pageToken: String?,
        query: String?,
        includeSpamTrash: Bool
    ) async throws -> GmailRawThreadPage { throw CancellationError() }
    func fetchRawThread(id: String) async throws -> GmailRawThread { throw CancellationError() }
    func listRawHistoryPage(
        startHistoryID: UInt64,
        pageToken: String?,
        historyTypes: [String]
    ) async throws -> GmailRawHistoryPage { throw CancellationError() }
    func fetchAttachment(messageID: String, attachmentID: String) async throws -> Data {
        fetchCount += 1
        return data
    }
}

private final class LockedCacheCloneRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storedSources: [URL] = []

    var sources: [URL] { lock.withLock { storedSources } }

    func clone(source: URL, destination: URL) throws {
        lock.withLock { storedSources.append(source) }
        try FileManager.default.copyItem(at: source, to: destination)
    }
}

private enum AttachmentFetchBehavior: Sendable {
    case success
    case request(Int)
    case transport
    case cancellation
    case invalidPayload
}

private enum AttachmentRawFailure: Sendable, Equatable {
    case none
    case transport
    case cancellation
}

private actor AttachmentRepairGmailService: NativeGmailAccountService {
    let rawMessage: GmailRawMessage
    let staleGate: AttachmentRepairGate?
    let rawGate: AttachmentRepairGate?
    let retryGate: AttachmentRepairGate?
    let initialBehavior: AttachmentFetchBehavior
    let retryBehavior: AttachmentFetchBehavior
    let rawFailure: AttachmentRawFailure
    private(set) var attachmentIDs: [String] = []
    private(set) var rawFetchCount = 0

    init(
        rawMessage: GmailRawMessage,
        staleGate: AttachmentRepairGate? = nil,
        rawGate: AttachmentRepairGate? = nil,
        retryGate: AttachmentRepairGate? = nil,
        initialBehavior: AttachmentFetchBehavior = .request(404),
        retryBehavior: AttachmentFetchBehavior = .success,
        rawFailure: AttachmentRawFailure = .none
    ) {
        self.rawMessage = rawMessage
        self.staleGate = staleGate
        self.rawGate = rawGate
        self.retryGate = retryGate
        self.initialBehavior = initialBehavior
        self.retryBehavior = retryBehavior
        self.rawFailure = rawFailure
    }

    func fetchProfile() async throws -> GTLRGmail_Profile { GTLRGmail_Profile() }
    func fetchLabels() async throws -> GTLRGmail_ListLabelsResponse { GTLRGmail_ListLabelsResponse() }
    func listRawThreadPage(labelIDs: [String], maxResults: Int?, pageToken: String?, query: String?, includeSpamTrash: Bool) async throws -> GmailRawThreadPage { throw CancellationError() }
    func fetchRawThread(id: String) async throws -> GmailRawThread { throw CancellationError() }
    func listRawHistoryPage(startHistoryID: UInt64, pageToken: String?, historyTypes: [String]) async throws -> GmailRawHistoryPage { throw CancellationError() }

    func fetchAttachment(messageID: String, attachmentID: String) async throws -> Data {
        attachmentIDs.append(attachmentID)
        if attachmentID == "stale-id" {
            await staleGate?.wait()
            return try fetchResult(for: initialBehavior)
        }
        await retryGate?.wait()
        return try fetchResult(for: retryBehavior)
    }

    func fetchRawMessage(id: String) async throws -> GmailRawMessage {
        rawFetchCount += 1
        await rawGate?.wait()
        if rawFailure == .transport { throw GmailServiceError.transportFailed("raw-unavailable") }
        if rawFailure == .cancellation { throw CancellationError() }
        return rawMessage
    }

    private func fetchResult(for behavior: AttachmentFetchBehavior) throws -> Data {
        switch behavior {
        case .success: return Data("fresh".utf8)
        case .request(let status):
            let outcome: GmailRequestOutcome = (status == 429 || status >= 500) ? .retryAfter(nil) : (status == 401 || status == 403 ? .authFailed : .permanentFailure)
            throw GmailServiceError.requestFailed(GmailRequestFailure(outcome: outcome, statusCode: status, summary: "status=\(status)"))
        case .transport: throw GmailServiceError.transportFailed("offline")
        case .cancellation: throw CancellationError()
        case .invalidPayload: throw GmailServiceError.invalidPayload("invalid attachment data")
        }
    }
}

private actor AttachmentRepairGate {
    private var entered = false
    private var isOpen = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        entered = true
        let waiters = startWaiters
        startWaiters.removeAll()
        waiters.forEach { $0.resume() }
        if isOpen { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func open() {
        isOpen = true
        continuation?.resume()
        continuation = nil
    }
}

private func seededAttachmentRepairPersistence(storedCID: String? = "logo@example.test") throws -> MailPersistenceController {
    let persistence = try MailPersistenceController(inMemory: true)
    try persistence.upsertAccount(attachmentTestAccount, makeActive: true)
    try persistence.upsertSyncedThread(MailSyncThreadSnapshot(
        accountID: attachmentTestAccount.id,
        threadID: "thread-1",
        historyID: "1",
        subject: "Attachment",
        snippet: "Attachment",
        labels: ["INBOX"],
        categories: [],
        unread: false,
        starred: false,
        archived: false,
        lastMessageAt: Date(timeIntervalSince1970: 1),
        messages: [MailSyncMessageSnapshot(
            gmailMessageID: "msg-1",
            threadID: "thread-1",
            rfcMessageID: nil,
            inReplyTo: nil,
            references: [],
            senderName: nil,
            senderEmail: "sender@example.test",
            recipients: [],
            date: Date(timeIntervalSince1970: 1),
            subject: "Attachment",
            bodyPreview: "Attachment",
            bodyHTML: "",
            bodyText: nil,
            sanitizedHTML: "",
            labels: ["INBOX"]
        )],
        attachments: [MailSyncAttachmentSnapshot(
            gmailMessageID: "msg-1",
            attachmentID: "stale-id",
            filename: "report.pdf",
            mimeType: "application/pdf",
            sizeBytes: 10,
            contentID: storedCID,
            inline: true
        )]
    ))
    return persistence
}

private func expectRepairSuccess(
    raw: GmailRawMessage,
    expectedID: String,
    storedCID: String? = "logo@example.test"
) async throws {
    let persistence = try seededAttachmentRepairPersistence(storedCID: storedCID)
    let service = AttachmentRepairGmailService(rawMessage: raw)
    let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })
    #expect(try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id") == Data("fresh".utf8))
    #expect(await service.attachmentIDs == ["stale-id", expectedID])
    #expect(try persistence.attachments(accountID: "acct-1", messageID: "msg-1").map(\.id) == [expectedID])
}

private func expectRepairFailure(
    raw: GmailRawMessage,
    expectedError: AttachmentRepairError,
    storedCID: String? = "logo@example.test"
) async throws {
    let persistence = try seededAttachmentRepairPersistence(storedCID: storedCID)
    let service = AttachmentRepairGmailService(rawMessage: raw)
    let engine = NativeZenMailEngine(persistence: persistence, gmailServiceFactory: { _ in service })
    do {
        _ = try await engine.attachmentData(messageID: "msg-1", attachmentID: "stale-id")
        Issue.record("expected attachment repair selection failure")
    } catch let error as AttachmentRepairError {
        #expect(error == expectedError)
    } catch {
        Issue.record("unexpected selection error type: \(type(of: error))")
    }
    #expect(await service.attachmentIDs == ["stale-id"])
    #expect(try persistence.attachments(accountID: "acct-1", messageID: "msg-1").map(\.id) == ["stale-id"])
}

private func attachmentRawMessage(
    _ attachments: [(id: String, filename: String, mime: String, cid: String?)]
) throws -> GmailRawMessage {
    let parts: [[String: Any]] = attachments.map { attachment in
        var part: [String: Any] = [
            "mimeType": attachment.mime,
            "filename": attachment.filename,
            "body": ["attachmentId": attachment.id, "size": 10],
        ]
        if let cid = attachment.cid {
            part["headers"] = [["name": "Content-ID", "value": cid]]
        }
        return part
    }
    let data = try JSONSerialization.data(withJSONObject: [
        "id": "msg-1",
        "threadId": "thread-1",
        "payload": ["mimeType": "multipart/mixed", "parts": parts],
    ])
    return try JSONDecoder().decode(GmailRawMessage.self, from: data)
}

private enum AttachmentTestError: Error, Equatable {
    case cacheWriteFailed
    case persistenceWriteFailed
}

private func makeTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func expectAccountScopedCachePath(
    _ path: String,
    root: URL,
    messageID: String,
    attachmentID: String,
    pathExtension: String
) {
    let file = URL(filePath: path)
    let accountDirectory = file.deletingLastPathComponent()
    let identity = PrivateFilesystemScope.component(
        for: "\(messageID)\u{0}\(attachmentID)"
    )
    #expect(file.lastPathComponent == "\(identity).\(pathExtension)")
    #expect(
        accountDirectory.deletingLastPathComponent().standardizedFileURL.path
            == root.standardizedFileURL.path
    )
    #expect(accountDirectory.lastPathComponent.count == 64)
    #expect(accountDirectory.lastPathComponent.allSatisfy { $0.isHexDigit && !$0.isUppercase })
}

private func extendedAttribute(_ name: String, at url: URL) throws -> String? {
    let length = url.path.withCString { path in
        getxattr(path, name, nil, 0, 0, 0)
    }
    guard length >= 0 else {
        if errno == ENOATTR { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    var data = Data(count: length)
    let read = data.withUnsafeMutableBytes { bytes in
        url.path.withCString { path in
            getxattr(path, name, bytes.baseAddress, length, 0, 0)
        }
    }
    guard read >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    return String(data: data, encoding: .utf8)
}
