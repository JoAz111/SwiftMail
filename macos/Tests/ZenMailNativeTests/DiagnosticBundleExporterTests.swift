// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Diagnostic Bundle Exporter Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Diagnostic bundle exporter", .serialized)
struct DiagnosticBundleExporterTests {
    private let now = Date(timeIntervalSince1970: 1_783_686_896.789)
    private let identifier = UUID(uuidString: "12345678-1234-1234-1234-123456789ABC")!

    @Test func requestsExactlyFifteenMinutesAndWritesDeterministicLogs() async throws {
        let fixture = try ExportFixture(logs: ["first event", "second event"], now: now, identifier: identifier)
        defer { fixture.remove() }

        let archive = try await fixture.exporter.exportDiagnostics()

        #expect(fixture.logReader.requestedDates == [now.addingTimeInterval(-900)])
        #expect(archive.lastPathComponent == "diagnostics-20260710T123456.789Z-12345678-1234-1234-1234-123456789ABC.aar")
        #expect(archive.deletingLastPathComponent().path == fixture.exportsRoot.path)
        #expect(try fixture.capturedText(named: "logs.txt") == "first event\nsecond event\n")
        #expect(try fixture.capturedMetadata().logEntryCount == 2)
        #expect(try fixture.permissions(of: fixture.stagingRoot) == 0o700)
        #expect(try fixture.permissions(of: fixture.exportsRoot) == 0o700)
        #expect(try fixture.capturedNames() == ["diagnostics", "logs.txt", "manifest.json"])
        #expect(try fixture.permissions(of: fixture.captureRoot.appending(path: "logs.txt")) == 0o600)
        #expect(try fixture.permissions(of: fixture.captureRoot.appending(path: "manifest.json")) == 0o600)
        #expect(try fixture.stagingRoot.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try fixture.exportsRoot.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try FileManager.default.contentsOfDirectory(at: fixture.stagingRoot, includingPropertiesForKeys: nil).isEmpty)
        #expect(fixture.archiveWriter.sourceURLs.allSatisfy { $0.deletingLastPathComponent().path == fixture.stagingRoot.path })
    }

    @Test func emptyLogsFileHasNoTrailingNewline() async throws {
        let fixture = try ExportFixture(logs: [], now: now, identifier: identifier)
        defer { fixture.remove() }

        _ = try await fixture.exporter.exportDiagnostics()

        #expect(try fixture.capturedData(named: "logs.txt").isEmpty)
    }

    @Test func logRedactionCoversEveryNormalizedForbiddenFieldAndSensitiveTokenType() async throws {
        let forbiddenFixtures = [
            "email=alice@example.com", "Sub_Ject=launch", "bo-dy=secret", "TOKEN=short-secret",
            "call_back=https://example.com/cb", "Li-Cense=license-value", "thread_ID=thread-1",
            "MESSAGE-id=message-1", "attachmentId=attachment-1",
        ]
        let longToken = String(repeating: "A", count: 48)
        let logs = forbiddenFixtures + [
            "url https://example.com/private?q=1", "path /Users/alice/Library/private.json",
            "address alice@example.com", "opaque \(longToken)", "email=[redacted] accepted",
        ]
        let fixture = try ExportFixture(logs: logs, now: now, identifier: identifier)
        defer { fixture.remove() }

        _ = try await fixture.exporter.exportDiagnostics()
        let exported = try fixture.capturedText(named: "logs.txt")

        for secret in forbiddenFixtures + ["https://example.com", "/Users/alice", "alice@example.com", longToken] {
            #expect(!exported.localizedCaseInsensitiveContains(secret))
        }
        #expect(exported.contains("email=[redacted] accepted"))
        #expect(exported.split(separator: "\n").count == logs.count - (forbiddenFixtures.count - 1))
    }

