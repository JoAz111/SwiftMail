// SPDX-License-Identifier: MIT
//
// This file defines the Diagnostics Environment service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import Foundation

enum DiagnosticsEnvironmentError: Error, Equatable {
    case applicationSupportUnavailable
}

/// Process-lifetime composition root for diagnostics services.
///
/// Later bundle-export and sharing layers extend this environment so every
/// diagnostics feature observes the same durable repository.
final class DiagnosticsEnvironment: @unchecked Sendable {
    static let shared: Result<DiagnosticsEnvironment, DiagnosticsEnvironmentError> = make(
        applicationSupportURL: FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
    )

    let repository: DiagnosticPayloadRepository
    let collector: MetricKitCollector
    let exporter: any DiagnosticsExporting

    static func make(
        applicationSupportURL: URL?,
        exporterFactory: @escaping @Sendable (
            _ repository: DiagnosticPayloadRepository,
            _ diagnosticsRoot: URL
        ) -> any DiagnosticsExporting = { repository, diagnosticsRoot in
            makeProductionExporter(repository: repository, rootURL: diagnosticsRoot)
        }
    ) -> Result<DiagnosticsEnvironment, DiagnosticsEnvironmentError> {
        guard let applicationSupportURL else {
            return .failure(.applicationSupportUnavailable)
        }
        let rootURL = applicationSupportURL.appending(path: "ZenMail/Diagnostics")
        let repository = DiagnosticPayloadRepository(rootURL: rootURL)
        let collector = MetricKitCollector(
            source: MetricKitPayloadSource(),
            repository: repository
        )
        let exporter = exporterFactory(repository, rootURL)
        return .success(DiagnosticsEnvironment(
            repository: repository,
            collector: collector,
            exporter: exporter
        ))
    }

    private static func makeProductionExporter(
        repository: DiagnosticPayloadRepository,
        rootURL: URL
    ) -> any DiagnosticsExporting {
        DiagnosticBundleExporter(
            clock: { Date() },
            uniqueIdentifier: { UUID() },
            payloadReader: repository,
            logReader: CurrentProcessDiagnosticLogReader(),
            metadataProvider: DiagnosticMetadataProvider.production(),
            archiveWriter: AppleArchiveDiagnosticWriter(),
            stagingRoot: rootURL.appending(path: "Staging"),
            exportsRoot: rootURL.appending(path: "Exports")
        )
    }

    private init(
        repository: DiagnosticPayloadRepository,
        collector: MetricKitCollector,
        exporter: any DiagnosticsExporting
    ) {
        self.repository = repository
        self.collector = collector
        self.exporter = exporter
    }
}
