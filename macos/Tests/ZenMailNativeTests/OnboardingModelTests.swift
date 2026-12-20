// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Onboarding Model Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Testing
@testable import ZenMailNative

@MainActor @Test func advanceWalksAllStepsAndStopsAtTheEnd() {
    let model = OnboardingModel()
    #expect(model.isFirstStep)
    var advances = 0
    while model.advance() { advances += 1 }
    #expect(advances == model.steps.count - 1)
    #expect(model.isLastStep)
    #expect(model.advance() == false)   // idempotent at the end
}

@MainActor @Test func goBackStopsAtTheFirstStep() {
    let model = OnboardingModel()
    _ = model.advance()
    model.goBack()
    #expect(model.isFirstStep)
    model.goBack()
    #expect(model.isFirstStep)          // no underflow
}

@MainActor @Test func firstOptionIsSelectedByDefaultOnEveryQuestionStep() {
    let model = OnboardingModel()
    for step in model.steps where !step.options.isEmpty {
        #expect(model.selectedOptionID(for: step) == step.options[0].id)
    }
}

@MainActor @Test func selectRejectsOptionsFromOtherSteps() {
    let model = OnboardingModel()
    _ = model.advance()                 // goal step
    model.select(optionID: "zen")  // belongs to the workflow step
    #expect(model.selectedOptionID(for: model.currentStep) == model.currentStep.options[0].id)
}

@MainActor @Test func arrowKeySelectionCyclesWithinTheCurrentStep() {
    let model = OnboardingModel()
    _ = model.advance()                 // goal step (3 options)
    model.selectNextOption()
    #expect(model.selectedOptionID(for: model.currentStep) == model.currentStep.options[1].id)
    model.selectPreviousOption()
    #expect(model.selectedOptionID(for: model.currentStep) == model.currentStep.options[0].id)
    model.selectPreviousOption()        // clamps at the top, no wrap
    #expect(model.selectedOptionID(for: model.currentStep) == model.currentStep.options[0].id)
}

@MainActor @Test func choicePayloadUsesStableMetaKeys() {
    let model = OnboardingModel()
    _ = model.advance()                 // goal
    model.select(optionID: "protect")
    _ = model.advance()                 // workflow
    model.select(optionID: "zen")
    _ = model.advance()                 // optional AI
    model.select(optionID: "1")
    #expect(model.choicePayload == [
        "ai_classification_enabled": "1",
        "ai_summaries_enabled": "1",
        "onboarding_goal": "protect",
        "onboarding_workflow": "zen",
        "split_inbox_mode": "ai",
    ])
}

@MainActor @Test func choicePayloadFallsBackToDefaultsWhenUntouched() {
    let model = OnboardingModel()
    #expect(model.choicePayload == [
        "ai_classification_enabled": "0",
        "ai_summaries_enabled": "0",
        "onboarding_goal": "speed",
        "onboarding_workflow": "keyboard",
        "split_inbox_mode": "gmail",
    ])
}
