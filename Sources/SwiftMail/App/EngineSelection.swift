// SPDX-License-Identifier: MIT
//
// This file selects the production or sample-data engine at process startup. It enforces
// the boundary that preview data is an explicit debug-only choice, never a failure fallback.

import Foundation

enum AppLaunchEnvironment {
    static let uiTestHostBundleIdentifier = "app.swiftmail.mac.uitesthost"

    static func isUITesting(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        isDebug: Bool = _isDebugAssertConfiguration()
    ) -> Bool {
        isDebug && (
            environment["SWIFTMAIL_UI_TESTING"] == "1"
                || bundleIdentifier == uiTestHostBundleIdentifier
        )
    }

    #if SWIFTMAIL_ONBOARDING_HARNESS
    /// Keeps the real onboarding surface isolated inside the disposable host.
    /// This entire entry point is omitted from ordinary application builds.
    static func usesOnboardingHarness(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        isDebug: Bool = _isDebugAssertConfiguration()
    ) -> Bool {
        #if DEBUG
        isDebug
            && bundleIdentifier == uiTestHostBundleIdentifier
            && arguments.contains("--swiftmail-onboarding-harness")
        #else
        false
        #endif
    }
    #endif
}

/// Which mail engine backs the app.
enum EngineKind: String, Equatable {
    case native, preview
}

struct SwiftMailRuntime: Sendable {
    let engine: any SwiftMailEngine
    /// Transport-neutral surface suitable for JSON/agent callers.
    let executor: any MailOperationExecuting
    /// Direct-user UI facade. Its destructive method fixes actor and operation.
    let uiOperations: any MailOperationUIOperating
}

enum EngineSelection {
    static func kind(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        isDebug: Bool = _isDebugAssertConfiguration()
    ) -> EngineKind {
        #if DEBUG
        guard isDebug else { return .native }
        if AppLaunchEnvironment.isUITesting(
            environment: environment,
            bundleIdentifier: bundleIdentifier,
            isDebug: isDebug
        ) {
            return .preview
        }
        guard
              let raw = environment["SWIFTMAIL_ENGINE"],
              let kind = EngineKind(rawValue: raw.lowercased())
        else { return .native }
        return kind
        #else
        return .native
        #endif
    }

    /// Builds the selected engine. Preview is returned only for an explicit
    /// debug-only preview selection or the exact debug UI-test host identity;
    /// every other configuration constructs the native engine and propagates
    /// construction failure rather than silently falling back to demo data.
    static func makeEngine(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        isDebug: Bool = _isDebugAssertConfiguration(),
        native: () throws -> SwiftMailEngine = { try NativeSwiftMailEngine() }
    ) throws -> SwiftMailEngine {
        #if DEBUG
        if kind(
            environment: environment,
            bundleIdentifier: bundleIdentifier,
            isDebug: isDebug
        ) == .preview {
            return PreviewSwiftMailEngine(
                onboardingCompleted: previewOnboardingCompleted(
                    environment: environment,
                    isDebug: isDebug
                )
            )
        }
        #endif
        return try native()
    }

    static func makeRuntime(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        isDebug: Bool = _isDebugAssertConfiguration(),
        native: () throws -> SwiftMailRuntime = { try makeNativeRuntime() }
    ) throws -> SwiftMailRuntime {
        #if DEBUG
        if kind(
            environment: environment,
            bundleIdentifier: bundleIdentifier,
            isDebug: isDebug
        ) == .preview {
            let previewState = PreviewMailState()
            let executor = PreviewMailOperationExecutor(state: previewState)
            let previewEngine = PreviewSwiftMailEngine(
                onboardingCompleted: previewOnboardingCompleted(
                    environment: environment,
                    isDebug: isDebug
                ),
                state: previewState
            )
            let operations = MailOperationUIRuntimeExecutor(
                executor: executor,
                approvalStore: RequestScopedMailOperationApprovalStore()
            )
            return SwiftMailRuntime(
                engine: previewEngine,
                executor: executor,
                uiOperations: operations
            )
        }
        #endif
        return try native()
    }

