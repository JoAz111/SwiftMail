// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail Intelligence Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("On-device mail intelligence boundary")
struct MailIntelligenceTests {
    @Test func classificationInputKeepsSubjectAndAtMostFourHundredBodyCharacters() {
        let input = MailIntelligenceInput.classification(
            subject: "  Quarterly update  ",
            bodyText: String(repeating: "é", count: 500),
            gmailImportant: true
        )

        #expect(input.subject == "Quarterly update")
        #expect(input.bodyText.count == 400)
        #expect(input.gmailImportant)
    }

    @Test func classificationInputNormalizesEmptyAndOversizedSubjects() {
        let empty = MailIntelligenceInput.classification(
            subject: " \n ",
            bodyText: "Body",
            gmailImportant: false
        )
        let oversized = MailIntelligenceInput.classification(
            subject: String(repeating: "S", count: 600),
            bodyText: nil,
            gmailImportant: false
        )

        #expect(empty.subject == "(No subject)")
        #expect(oversized.subject.count == 256)
        #expect(oversized.bodyText.isEmpty)
    }

    @Test func shippingCategoryContractContainsExactlySevenStableValues() {
        #expect(MailIntelligenceCategory.allCases.map(\.rawValue) == [
            "priority",
            "personal",
            "transactions",
            "newsletters",
            "promotions",
            "notifications",
            "other",
        ])
    }

    @Test func summaryInputIsBoundedBelowTheModelsContextWindow() {
        let input = MailIntelligenceInput.summary(
            subject: String(repeating: "S", count: 300),
            bodyText: String(repeating: "界", count: 8_000)
        )

        #expect(input.subject.count == 256)
        #expect(input.bodyText.count == 3_000)
    }

    @Test func productionProviderUsesOnlyTheOnDeviceSystemModel() throws {
        let source = try String(contentsOf: productionProviderURL, encoding: .utf8)

        #expect(source.contains("SystemLanguageModel.default"))
        #expect(source.contains("LanguageModelSession"))
        #expect(source.contains("@Generable(description:"))
        #expect(source.contains("@Guide(description:"))
        #expect(source.contains("generating: GeneratedClassification.self"))
        #expect(source.contains("sampling: .greedy"))
        #expect(source.contains("streamResponse(to:"))
        #expect(!source.contains("PrivateCloudComputeLanguageModel"))
    }

    /// Shield reads only the first line (BENIGN / UNCERTAIN / CONFIRMED|quote);
    /// anything the model writes past that is latency spent on discarded text.
    /// A truncated quote is still a substring of the email, so a cut-off
    /// CONFIRMED line still verifies.
    @Test func shieldReviewCapsGenerationNearItsOneLineVerdict() {
        #expect(FoundationModelsMailShieldReviewer.generationOptions.maximumResponseTokens == 48)
    }

    /// Summaries are at most three concise sentences; the cap stops runaway
    /// generations from holding the on-device model.
    @Test func summaryCapsGenerationNearThreeSentences() {
        #expect(FoundationModelsMailIntelligence.summaryGenerationOptions.maximumResponseTokens == 160)
    }

    /// Every availability check and review used to build a new
    /// SystemLanguageModel; the configured model is built once.
    @Test func shieldReviewerReusesOneConfiguredSystemModel() {
        #expect(FoundationModelsMailShieldReviewer.model === FoundationModelsMailShieldReviewer.model)
    }

    @Test func productionClassificationUsesAFreshSessionPerEmail() throws {
        let source = try String(contentsOf: productionProviderURL, encoding: .utf8)
        #expect(!source.contains("classificationSession"))
        #expect(source.contains("let session = LanguageModelSession("))
    }

    @Test func syncQueuesClassificationOnlyAfterDurableThreadUpsert() throws {
        let root = productionProviderURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appending(path: "Engine/Sync/NativeMailSyncEngine.swift"),
            encoding: .utf8
        )

        let upsert = try #require(source.range(of: "try persistence.upsertSyncedThread(snapshot)"))
        let enqueue = try #require(source.range(
            of: "await intelligenceCoordinator?.enqueueClassification(forNewMail: snapshot)",
            range: upsert.upperBound..<source.endIndex
        ))
        #expect(upsert.upperBound < enqueue.lowerBound)
    }

    @Test func historicalMetadataSyncDoesNotQueueSmartClassification() throws {
        let root = productionProviderURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let syncSource = try String(
            contentsOf: root.appending(path: "Engine/Sync/NativeMailSyncEngine.swift"),
            encoding: .utf8
        )
        let engineSource = try String(
            contentsOf: root.appending(path: "Services/NativeZenMailEngine.swift"),
            encoding: .utf8
        )

        #expect(syncSource.contains("classifyAsNewMail: newMailCountsByThreadID[threadID] != nil"))
        #expect(!engineSource.contains("unclassifiedIntelligenceCandidates"))
    }

    @Test func nativeEngineWiresTheOnDeviceProviderIntoItsDefaultSyncEngine() throws {
        let root = productionProviderURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appending(path: "Services/NativeZenMailEngine.swift"),
            encoding: .utf8
        )

        #expect(source.contains("FoundationModelsMailIntelligence()"))
        #expect(source.contains("MailIntelligenceCoordinator("))
        #expect(source.contains("intelligenceCoordinator: intelligenceCoordinator"))
    }

    private var productionProviderURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Sources/ZenMailNative/Services/Intelligence/FoundationModelsMailIntelligence.swift")
    }
}
