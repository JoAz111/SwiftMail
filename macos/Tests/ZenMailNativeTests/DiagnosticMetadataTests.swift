// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Diagnostic Metadata Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Diagnostic metadata")
struct DiagnosticMetadataTests {
    @Test func providerUsesFallbacksAndSortsDiagnosticBasenames() throws {
        let provider = DiagnosticMetadataProvider(
            appVersion: nil,
            appBuild: nil,
            operatingSystemVersion: "macOS 26.0",
            architecture: "arm64"
        )
        let generatedAt = try #require(ISO8601DateFormatter().date(from: "2026-07-10T12:34:56Z"))

        let metadata = provider.metadata(
            generatedAt: generatedAt,
            logEntryCount: 3,
            diagnosticFileNames: ["z.json", "a.json"],
            omittedDiagnosticFileCount: 2
        )

        #expect(metadata == DiagnosticMetadata(
            schemaVersion: 1,
            generatedAt: generatedAt,
            appVersion: "unknown",
            appBuild: "unknown",
            operatingSystemVersion: "macOS 26.0",
            architecture: "arm64",
            logEntryCount: 3,
            diagnosticFileNames: ["a.json", "z.json"],
            omittedDiagnosticFileCount: 2
        ))
    }

    @Test func productionProviderReportsBundleAndPlatformValues() {
        let provider = DiagnosticMetadataProvider.production()
        let metadata = provider.metadata(
            generatedAt: .distantPast,
            logEntryCount: 0,
            diagnosticFileNames: [],
            omittedDiagnosticFileCount: 0
        )

        #expect(!metadata.appVersion.isEmpty)
        #expect(!metadata.appBuild.isEmpty)
        #expect(!metadata.operatingSystemVersion.isEmpty)
        #expect(["arm64", "x86_64", "unknown"].contains(metadata.architecture))
    }

    @Test func encoderProducesSortedKeysAndExactUTCDateBytes() throws {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        let date = try #require(formatter.date(from: "2026-07-10T12:34:56.789Z"))
        let metadata = DiagnosticMetadata(
            schemaVersion: 1,
            generatedAt: date,
            appVersion: "1.2.3",
            appBuild: "42",
            operatingSystemVersion: "macOS 26.0",
            architecture: "arm64",
            logEntryCount: 2,
            diagnosticFileNames: ["a.json"],
            omittedDiagnosticFileCount: 1
        )

        let bytes = try DiagnosticMetadataEncoder.encode(metadata)
        let text = try #require(String(data: bytes, encoding: .utf8))

        #expect(text == #"{"appBuild":"42","appVersion":"1.2.3","architecture":"arm64","diagnosticFileNames":["a.json"],"generatedAt":"2026-07-10T12:34:56.789Z","logEntryCount":2,"omittedDiagnosticFileCount":1,"operatingSystemVersion":"macOS 26.0","schemaVersion":1}"#)
    }
}
