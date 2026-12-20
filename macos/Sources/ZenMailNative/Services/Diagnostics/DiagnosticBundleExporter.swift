// SPDX-License-Identifier: MIT

import Foundation

protocol DiagnosticsExporting: Sendable {
    func exportDiagnostics() async throws -> URL
}

protocol DiagnosticLogReading: Sendable {
    func entries(since startDate: Date) throws -> [String]
}

protocol DiagnosticArchiveWriting: Sendable {
    /// On success the destination is fully closed, atomically published,
    /// permissioned 0600, and excluded from backup. On failure no completed
    /// destination is published.
    func writeArchive(from directory: URL, to destination: URL) throws
}

enum DiagnosticBundleExportError: Error, Sendable, Equatable, LocalizedError {
    case preparationFailed
    case logReadFailed
    case snapshotFailed
    case stagingFailed
    case archiveFailed
    case rotationFailed

    var errorDescription: String? {
        switch self {
        case .preparationFailed: "Diagnostics export could not be prepared."
        case .logReadFailed: "Diagnostic logs could not be read."
        case .snapshotFailed: "Stored diagnostics could not be prepared."
        case .stagingFailed: "Diagnostics export files could not be prepared."
        case .archiveFailed: "The diagnostics archive could not be created."
        case .rotationFailed: "The diagnostics archive was created, but older exports could not be removed."
        }
    }
}

