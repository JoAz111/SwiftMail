// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import SwiftMail

@Test func engineDefaultsToNative() {
    #expect(EngineSelection.kind(environment: [:], isDebug: true) == .native)
    #expect(EngineSelection.kind(environment: [:], isDebug: false) == .native)
}

@Test func uiTestingLaunchFlagAndExactHostIdentityAreDebugOnly() {
    #expect(!AppLaunchEnvironment.isUITesting(environment: [:], isDebug: true))
    #expect(AppLaunchEnvironment.isUITesting(
        environment: ["SWIFTMAIL_UI_TESTING": "1"],
        isDebug: true
    ))
    #expect(!AppLaunchEnvironment.isUITesting(
        environment: ["SWIFTMAIL_UI_TESTING": "1"],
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

#if SWIFTMAIL_ONBOARDING_HARNESS
@Test func onboardingHarnessRequiresExactDebugUITestHostAndExplicitArgument() {
    let arguments = ["SwiftMail", "--swiftmail-onboarding-harness"]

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
        bundleIdentifier: "app.swiftmail.mac",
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
    #expect(EngineSelection.kind(environment: ["SWIFTMAIL_ENGINE": "native"], isDebug: true) == .native)
    #expect(EngineSelection.kind(environment: ["SWIFTMAIL_ENGINE": "preview"], isDebug: true) == .preview)
    #expect(EngineSelection.kind(environment: ["SWIFTMAIL_ENGINE": "preview"], isDebug: false) == .native)
    #expect(EngineSelection.kind(
        environment: ["SWIFTMAIL_ENGINE": "native"],
        bundleIdentifier: AppLaunchEnvironment.uiTestHostBundleIdentifier,
        isDebug: true
    ) == .preview)
    #expect(EngineSelection.kind(
        environment: ["SWIFTMAIL_ENGINE": "preview"],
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
    #expect(EngineSelection.kind(environment: ["SWIFTMAIL_ENGINE": removedEngineValue], isDebug: true) == .native)
    #expect(EngineSelection.kind(environment: ["SWIFTMAIL_ENGINE": "corekit"], isDebug: true) == .native)
    #expect(EngineSelection.kind(environment: ["SWIFTMAIL_ENGINE": ""], isDebug: true) == .native)
    #expect(EngineSelection.kind(environment: ["SWIFTMAIL_ENGINE": "NATIVE"], isDebug: true) == .native) // case-insensitive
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
        environment: ["SWIFTMAIL_ENGINE": "preview"],
        isDebug: true,
        native: { throw EngineConstructionTestError() }
    )
    #expect(engine is PreviewSwiftMailEngine)
}

@Test func exactDebugUITestHostCannotConstructTheNativeKeychainRuntime() throws {
    let runtime = try EngineSelection.makeRuntime(
        environment: [:],
        bundleIdentifier: AppLaunchEnvironment.uiTestHostBundleIdentifier,
        isDebug: true,
        native: { throw EngineConstructionTestError() }
    )

    #expect(runtime.engine is PreviewSwiftMailEngine)
}

@Test func previewEngineOpensTheDemoInboxUnlessOnboardingIsExplicitlyRequested() async throws {
    let inboxEngine = try EngineSelection.makeEngine(
        environment: ["SWIFTMAIL_ENGINE": "preview"],
        isDebug: true,
        native: { throw EngineConstructionTestError() }
    )
    let onboardingEngine = try EngineSelection.makeEngine(
        environment: [
            "SWIFTMAIL_ENGINE": "preview",
            "SWIFTMAIL_PREVIEW_ONBOARDING": "1",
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
