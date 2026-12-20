// SPDX-License-Identifier: MIT
//
// This file defines the observable Intelligence Store state coordinator. It translates user intent and engine events into cached or optimistic UI state so views can stay thin and interactions remain immediate.

import Foundation
import Observation

/// Main-actor projection for optional on-device intelligence UI. The store
/// owns only transient presentation state; inference and durable caching stay
/// behind `ZenMailEngine` with exact account and message scope.
@MainActor
@Observable
final class IntelligenceStore {
    private let engine: ZenMailEngine
    private var generation = UUID()

    private(set) var availability: MailIntelligenceAvailability
    private(set) var displayedMessageID: String?
    private(set) var summaryText: String?
    private(set) var isSummaryRequested = false
    private(set) var isSummarizing = false
    private(set) var errorMessage: String?

    init(engine: ZenMailEngine) {
        self.engine = engine
        availability = engine.mailIntelligenceAvailability()
    }

    /// Projects cached state synchronously so opening mail never waits for an
    /// inference task. Advancing the generation invalidates any older stream.
    func display(_ message: MailMessage?) {
        availability = engine.mailIntelligenceAvailability()
        generation = UUID()
        displayedMessageID = message?.id
        summaryText = message?.summaryText
        isSummaryRequested = false
        isSummarizing = false
        errorMessage = nil
    }

    func summarize(_ message: MailMessage, accountID: String) async {
        if displayedMessageID != message.id {
            display(message)
        }
        isSummaryRequested = true
        guard message.summaryText == nil else {
            summaryText = message.summaryText
            return
        }

        let requestGeneration = UUID()
        generation = requestGeneration
        isSummarizing = true
        errorMessage = nil
        defer {
            if generation == requestGeneration {
                isSummarizing = false
            }
        }

        do {
            for try await snapshot in engine.summarizeMessage(
                messageID: message.gmailMessageID ?? message.id,
                threadID: message.threadID,
                accountID: accountID
            ) {
                guard generation == requestGeneration,
                      displayedMessageID == message.id else { return }
                summaryText = snapshot
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == requestGeneration else { return }
            errorMessage = "Summary unavailable. Try again."
        }
    }
}
