// swift-tools-version: 6.2

// SPDX-License-Identifier: MIT
//
// Defines the native macOS Swift package, its executable target, resources,
// dependencies, and test target. Build configuration belongs here rather than
// in application source.

import PackageDescription
import Foundation

// Opt-in profiling support for optimized builds.
let benchEnabled =
    ProcessInfo.processInfo.environment["SWIFTMAIL_ENABLE_BENCH"] == "1"
let windowSample = ProcessInfo.processInfo.environment["SWIFTMAIL_BUILD_WINDOW_SAMPLE"] == "1"
// The offscreen runner has its own executable name and entry point. An
// ordinary packaged app never contains the harness or a launch switch for it.
let goldenBuild = ProcessInfo.processInfo.environment["SWIFTMAIL_ENABLE_GOLDENS"] == "1"
let clientTarget = goldenBuild ? "SwiftMailGoldens" : "SwiftMail"
let appSwiftSettings: [SwiftSetting] =
    (benchEnabled || windowSample ? [.define("SWIFTMAIL_BENCH")] : [])
    + (windowSample ? [.define("SWIFTMAIL_WINDOW_SAMPLE")] : [])
    + (goldenBuild ? [.define("SWIFTMAIL_GOLDENS"), .define("DEBUG")] : [])

let package = Package(
    name: "SwiftMail",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: clientTarget, targets: [clientTarget])
    ],
    traits: ["SwiftMailUpdates"],
    dependencies: [
        .package(url: "https://github.com/Infomaniak/swift-rich-html-editor", from: "3.0.0"),
        .package(url: "https://github.com/google/google-api-objectivec-client-for-rest.git", from: "3.5.0"),
        .package(url: "https://github.com/google/GTMAppAuth.git", from: "4.1.0"),
        .package(url: "https://github.com/openid/AppAuth-iOS.git", from: "1.7.0"),
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.15.1"),
    ],
    targets: [
        .target(name: "MailFormats"),
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.11.0/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "f5328479d1cc4474e22ee872b4bba05f1db736490aedf9edfa50cf07f98a6c15"
        ),
        .executableTarget(
            name: clientTarget,
            dependencies: [
                "MailFormats",
                .product(name: "InfomaniakRichHTMLEditor", package: "swift-rich-html-editor"),
                .product(name: "GoogleAPIClientForREST_Gmail", package: "google-api-objectivec-client-for-rest"),
                .product(name: "GTMAppAuth", package: "GTMAppAuth"),
                .product(name: "AppAuth", package: "AppAuth-iOS"),
                .product(name: "SwiftSoup", package: "SwiftSoup"),
                .target(name: "Sparkle", condition: .when(traits: ["SwiftMailUpdates"])),
            ],
            path: "Sources/SwiftMail",
            exclude: goldenBuild ? [] : ["Preview/Scenarios"],
            resources: [.process("Resources")],
            swiftSettings: appSwiftSettings,
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"],
                             .when(traits: ["SwiftMailUpdates"]))
            ]
        ),
        .testTarget(
            name: "SwiftMailTests",
            dependencies: [.target(name: clientTarget), "MailFormats"],
            resources: [.copy("Fixtures")],
            swiftSettings: appSwiftSettings
        )
    ],
    // The polished UI was authored under Swift 5 semantics; keep the whole package
    // in Swift 5 language mode so it compiles unchanged on the 6.2 toolchain.
    swiftLanguageModes: [.v5]
)