actor DiagnosticBundleExporter: DiagnosticsExporting {
    private struct ExportFlight: Sendable {
        let token: UInt64
        let task: Task<URL, Error>
    }

    private let clock: @Sendable () -> Date
    private let uniqueIdentifier: @Sendable () -> UUID
    private let payloadReader: any DiagnosticPayloadReading
    private let logReader: any DiagnosticLogReading
    private let metadataProvider: any DiagnosticMetadataProviding
    private let archiveWriter: any DiagnosticArchiveWriting
    private let stagingRoot: URL
    private let exportsRoot: URL
    private let fileManager: FileManager
    private var nextFlightToken: UInt64 = 0
    private var inFlight: ExportFlight?

    init(
        clock: @escaping @Sendable () -> Date,
        uniqueIdentifier: @escaping @Sendable () -> UUID,
        payloadReader: any DiagnosticPayloadReading,
        logReader: any DiagnosticLogReading,
        metadataProvider: any DiagnosticMetadataProviding,
        archiveWriter: any DiagnosticArchiveWriting,
        stagingRoot: URL,
        exportsRoot: URL,
        fileManager: FileManager = .default
    ) {
        self.clock = clock
        self.uniqueIdentifier = uniqueIdentifier
        self.payloadReader = payloadReader
        self.logReader = logReader
        self.metadataProvider = metadataProvider
        self.archiveWriter = archiveWriter
        self.stagingRoot = stagingRoot
        self.exportsRoot = exportsRoot
        self.fileManager = fileManager
    }

    func exportDiagnostics() async throws -> URL {
        let flight: ExportFlight
        if let existing = inFlight {
            flight = existing
        } else {
            nextFlightToken &+= 1
            let created = ExportFlight(
                token: nextFlightToken,
                task: Task { try await self.performExport() }
            )
            inFlight = created
            flight = created
        }

        do {
            let result = try await flight.task.value
            clearFlight(ifMatching: flight.token)
            return result
        } catch {
            clearFlight(ifMatching: flight.token)
            throw error
        }
    }

    private func clearFlight(ifMatching token: UInt64) {
        guard inFlight?.token == token else { return }
        inFlight = nil
    }

    private func performExport() async throws -> URL {
        let generatedAt = clock()
        let exportID = uniqueIdentifier()
        do {
            try prepareSecureDirectory(stagingRoot)
            try prepareSecureDirectory(exportsRoot)
        } catch {
            throw DiagnosticBundleExportError.preparationFailed
        }

        let stagingDirectory = stagingRoot.appending(path: "diagnostics-staging-\(exportID.uuidString)", directoryHint: .isDirectory)
        defer { try? fileManager.removeItem(at: stagingDirectory) }
        do {
            try prepareSecureDirectory(stagingDirectory)
        } catch {
            throw DiagnosticBundleExportError.preparationFailed
        }

        let logCount = try stageLogs(in: stagingDirectory, generatedAt: generatedAt)
        let (approvedNames, omittedCount) = try await stageDiagnostics(in: stagingDirectory)
        let metadata = metadataProvider.metadata(
            generatedAt: generatedAt,
            logEntryCount: logCount,
            diagnosticFileNames: approvedNames.map { URL(fileURLWithPath: $0).lastPathComponent },
            omittedDiagnosticFileCount: omittedCount
        )
        let manifestURL = stagingDirectory.appending(path: "manifest.json")
        do {
            try DiagnosticMetadataEncoder.encode(metadata).write(to: manifestURL, options: .atomic)
            try secureFile(manifestURL)
        } catch {
            throw DiagnosticBundleExportError.stagingFailed
        }

        let destination = exportsRoot.appending(path: archiveName(date: generatedAt, identifier: exportID))
        do {
            try archiveWriter.writeArchive(from: stagingDirectory, to: destination)
        } catch {
            throw DiagnosticBundleExportError.archiveFailed
        }
        do {
            try removePriorOwnedArchives(preserving: destination)
        } catch {
            throw DiagnosticBundleExportError.rotationFailed
        }
        return destination
    }

    private func prepareSecureDirectory(_ directory: URL) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o700))],
            ofItemAtPath: directory.path
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDirectory = directory
        try mutableDirectory.setResourceValues(values)
    }

    private func secureFile(_ file: URL) throws {
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: file.path
        )
    }

    private func validatedSnapshotURL(_ candidate: URL, inside directory: URL) throws -> URL {
        let standardizedDirectory = directory.standardizedFileURL
        let standardizedCandidate = candidate.standardizedFileURL
        guard standardizedCandidate.deletingLastPathComponent().path == standardizedDirectory.path else {
            throw DiagnosticBundleExportError.snapshotFailed
        }

        let attributes = try fileManager.attributesOfItem(atPath: standardizedCandidate.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw DiagnosticBundleExportError.snapshotFailed
        }

        let resolvedDirectory = standardizedDirectory.resolvingSymlinksInPath()
        let resolvedCandidate = standardizedCandidate.resolvingSymlinksInPath()
        guard resolvedCandidate.deletingLastPathComponent().path == resolvedDirectory.path,
              resolvedCandidate.lastPathComponent == standardizedCandidate.lastPathComponent
        else {
            throw DiagnosticBundleExportError.snapshotFailed
        }
        return standardizedCandidate
    }

    private func archiveName(date: Date, identifier: UUID) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS'Z'"
        return "diagnostics-\(formatter.string(from: date))-\(identifier.uuidString).aar"
    }

    private func removePriorOwnedArchives(preserving current: URL) throws {
        let expression = try NSRegularExpression(
            pattern: #"^diagnostics-\d{8}T\d{6}\.\d{3}Z-[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\.aar$"#
        )
        let files = try fileManager.contentsOfDirectory(at: exportsRoot, includingPropertiesForKeys: nil)
        for file in files where file.standardizedFileURL.path != current.standardizedFileURL.path {
            let name = file.lastPathComponent
            let range = NSRange(name.startIndex..<name.endIndex, in: name)
            if expression.firstMatch(in: name, range: range)?.range == range {
                let attributes = try fileManager.attributesOfItem(atPath: file.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
                try fileManager.removeItem(at: file)
            }
        }
    }

    private func stageLogs(in stagingDirectory: URL, generatedAt: Date) throws -> Int {
        let rawLogs: [String]
        do {
            rawLogs = try logReader.entries(since: generatedAt.addingTimeInterval(-900))
        } catch {
            throw DiagnosticBundleExportError.logReadFailed
        }
        let logs = rawLogs.compactMap(DiagnosticExportRedaction.sanitizeLogEntry)
        let logsData = Data((logs.isEmpty ? "" : logs.joined(separator: "\n") + "\n").utf8)
        let logsURL = stagingDirectory.appending(path: "logs.txt")
        do {
            try logsData.write(to: logsURL, options: .atomic)
            try secureFile(logsURL)
        } catch {
            throw DiagnosticBundleExportError.stagingFailed
        }
        return logs.count
    }

    private func stageDiagnostics(in stagingDirectory: URL) async throws -> ([String], Int) {
        let diagnosticsDirectory = stagingDirectory.appending(path: "diagnostics", directoryHint: .isDirectory)
        do {
            try prepareSecureDirectory(diagnosticsDirectory)
        } catch {
            throw DiagnosticBundleExportError.stagingFailed
        }
        let snapshots: [URL]
        do {
            snapshots = try await payloadReader.snapshot(into: diagnosticsDirectory)
        } catch {
            throw DiagnosticBundleExportError.snapshotFailed
        }
        let validatedSnapshots: [URL]
        do {
            // Validate the complete set before reading, chmodding, or removing
            // any candidate so one faulty URL cannot partially mutate sources.
            validatedSnapshots = try snapshots.map {
                try validatedSnapshotURL($0, inside: diagnosticsDirectory)
            }
        } catch {
            throw DiagnosticBundleExportError.snapshotFailed
        }
        var approvedNames: [String] = []
        var omittedCount = 0
        do {
            for snapshot in validatedSnapshots {
                let data = try Data(contentsOf: snapshot)
                if DiagnosticExportRedaction.isSafeDiagnosticJSON(data) {
                    approvedNames.append(snapshot.lastPathComponent)
                    try secureFile(snapshot)
                } else {
                    omittedCount += 1
                    try fileManager.removeItem(at: snapshot)
                }
            }
        } catch {
            throw DiagnosticBundleExportError.snapshotFailed
        }
        return (approvedNames, omittedCount)
    }
}
