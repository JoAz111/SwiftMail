// swift-tools-version: 6.2

// SPDX-License-Identifier: MIT
//
// Defines the native macOS Swift package, its executable target, resources,
// dependencies, and test target. Build configuration belongs here rather than
// in application source.

import PackageDescription
import Foundation

let onboardingHarnessEnabled =
    ProcessInfo.processInfo.environment["ZENMAIL_ENABLE_ONBOARDING_HARNESS"] == "1"
// Opt-in profiling support for optimized builds.
let benchEnabled =
    ProcessInfo.processInfo.environment["ZENMAIL_ENABLE_BENCH"] == "1"
let windowSample = ProcessInfo.processInfo.environment["ZENMAIL_BUILD_WINDOW_SAMPLE"] == "1"
// The offscreen runner has its own executable name and entry point. An
// ordinary packaged app never contains the harness or a launch switch for it.
let goldenBuild = ProcessInfo.processInfo.environment["ZENMAIL_ENABLE_GOLDENS"] == "1"
let clientTarget = goldenBuild ? "ZenMailGoldens" : "ZenMailNative"
let appSwiftSettings: [SwiftSetting] =
    (onboardingHarnessEnabled ? [.define("ZENMAIL_ONBOARDING_HARNESS")] : [])
    + (benchEnabled || windowSample ? [.define("ZENMAIL_BENCH")] : [])
    + (windowSample ? [.define("ZENMAIL_WINDOW_SAMPLE")] : [])
    + (goldenBuild ? [.define("ZENMAIL_GOLDENS"), .define("DEBUG")] : [])

let package = Package(
    name: "ZenMailNative",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: clientTarget, targets: [clientTarget])
    ],
    dependencies: [
        .package(url: "https://github.com/Infomaniak/swift-rich-html-editor", from: "3.0.0"),
        .package(url: "https://github.com/google/google-api-objectivec-client-for-rest.git", from: "3.5.0"),
        .package(url: "https://github.com/google/GTMAppAuth.git", from: "4.1.0"),
        .package(url: "https://github.com/openid/AppAuth-iOS.git", from: "1.7.0"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.15.1"),
    ],
    targets: [
        .executableTarget(
            name: clientTarget,
            dependencies: [
                .product(name: "InfomaniakRichHTMLEditor", package: "swift-rich-html-editor"),
                .product(name: "GoogleAPIClientForREST_Gmail", package: "google-api-objectivec-client-for-rest"),
                .product(name: "GTMAppAuth", package: "GTMAppAuth"),
                .product(name: "AppAuth", package: "AppAuth-iOS"),
                .product(name: "SwiftSoup", package: "SwiftSoup"),
            ],
            path: "Sources/ZenMailNative",
            resources: [.process("Resources")],
            swiftSettings: appSwiftSettings
        ),
        .testTarget(
            name: "ZenMailNativeTests",
            dependencies: [.target(name: clientTarget)],
            resources: [.copy("Fixtures")],
            swiftSettings: appSwiftSettings
        )
    ],
    // The polished UI was authored under Swift 5 semantics; keep the whole package
    // in Swift 5 language mode so it compiles unchanged on the 6.2 toolchain.
    swiftLanguageModes: [.v5]
)
