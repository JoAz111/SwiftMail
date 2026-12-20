// SPDX-License-Identifier: MIT

// Defines first-run questionnaire content and owns deterministic step/selection state for
// SwiftUI. Persistence and tutorial execution remain in `SettingsStore` and `ContentView`;
// this model performs no engine or network work.

import Foundation
import Observation

/// One selectable option on an onboarding step.
struct OnboardingOption: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
}

/// One step of the first-run questionnaire.
struct OnboardingStep: Identifiable, Equatable {
    let id: String
    let kicker: String
    let title: String
    let subtitle: String
    let options: [OnboardingOption]
    let primaryAction: String
    /// Meta key the selected option is persisted under; nil for steps
    /// without a single persisted choice.
    let metaKey: String?
}

/// Drives the first-run questionnaire: step progression, option selection,
/// arrow-key navigation, and the choice payload persisted on completion.
@Observable
@MainActor
final class OnboardingModel {
    private(set) var stepIndex = 0
    /// step id → selected option id. Empty until the user picks; readers go
    /// through selectedOptionID(for:) which defaults to the first option.
    private(set) var choices: [String: String] = [:]

    let steps: [OnboardingStep] = [
        OnboardingStep(
            id: "welcome",
            kicker: "SwiftMail setup",
            title: "Set up SwiftMail around the way you work.",
            subtitle: "Three quick choices tune your first run. Then practice the keyboard flow with sample mail before opening your inbox.",
            options: [],
            primaryAction: "Get started",
            metaKey: nil
        ),
        OnboardingStep(
            id: "goal",
            kicker: "First, choose a goal",
            title: "What should SwiftMail optimize for?",
            subtitle: "Pick a starting point. You can change this later.",
            options: [
                OnboardingOption(id: "speed", title: "Move through email faster", detail: "Keyboard-first triage, archive, snooze, reply."),
                OnboardingOption(id: "protect", title: "Protect my focus", detail: "Start with a calmer, more intentional inbox."),
                OnboardingOption(id: "clear", title: "Clear old email", detail: "Start from trusted mail and work toward inbox zero."),
            ],
            primaryAction: "Continue",
            metaKey: "onboarding_goal"
        ),
        OnboardingStep(
            id: "workflow",
            kicker: "Workflow",
            title: "How do you want to work?",
            subtitle: "Pick the default rhythm for your first session. You can mix all three.",
            options: [
                OnboardingOption(id: "keyboard", title: "Keyboard first", detail: "Use J/K, E, H, R, C, and ⌘K as the main path."),
                OnboardingOption(id: "zen", title: "One message at a time", detail: "Use Zen Mode for focused triage sessions."),
                OnboardingOption(id: "mouse", title: "Point and click", detail: "Keep controls visible while shortcuts become familiar."),
            ],
            primaryAction: "Continue",
            metaKey: "onboarding_workflow"
        ),
        OnboardingStep(
            id: "ai",
            kicker: "Optional smart features",
            title: "Would you like SwiftMail to organize and summarize your mail?",
            subtitle: "SwiftMail can categorize your inbox and create thread summaries on this Mac. You can change either feature anytime in Settings.",
            options: [
                OnboardingOption(id: "0", title: "No — keep smart features off", detail: "Use Gmail’s categories and read messages without AI summaries."),
                OnboardingOption(id: "1", title: "Yes — organize and summarize", detail: "Categorize your inbox and create concise thread summaries on this Mac."),
            ],
            primaryAction: "Continue",
            metaKey: nil
        ),
        OnboardingStep(
            id: "ready",
            kicker: "Practice inbox",
            title: "Learn SwiftMail in two minutes.",
            subtitle: "Next up is a practice inbox with fake email — archive, snooze, reply, and send without touching your real mail.",
            options: [],
            primaryAction: "Start the tutorial",
            metaKey: nil
        ),
    ]

    var currentStep: OnboardingStep { steps[stepIndex] }
    var isFirstStep: Bool { stepIndex == 0 }
    var isLastStep: Bool { stepIndex == steps.count - 1 }
    var progress: Double { Double(stepIndex + 1) / Double(steps.count) }

    func selectedOptionID(for step: OnboardingStep) -> String? {
        guard !step.options.isEmpty else { return nil }
        return choices[step.id] ?? step.options.first?.id
    }

    func select(optionID: String) {
        guard currentStep.options.contains(where: { $0.id == optionID }) else { return }
        choices[currentStep.id] = optionID
    }

    func selectNextOption() { moveSelection(by: 1) }
    func selectPreviousOption() { moveSelection(by: -1) }

    private func moveSelection(by delta: Int) {
        let options = currentStep.options
        guard !options.isEmpty else { return }
        let currentID = selectedOptionID(for: currentStep)
        let index = options.firstIndex { $0.id == currentID } ?? 0
        let next = min(max(index + delta, 0), options.count - 1)
        choices[currentStep.id] = options[next].id
    }

    /// Moves to the next step. Returns false when already on the last step
    /// (the caller finishes onboarding instead).
    @discardableResult
    func advance() -> Bool {
        guard stepIndex < steps.count - 1 else { return false }
        stepIndex += 1
        return true
    }

    func goBack() {
        guard stepIndex > 0 else { return }
        stepIndex -= 1
    }

    /// Meta key/value pairs persisted when onboarding completes. Untouched
    /// questions fall back to their first (default) option.
    var choicePayload: [String: String] {
        var payload: [String: String] = [:]
        for step in steps {
            guard let selected = selectedOptionID(for: step) else { continue }
            if step.id == "ai" {
                payload["ai_classification_enabled"] = selected
                payload["ai_summaries_enabled"] = selected
                payload["split_inbox_mode"] = selected == "1"
                    ? SplitInboxMode.ai.rawValue
                    : SplitInboxMode.gmail.rawValue
                continue
            }
            guard let metaKey = step.metaKey else { continue }
            payload[metaKey] = selected
        }
        return payload
    }
}
