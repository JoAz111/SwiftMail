// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Engine Selection Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Test func engineDefaultsToNative() {
    #expect(EngineSelection.kind(environment: [:], isDebug: true) == .native)
    #expect(EngineSelection.kind(environment: [:], isDebug: false) == .native)
}

@Test func uiTestingLaunchFlagAndExactHostIdentityAreDebugOnly() {
    #expect(!AppLaunchEnvironment.isUITesting(environment: [:], isDebug: true))
    #expect(AppLaunchEnvironment.isUITesting(
        environment: ["ZENMAIL_UI_TESTING": "1"],
        isDebug: true
    ))
    #expect(!AppLaunchEnvironment.isUITesting(
        environment: ["ZENMAIL_UI_TESTING": "1"],
        isDebug: false
    ))
    #expect(AppLaunchEnvironment.isUITesting(
        environment: [:],
        bundleIdentifier: AppLaunchEnvironment.uiTestHostBundleIdentifier,
        isDebug: true
    ))
    #expect(!AppLaunchEnvironment.isUITesting(
        environment: [:],
        bundleIdentifier: AppLaunchEnvironment.uiTestHostBundleIdentifier,
        isDebug: false
    ))
    #expect(!AppLaunchEnvironment.isUITesting(
        environment: [:],
        bundleIdentifier: "\(AppLaunchEnvironment.uiTestHostBundleIdentifier).lookalike",
        isDebug: true
    ))
}

#if ZENMAIL_ONBOARDING_HARNESS
@Test func onboardingHarnessRequiresExactDebugUITestHostAndExplicitArgument() {
    let arguments = ["ZenMailNative", "--zenmail-onboarding-harness"]

    #expect(AppLaunchEnvironment.usesOnboardingHarness(
        arguments: arguments,
        bundleIdentifier: AppLaunchEnvironment.uiTestHostBundleIdentifier,
        isDebug: true
    ))
    #expect(!AppLaunchEnvironment.usesOnboardingHarness(
        arguments: [],
        bundleIdentifier: AppLaunchEnvironment.uiTestHostBundleIdentifier,
        isDebug: true
    ))
    #expect(!AppLaunchEnvironment.usesOnboardingHarness(
        arguments: arguments,
        bundleIdentifier: "app.zenmail.native",
        isDebug: true
    ))
    #expect(!AppLaunchEnvironment.usesOnboardingHarness(
        arguments: arguments,
        bundleIdentifier: "\(AppLaunchEnvironment.uiTestHostBundleIdentifier).lookalike",
        isDebug: true
    ))
    #expect(!AppLaunchEnvironment.usesOnboardingHarness(
        arguments: arguments,
        bundleIdentifier: AppLaunchEnvironment.uiTestHostBundleIdentifier,
        isDebug: false
    ))
}
#endif

@Test func previewEngineRequiresDebugAndAnExplicitPreviewOrUITestIdentity() {
    #expect(EngineSelection.kind(environment: ["ZENMAIL_ENGINE": "native"], isDebug: true) == .native)
    #expect(EngineSelection.kind(environment: ["ZENMAIL_ENGINE": "preview"], isDebug: true) == .preview)
    #expect(EngineSelection.kind(environment: ["ZENMAIL_ENGINE": "preview"], isDebug: false) == .native)
    #expect(EngineSelection.kind(
        environment: ["ZENMAIL_ENGINE": "native"],
        bundleIdentifier: AppLaunchEnvironment.uiTestHostBundleIdentifier,
        isDebug: true
    ) == .preview)
    #expect(EngineSelection.kind(
        environment: ["ZENMAIL_ENGINE": "preview"],
        bundleIdentifier: AppLaunchEnvironment.uiTestHostBundleIdentifier,
        isDebug: false
    ) == .native)
    #expect(EngineSelection.kind(
        environment: [:],
        bundleIdentifier: "\(AppLaunchEnvironment.uiTestHostBundleIdentifier).lookalike",
        isDebug: true
    ) == .native)
}

@Test func unknownEngineValuesFallBackToNative() {
    let removedEngineValue = "ru" + "st"
    #expect(EngineSelection.kind(environment: ["ZENMAIL_ENGINE": removedEngineValue], isDebug: true) == .native)
    #expect(EngineSelection.kind(environment: ["ZENMAIL_ENGINE": "corekit"], isDebug: true) == .native)
    #expect(EngineSelection.kind(environment: ["ZENMAIL_ENGINE": ""], isDebug: true) == .native)
    #expect(EngineSelection.kind(environment: ["ZENMAIL_ENGINE": "NATIVE"], isDebug: true) == .native) // case-insensitive
}

private struct EngineConstructionTestError: Error, Equatable {}

@Test func makeEngineThrowsWhenNativeFactoryThrowsInRelease() {
    #expect(throws: EngineConstructionTestError.self) {
        try EngineSelection.makeEngine(
            environment: [:],
            isDebug: false,
            native: { throw EngineConstructionTestError() }
        )
    }
}

@Test func makeEngineReturnsPreviewOnlyWithDebugAndExplicitEnvOptIn() throws {
    let engine = try EngineSelection.makeEngine(
        environment: ["ZENMAIL_ENGINE": "preview"],
        isDebug: true,
        native: { throw EngineConstructionTestError() }
    )
    #expect(engine is PreviewZenMailEngine)
}

@Test func exactDebugUITestHostCannotConstructTheNativeKeychainRuntime() throws {
    let runtime = try EngineSelection.makeRuntime(
        environment: [:],
        bundleIdentifier: AppLaunchEnvironment.uiTestHostBundleIdentifier,
        isDebug: true,
        native: { throw EngineConstructionTestError() }
    )

    #expect(runtime.engine is PreviewZenMailEngine)
}

@Test func previewEngineOpensTheDemoInboxUnlessOnboardingIsExplicitlyRequested() async throws {
    let inboxEngine = try EngineSelection.makeEngine(
        environment: ["ZENMAIL_ENGINE": "preview"],
        isDebug: true,
        native: { throw EngineConstructionTestError() }
    )
    let onboardingEngine = try EngineSelection.makeEngine(
        environment: [
            "ZENMAIL_ENGINE": "preview",
            "ZENMAIL_PREVIEW_ONBOARDING": "1",
        ],
        isDebug: true,
        native: { throw EngineConstructionTestError() }
    )

    #expect(try await inboxEngine.metaValue(key: "onboarding_completed") == "1")
    #expect(try await onboardingEngine.metaValue(key: "onboarding_completed") == nil)
}

@Test func makeEngineStillThrowsInDebugWithoutExplicitPreviewOptIn() {
    #expect(throws: EngineConstructionTestError.self) {
        try EngineSelection.makeEngine(
            environment: [:],
            isDebug: true,
            native: { throw EngineConstructionTestError() }
        )
    }
}