    @Test func ambiguousForbiddenAssignmentsAreOmittedAndEmbeddedLocationsAreNeutralized() {
        let unsafeAssignments = [
            #"subject="launch plan""#,
            "subject : secret",
            "context(subject=secret)",
            "prefix message_ID = secret suffix",
            #""subject":"launch plan""#,
            #"context["subject"]="launch plan""#,
            #"context[ "subject" ] = "launch plan""#,
            #"("subject") : "launch plan""#,
        ]
        for entry in unsafeAssignments {
            #expect(DiagnosticExportRedaction.sanitizeLogEntry(entry) == nil)
        }

        let locationFixtures = [
            "source=/Users/alice/private.json",
            "failed:/Users/alice/private.json",
            "source,/Users/alice/private.json",
            "source=https://example.com/private",
            "prefix(https://example.com/private)",
        ]
        for entry in locationFixtures {
            let sanitized = DiagnosticExportRedaction.sanitizeLogEntry(entry)
            #expect(sanitized != nil)
            #expect(!sanitized!.contains("/Users/alice"))
            #expect(!sanitized!.contains("https://example.com"))
        }

        #expect(DiagnosticExportRedaction.sanitizeLogEntry("subject = [redacted] accepted") != nil)
        #expect(DiagnosticExportRedaction.sanitizeLogEntry(#"subject="[redacted]" accepted"#) != nil)
    }

