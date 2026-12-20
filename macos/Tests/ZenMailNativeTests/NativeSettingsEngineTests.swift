// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Settings Engine Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import CoreData
import Foundation
import GoogleAPIClientForREST_Gmail
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct NativeSettingsEngineTests {
    @Test func globalMetaRoundTripsThroughNativeEngine() async throws {
        let (engine, persistence) = try makeEngine()

        try await engine.setMetaValue(key: "theme", value: "dark")

        #expect(try await engine.metaValue(key: "theme") == "dark")
        #expect(try persistence.metaValue(accountID: "", key: "theme") == "dark")
    }

    @Test func aiSettingsReadAndWriteGlobalMetaKeys() async throws {
        let (engine, _) = try makeEngine()

        try await engine.setAISetting(key: "ai_classification_enabled", value: "true")
        try await engine.setAISetting(key: "ai_summaries_enabled", value: "true")

        #expect(try await engine.aiSettings() == AISettings(
            classificationEnabled: true,
            summariesEnabled: true
        ))
    }

    @Test func identitiesLoadForActiveAccountPrimaryFirst() async throws {
        let (engine, persistence) = try makeEngine()
        try seedIdentity(persistence, accountID: "acct-1", email: "secondary@example.com", isPrimary: false)
        try seedIdentity(persistence, accountID: "acct-1", email: "primary@example.com", isPrimary: true)
        try seedIdentity(persistence, accountID: "acct-2", email: "other@example.com", isPrimary: true)

        #expect(try await engine.identities().map(\.email) == ["primary@example.com", "secondary@example.com"])
    }

    @Test func explicitSettingsWritesTargetTheirCapturedAccountAfterTheActiveAccountChanges() async throws {
        let persistence = try MailPersistenceController(inMemory: true)
        try persistence.upsertAccount(
            Account(id: "acct-1", email: "owner@example.com", displayName: "Owner", avatarColor: "#505058"),
            makeActive: true
        )
        try persistence.upsertAccount(
            Account(id: "acct-2", email: "other@example.com", displayName: "Other", avatarColor: "#505058"),
            makeActive: false
        )
        let firstAccountService = SettingsGmailServiceSpy()
        let secondAccountService = SettingsGmailServiceSpy()
        let engine = NativeZenMailEngine(
            persistence: persistence,
            gmailServiceFactory: { account in
                account.id == "acct-1" ? firstAccountService : secondAccountService
            }
        )
        // Account A's pane captured its id, then the user switched to B before
        // the asynchronous Gmail write reached the engine.
        try persistence.setActiveAccount(id: "acct-2")
        let vacation = VacationSettings(
            enabled: true,
            subject: "Away",
            bodyHTML: "<p>Back soon</p>",
            contactsOnly: false,
            domainOnly: false,
            startDate: nil,
            endDate: nil
        )

        try await engine.updateSignature(
            email: "alias@example.com",
            signatureHTML: "<p>First account</p>",
            accountID: "acct-1"
        )
        try await engine.updateVacationSettings(vacation, accountID: "acct-1")

        #expect(await firstAccountService.signatureEmails == ["alias@example.com"])
        #expect(await firstAccountService.vacationWrites == [vacation])
        #expect(await secondAccountService.signatureEmails.isEmpty)
        #expect(await secondAccountService.vacationWrites.isEmpty)
        #expect(
            try persistence.identities(accountID: "acct-1").map(\.signatureHTML) == ["<p>First account</p>"]
        )
        #expect(try persistence.identities(accountID: "acct-2").isEmpty)
    }
}

private actor SettingsGmailServiceSpy: NativeGmailAccountService {
    private(set) var signatureEmails: [String] = []
    private(set) var vacationWrites: [VacationSettings] = []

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

    func updateSignature(email: String, signatureHTML: String) async throws -> SendAsIdentity {
        signatureEmails.append(email)
        return SendAsIdentity(
            email: email,
            displayName: nil,
            signatureHTML: signatureHTML,
            isPrimary: false
        )
    }

    func updateVacationSettings(_ settings: VacationSettings) async throws {
        vacationWrites.append(settings)
    }
}

private func makeEngine() throws -> (NativeZenMailEngine, MailPersistenceController) {
    let persistence = try MailPersistenceController(inMemory: true)
    try persistence.upsertAccount(
        Account(id: "acct-1", email: "owner@example.com", displayName: "Owner", avatarColor: "#505058"),
        makeActive: true
    )
    try persistence.upsertAccount(
        Account(id: "acct-2", email: "other@example.com", displayName: "Other", avatarColor: "#505058"),
        makeActive: false
    )
    return (NativeZenMailEngine(persistence: persistence), persistence)
}

private func seedIdentity(
    _ persistence: MailPersistenceController,
    accountID: String,
    email: String,
    isPrimary: Bool
) throws {
    let context = persistence.container.viewContext
    try context.performAndWait {
        let identity = NSEntityDescription.insertNewObject(forEntityName: "Identity", into: context)
        identity.setValue(accountID, forKey: "accountID")
        identity.setValue(email, forKey: "email")
        identity.setValue(email, forKey: "displayName")
        identity.setValue("<p>\(email)</p>", forKey: "signatureHTML")
        identity.setValue(isPrimary, forKey: "isPrimary")
        try context.save()
    }
}