    #if DEBUG
    /// Screenshot previews should open on the populated mailbox. UI work can
    /// opt back into the first-run flow without touching real app state.
    private static func previewOnboardingCompleted(
        environment: [String: String],
        isDebug: Bool
    ) -> Bool {
        isDebug && environment["SWIFTMAIL_PREVIEW_ONBOARDING"] != "1"
    }
    #endif

    private static func makeNativeRuntime() throws -> SwiftMailRuntime {
        #if SWIFTMAIL_WINDOW_SAMPLE
        // A separate binary with a private container. No fallback to a live
        // store or credentials if the bundle or the seed is missing.
        guard Bundle.main.bundleIdentifier == "app.swiftmail.mac.measure",
              let resources = Bundle.main.resourceURL,
              let build = Bundle.main.object(forInfoDictionaryKey: "SwiftMailSampleSeed") as? String,
              UUID(uuidString: build) != nil else { throw CocoaError(.fileReadCorruptFile) }
        let files = FileManager.default
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent("WindowSample-\(build)", isDirectory: true)
        if !files.fileExists(atPath: folder.path) {
            let staging = support.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try files.copyItem(at: resources.appendingPathComponent("WindowSeed"), to: staging)
            try files.moveItem(at: staging, to: folder)
        }
        let persistence = try MailPersistenceController(storeURL: folder.appendingPathComponent("window.sqlite"))
        guard try persistence.metaValue(accountID: "", key: "window_sample_version") == "1" else {
            throw CocoaError(.fileReadCorruptFile)
        }
        #else
        let persistence = try MailPersistenceController()
        #endif
        return makeNativeRuntime(persistence: persistence)
    }

    static func makeNativeRuntime(
        persistence: MailPersistenceController,
        onPersistenceUsed: (ObjectIdentifier) -> Void = { _ in }
    ) -> SwiftMailRuntime {
        onPersistenceUsed(ObjectIdentifier(persistence))
        let accountLifecycle = AccountLifecycleBarrier()
        let userApprovals = RequestScopedMailOperationApprovalStore()
        #if SWIFTMAIL_WINDOW_SAMPLE
        let sample = SampleTransport(folder: FileManager.default.temporaryDirectory, interrupt: false, windowSample: true)
        let engine = NativeSwiftMailEngine(
            persistence: persistence,
            tokenStore: OAuthTokenStore(accessService: "window-sample-access", refreshService: "window-sample-refresh",
                                        idService: "window-sample-id"),
            gmailServiceFactory: { _ in sample },
            removeStoredTokens: { _ in },
            accountLifecycle: accountLifecycle
        )
        let auditHasher = HMACMailOperationAuditHasher(keyData: Data(UUID().uuidString.utf8))
        #else
        let tokenStore = OAuthTokenStore()
        let oauthClient = NativeOAuthClient(
            tokenStore: tokenStore,
            accountLifecycle: accountLifecycle
        )
        let engine = NativeSwiftMailEngine(
            persistence: persistence,
            tokenStore: tokenStore,
            oauthClient: oauthClient,
            gmailIdle: GmailIdle(bearer: { account, force in
                try await oauthClient.idleBearer(email: account.email, forceRefresh: force)
            }),
            gmailServiceFactory: { account in
                GmailService(
                    account: account,
                    tokenStore: tokenStore,
                    tokenRefresher: { email in
                        try await oauthClient.refreshAccessToken(email: email)
                    }
                )
            },
            accountLifecycle: accountLifecycle
        )
        let keyProvider = MailOperationAuditKeyProvider(
            hasExistingRecords: { try persistence.hasAnyMailOperationRecord() }
        )
        let auditHasher = KeychainMailOperationAuditHasher(provider: keyProvider)
        #endif
        let executor = MailOperationExecutor(
            engine: engine,
            persistence: persistence,
            approvalStore: userApprovals,
            auditHasher: auditHasher,
            accountLifecycle: accountLifecycle
        )
        let operations = MailOperationUIRuntimeExecutor(
            executor: executor,
            approvalStore: userApprovals
        )
        return SwiftMailRuntime(
            engine: engine,
            executor: executor,
            uiOperations: operations
        )
    }
}
