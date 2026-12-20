// SPDX-License-Identifier: MIT
//
// This file defines the observable Mail Shield Store state coordinator. It translates user intent and engine events into cached or optimistic UI state so views can stay thin and interactions remain immediate.

import Foundation
import Observation

/// Transient reading-pane state for ZenMail Shield. The deterministic verdict
/// is published before any network work; RDAP can only enrich that verdict.
@MainActor
@Observable
final class MailShieldStore {
    /// The deterministic analysis. Injected so tests can observe where it runs.
    typealias Analysis = @Sendable (
        _ messages: [MailMessage],
        _ accountEmail: String?,
        _ registrationDates: [String: Date],
        _ attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]]
    ) -> MailShieldVerdict?

    private let domainRegistration: any DomainRegistrationProviding
    private let semanticReviewer: any MailShieldSemanticReviewProviding
    private let analysis: Analysis
    private var generation = UUID()
    private var semanticReviews: [MailMessage.ID: MailShieldSemanticReview] = [:]

    private(set) var displayedThreadID: MailThread.ID?
    private(set) var displayedAccountEmail: String?
    private(set) var verdict: MailShieldVerdict?

    init(
        domainRegistration: any DomainRegistrationProviding = DomainRegistrationService.shared,
        semanticReviewer: any MailShieldSemanticReviewProviding =
            FoundationModelsMailShieldReviewer(),
        analysis: @escaping Analysis = { messages, accountEmail, registrationDates, attachments in
            MailShieldAnalyzer.analyze(
                messages: messages,
                accountEmail: accountEmail,
                registrationDates: registrationDates,
                attachmentsByMessageID: attachments
            )
        }
    ) {
        self.domainRegistration = domainRegistration
        self.semanticReviewer = semanticReviewer
        self.analysis = analysis
    }

    /// Thread ids are only unique within an account, so a verdict is shown
    /// only for the exact account and thread it was computed for.
    func verdict(for threadID: MailThread.ID, accountEmail: String?) -> MailShieldVerdict? {
        displayedThreadID == threadID && displayedAccountEmail == accountEmail ? verdict : nil
    }

    func analyze(
        threadID: MailThread.ID,
        messages: [MailMessage],
        accountEmail: String?,
        attachmentsByMessageID: [MailMessage.ID: [MessageAttachment]] = [:]
    ) async {
        let requestGeneration = UUID()
        generation = requestGeneration
        // A metadata revision re-analyses the open thread; keep its banner
        // until the new verdict so the body below does not shift twice.
        if displayedThreadID != threadID || displayedAccountEmail != accountEmail {
            verdict = nil
        }
        displayedThreadID = threadID
        displayedAccountEmail = accountEmail
        let analysis = analysis
        let lookup = UserDefaults.standard.bool(forKey: "shieldDomainLookups")
        let (initialVerdict, domains) = await Task.detached(priority: .userInitiated) {
            (
                analysis(messages, accountEmail, [:], attachmentsByMessageID),
                lookup ? MailShieldAnalyzer.registrationLookupDomains(
                    messages: messages,
                    accountEmail: accountEmail
                ) : []
            )
        }.value
        await publish(
            initialVerdict,
            messages: messages,
            requestGeneration: requestGeneration
        )

        guard generation == requestGeneration,
              displayedThreadID == threadID,
              displayedAccountEmail == accountEmail
        else { return }
        guard !Task.isCancelled, !domains.isEmpty, UserDefaults.standard.bool(forKey: "shieldDomainLookups") else { return }

        let provider = domainRegistration
        let registrations = await withTaskGroup(
            of: (String, Date?).self,
            returning: [String: Date].self
        ) { group in
            for domain in domains {
                group.addTask {
                    (domain, await provider.registrationDate(for: domain))
                }
            }
            var results: [String: Date] = [:]
            for await (domain, date) in group {
                if let date { results[domain] = date }
            }
            return results
        }

        guard !Task.isCancelled,
              generation == requestGeneration,
              displayedThreadID == threadID,
              displayedAccountEmail == accountEmail
        else { return }
        let enrichedVerdict = await Task.detached(priority: .userInitiated) {
            analysis(messages, accountEmail, registrations, attachmentsByMessageID)
        }.value
        await publish(
            enrichedVerdict,
            messages: messages,
            requestGeneration: requestGeneration
        )
    }

    private func publish(
        _ candidate: MailShieldVerdict?,
        messages: [MailMessage],
        requestGeneration: UUID
    ) async {
        guard !Task.isCancelled,
              generation == requestGeneration
        else { return }
        guard let candidate else {
            verdict = nil
            return
        }
        guard candidate.requiresSemanticConfirmation else {
            verdict = candidate
            return
        }

        if let cached = semanticReviews[candidate.messageID] {
            verdict = cached == .benignContext ? nil : candidate
            return
        }
        guard semanticReviewer.availability == .available,
              let request = MailShieldSemanticReviewRequest.make(
                  verdict: candidate,
                  messages: messages
              )
        else {
            verdict = candidate
            return
        }

        do {
            let review = try await semanticReviewer.review(request)
            guard !Task.isCancelled,
                  generation == requestGeneration
            else { return }
            semanticReviews[candidate.messageID] = review
            verdict = review == .benignContext ? nil : candidate
        } catch {
            guard generation == requestGeneration else { return }
            semanticReviews[candidate.messageID] = .uncertain
            ZenLog.sync.error(
                "on-device Shield review failed: \(String(describing: type(of: error)), privacy: .public)"
            )
            verdict = candidate
        }
    }
}