    @Test func unsafeMetricJSONIsOmittedWithoutMutatingRetainedSnapshots() async throws {
        let forbiddenKeys = ["email", "Sub_Ject", "bo-dy", "TOKEN", "call_back", "Li-Cense", "thread_ID", "MESSAGE-id", "attachmentId"]
        var payloads: [(String, Data)] = [
            ("safe-z.json", Data(#"{"metrics":{"hangs":1}}"#.utf8)),
            ("safe-a.json", Data(#"[{"count":2}]"#.utf8)),
        ]
        for (index, key) in forbiddenKeys.enumerated() {
            payloads.append(("unsafe-key-\(index).json", Data("{\"outer\":[{\"\(key)\":\"value\"}]}".utf8)))
        }
        let forbiddenAssignmentStrings = [
            #"subject="launch plan""#,
            "subject : secret",
            "context(subject=secret)",
            "prefix message_ID = secret suffix",
            #""subject":"launch plan""#,
            #"context["subject"]="launch plan""#,
            #"context[ "subject" ] = "launch plan""#,
            #"("subject") : "launch plan""#,
        ]
        for (index, assignment) in forbiddenAssignmentStrings.enumerated() {
            let data = try JSONSerialization.data(withJSONObject: ["outer": [["value": assignment]]])
            payloads.append(("unsafe-assignment-\(index).json", data))
        }
        payloads += [
            ("unsafe-email.json", Data(#"{"outer":["alice@example.com"]}"#.utf8)),
            ("unsafe-token.json", Data("{\"outer\":{\"value\":\"\(String(repeating: "T", count: 48))\"}}".utf8)),
            ("unsafe-url.json", Data(#"{"outer":[{"value":"https://example.com/private"}]}"#.utf8)),
            ("unsafe-path.json", Data(#"{"outer":{"value":"/Users/alice/private"}}"#.utf8)),
            ("unsafe-embedded-path.json", Data(#"{"outer":["failed at /Users/alice/private"]}"#.utf8)),
            ("unsafe-assigned-path.json", Data(#"{"outer":["source=/Users/alice/private"]}"#.utf8)),
            ("unsafe-prefixed-path.json", Data(#"{"outer":{"value":"failed:/Users/alice/private"}}"#.utf8)),
            ("unsafe-punctuated-path.json", Data(#"{"outer":["source,/Users/alice/private"]}"#.utf8)),
        ]
        let fixture = try ExportFixture(payloads: payloads, now: now, identifier: identifier)
        defer { fixture.remove() }
        let retainedBefore = try await fixture.payloadReader.retainedEvidence()

        _ = try await fixture.exporter.exportDiagnostics()

        let metadata = try fixture.capturedMetadata()
        #expect(metadata.diagnosticFileNames == ["safe-a.json", "safe-z.json"])
        #expect(metadata.omittedDiagnosticFileCount == forbiddenKeys.count + forbiddenAssignmentStrings.count + 8)
        #expect(try fixture.capturedDiagnosticNames() == ["safe-a.json", "safe-z.json"])
        #expect(try fixture.permissions(of: fixture.captureRoot.appending(path: "diagnostics/safe-a.json")) == 0o600)
        #expect(try fixture.permissions(of: fixture.captureRoot.appending(path: "diagnostics/safe-z.json")) == 0o600)
        #expect(try await fixture.payloadReader.retainedEvidence() == retainedBefore)
    }

    @Test func successRotatesOnlyExactOwnedArchivesAfterPublishingCurrent() async throws {
        let fixture = try ExportFixture(now: now, identifier: identifier)
        defer { fixture.remove() }
        let exactOld = fixture.exportsRoot.appending(path: "diagnostics-20250101T010101.001Z-AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA.aar")
        let exactOldTwo = fixture.exportsRoot.appending(path: "diagnostics-20250102T010101.001Z-BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB.aar")
        let exactDirectory = fixture.exportsRoot.appending(path: "diagnostics-20250103T010101.001Z-CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC.aar")
        let exactSymlink = fixture.exportsRoot.appending(path: "diagnostics-20250104T010101.001Z-DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD.aar")
        let malformed = fixture.exportsRoot.appending(path: "diagnostics-20250101T010101Z-AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA.aar")
        let unrelated = fixture.exportsRoot.appending(path: "notes.txt")
        let symlinkTarget = fixture.root.appending(path: "symlink-target.aar")
        try FileManager.default.createDirectory(at: fixture.exportsRoot, withIntermediateDirectories: true)
        for url in [exactOld, exactOldTwo, malformed, unrelated] { try Data("keep".utf8).write(to: url) }
        try FileManager.default.createDirectory(at: exactDirectory, withIntermediateDirectories: false)
        try Data("target".utf8).write(to: symlinkTarget)
        try FileManager.default.createSymbolicLink(at: exactSymlink, withDestinationURL: symlinkTarget)

        let current = try await fixture.exporter.exportDiagnostics()

        #expect(FileManager.default.fileExists(atPath: current.path))
        #expect(!FileManager.default.fileExists(atPath: exactOld.path))
        #expect(!FileManager.default.fileExists(atPath: exactOldTwo.path))
        #expect(FileManager.default.fileExists(atPath: exactDirectory.path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: exactSymlink.path) == symlinkTarget.path)
        #expect(FileManager.default.fileExists(atPath: malformed.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    @Test func archiveFailureCleansStagingAndPreservesEveryPriorFile() async throws {
        let fixture = try ExportFixture(now: now, identifier: identifier, archiveFails: true)
        defer { fixture.remove() }
        let prior = fixture.exportsRoot.appending(path: "diagnostics-20250101T010101.001Z-AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA.aar")
        try FileManager.default.createDirectory(at: fixture.exportsRoot, withIntermediateDirectories: true)
        try Data("prior".utf8).write(to: prior)

        do {
            _ = try await fixture.exporter.exportDiagnostics()
            Issue.record("Expected archive failure")
        } catch {
            #expect(error as? DiagnosticBundleExportError == .archiveFailed)
            #expect(!String(describing: error).contains(fixture.root.path))
        }

        #expect(FileManager.default.fileExists(atPath: prior.path))
        #expect(try FileManager.default.contentsOfDirectory(at: fixture.stagingRoot, includingPropertiesForKeys: nil).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(at: fixture.exportsRoot, includingPropertiesForKeys: nil)
            .map(\.lastPathComponent) == [prior.lastPathComponent])
    }

    @Test func overlappingCallersShareOneInFlightExportAndResult() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let gate = GatedPayloadReader()
        let logReader = FakeLogReader([])
        let writer = FakeArchiveWriter(captureRoot: root.appending(path: "Captured"), fails: false)
        let exportDate = now
        let identifiers = UUIDSequence([
            UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!,
            UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!,
        ])
        let exporter = DiagnosticBundleExporter(
            clock: { exportDate },
            uniqueIdentifier: { identifiers.next() },
            payloadReader: gate,
            logReader: logReader,
            metadataProvider: DiagnosticMetadataProvider(
                appVersion: "1.0", appBuild: "1", operatingSystemVersion: "macOS 26.0", architecture: "arm64"
            ),
            archiveWriter: writer,
            stagingRoot: root.appending(path: "Staging"),
            exportsRoot: root.appending(path: "Exports")
        )

        let first = Task { try await exporter.exportDiagnostics() }
        await gate.waitUntilStarted()
        let second = Task { try await exporter.exportDiagnostics() }
        for _ in 0..<10 { await Task.yield() }
        await gate.release()

        let firstResult = try await first.value
        let secondResult = try await second.value
        #expect(firstResult == secondResult)
        #expect(await gate.snapshotCount == 1)
        #expect(logReader.requestedDates.count == 1)
        #expect(writer.sourceURLs.count == 1)
    }

    @Test func snapshotRejectsExternalURLWithoutReadingOrMutatingRetainedSource() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let retainedRoot = root.appending(path: "Retained")
        try FileManager.default.createDirectory(at: retainedRoot, withIntermediateDirectories: true)
        let retained = retainedRoot.appending(path: "source.json")
        let originalBytes = Data(#"{"metrics":{"hangs":1}}"#.utf8)
        try originalBytes.write(to: retained)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o640))],
            ofItemAtPath: retained.path
        )
        let originalPermissions = try permissions(at: retained)
        let writer = FakeArchiveWriter(captureRoot: root.appending(path: "Captured"), fails: false)
        let exporter = DiagnosticBundleExporter(
            clock: { Date(timeIntervalSince1970: 1_783_686_896.789) },
            uniqueIdentifier: { UUID(uuidString: "12345678-1234-1234-1234-123456789ABC")! },
            payloadReader: ExternalPayloadReader(url: retained),
            logReader: FakeLogReader([]),
            metadataProvider: DiagnosticMetadataProvider(
                appVersion: "1.0", appBuild: "1", operatingSystemVersion: "macOS 26.0", architecture: "arm64"
            ),
            archiveWriter: writer,
            stagingRoot: root.appending(path: "Staging"),
            exportsRoot: root.appending(path: "Exports")
        )

        await #expect(throws: DiagnosticBundleExportError.snapshotFailed) {
            _ = try await exporter.exportDiagnostics()
        }
        #expect(try Data(contentsOf: retained) == originalBytes)
        #expect(try permissions(at: retained) == originalPermissions)
        #expect(writer.sourceURLs.isEmpty)
    }
}

private final class FakeLogReader: DiagnosticLogReading, @unchecked Sendable {
    private let lock = NSLock()
    private let entriesToReturn: [String]
    private var dates: [Date] = []
    init(_ entries: [String]) { entriesToReturn = entries }
    var requestedDates: [Date] { lock.withLock { dates } }
    func entries(since startDate: Date) throws -> [String] {
        lock.withLock { dates.append(startDate) }
        return entriesToReturn
    }
}

private actor FakePayloadReader: DiagnosticPayloadReading {
    struct RetainedEvidence: Sendable, Equatable {
        let name: String
        let data: Data
        let permissions: Int
    }

    private let retainedURLs: [URL]

    init(_ payloads: [(String, Data)], retainedRoot: URL) throws {
        try FileManager.default.createDirectory(at: retainedRoot, withIntermediateDirectories: true)
        retainedURLs = try payloads.map { name, data in
            let url = retainedRoot.appending(path: name)
            try data.write(to: url)
            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o640))],
                ofItemAtPath: url.path
            )
            return url
        }
    }

    func snapshot(into directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try retainedURLs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).map { retained in
            let snapshot = directory.appending(path: retained.lastPathComponent)
            try FileManager.default.copyItem(at: retained, to: snapshot)
            return snapshot
        }
    }

    func retainedEvidence() throws -> [RetainedEvidence] {
        try retainedURLs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).map { url in
            RetainedEvidence(
                name: url.lastPathComponent,
                data: try Data(contentsOf: url),
                permissions: try permissions(at: url)
            )
        }
    }
}

private struct ExternalPayloadReader: DiagnosticPayloadReading {
    let url: URL
    func snapshot(into directory: URL) async throws -> [URL] { [url] }
}

private actor GatedPayloadReader: DiagnosticPayloadReading {
    private(set) var snapshotCount = 0
    private var started = false
    private var released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilStarted() async {
        if started { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    func snapshot(into directory: URL) async throws -> [URL] {
        snapshotCount += 1
        started = true
        let waiters = startWaiters
        startWaiters.removeAll()
        waiters.forEach { $0.resume() }
        if !released {
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return []
    }
}

private final class UUIDSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UUID]
    init(_ values: [UUID]) { self.values = values }
    func next() -> UUID { lock.withLock { values.removeFirst() } }
}

private enum FakeArchiveError: Error { case failed }

/// Models an adapter that already satisfies `DiagnosticArchiveWriting`'s
/// atomic publication and destination-security contract.
private final class FakeArchiveWriter: DiagnosticArchiveWriting, @unchecked Sendable {
    private let lock = NSLock()
    private let captureRoot: URL
    private let fails: Bool
    private var sources: [URL] = []
    init(captureRoot: URL, fails: Bool) { self.captureRoot = captureRoot; self.fails = fails }
    var sourceURLs: [URL] { lock.withLock { sources } }
    func writeArchive(from directory: URL, to destination: URL) throws {
        lock.withLock { sources.append(directory) }
        if fails { throw FakeArchiveError.failed }
        if FileManager.default.fileExists(atPath: captureRoot.path) { try FileManager.default.removeItem(at: captureRoot) }
        try FileManager.default.copyItem(at: directory, to: captureRoot)
        try Data("archive".utf8).write(to: destination)
    }
}

private final class ExportFixture: @unchecked Sendable {
    let root: URL
    let stagingRoot: URL
    let exportsRoot: URL
    let captureRoot: URL
    let logReader: FakeLogReader
    let payloadReader: FakePayloadReader
    let archiveWriter: FakeArchiveWriter
    let exporter: DiagnosticBundleExporter

    init(
        logs: [String] = [],
        payloads: [(String, Data)] = [],
        now: Date,
        identifier: UUID,
        archiveFails: Bool = false
    ) throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        stagingRoot = root.appending(path: "Staging")
        exportsRoot = root.appending(path: "Exports")
        captureRoot = root.appending(path: "Captured")
        logReader = FakeLogReader(logs)
        payloadReader = try FakePayloadReader(payloads, retainedRoot: root.appending(path: "Retained"))
        archiveWriter = FakeArchiveWriter(captureRoot: captureRoot, fails: archiveFails)
        exporter = DiagnosticBundleExporter(
            clock: { now },
            uniqueIdentifier: { identifier },
            payloadReader: payloadReader,
            logReader: logReader,
            metadataProvider: DiagnosticMetadataProvider(
                appVersion: "1.0", appBuild: "1", operatingSystemVersion: "macOS 26.0", architecture: "arm64"
            ),
            archiveWriter: archiveWriter,
            stagingRoot: stagingRoot,
            exportsRoot: exportsRoot
        )
    }

    func capturedData(named name: String) throws -> Data { try Data(contentsOf: captureRoot.appending(path: name)) }
    func capturedText(named name: String) throws -> String { try String(decoding: capturedData(named: name), as: UTF8.self) }
    func capturedMetadata() throws -> DiagnosticMetadata {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DiagnosticMetadata.self, from: capturedData(named: "manifest.json"))
    }
    func capturedDiagnosticNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: captureRoot.appending(path: "diagnostics"), includingPropertiesForKeys: nil)
            .map(\.lastPathComponent).sorted()
    }
    func capturedNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: captureRoot, includingPropertiesForKeys: nil)
            .map(\.lastPathComponent).sorted()
    }
    func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func permissions(at url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
}
