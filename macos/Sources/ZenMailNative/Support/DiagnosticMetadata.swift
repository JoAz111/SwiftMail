// SPDX-License-Identifier: MIT
//
// This file provides shared Diagnostic Metadata helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation

struct DiagnosticMetadata: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let generatedAt: Date
    let appVersion: String
    let appBuild: String
    let operatingSystemVersion: String
    let architecture: String
    let logEntryCount: Int
    let diagnosticFileNames: [String]
    let omittedDiagnosticFileCount: Int
}

protocol DiagnosticMetadataProviding: Sendable {
    func metadata(
        generatedAt: Date,
        logEntryCount: Int,
        diagnosticFileNames: [String],
        omittedDiagnosticFileCount: Int
    ) -> DiagnosticMetadata
}

struct DiagnosticMetadataProvider: DiagnosticMetadataProviding {
    private let appVersion: String
    private let appBuild: String
    private let operatingSystemVersion: String
    private let architecture: String

    init(
        appVersion: String?,
        appBuild: String?,
        operatingSystemVersion: String,
        architecture: String
    ) {
        self.appVersion = appVersion ?? "unknown"
        self.appBuild = appBuild ?? "unknown"
        self.operatingSystemVersion = operatingSystemVersion
        self.architecture = architecture
    }

    static func production(bundle: Bundle = .main) -> Self {
        Self(
            appVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            appBuild: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
            operatingSystemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: currentArchitecture
        )
    }

    func metadata(
        generatedAt: Date,
        logEntryCount: Int,
        diagnosticFileNames: [String],
        omittedDiagnosticFileCount: Int
    ) -> DiagnosticMetadata {
        DiagnosticMetadata(
            schemaVersion: 1,
            generatedAt: generatedAt,
            appVersion: appVersion,
            appBuild: appBuild,
            operatingSystemVersion: operatingSystemVersion,
            architecture: architecture,
            logEntryCount: logEntryCount,
            diagnosticFileNames: diagnosticFileNames.sorted(),
            omittedDiagnosticFileCount: omittedDiagnosticFileCount
        )
    }

    private static var currentArchitecture: String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "x86_64"
        #else
        "unknown"
        #endif
    }
}

enum DiagnosticMetadataEncoder {
    static func encode(_ metadata: DiagnosticMetadata) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .formatted(makeDateFormatter())
        return try encoder.encode(metadata)
    }

    private static func makeDateFormatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX"
        return formatter
    }
}
