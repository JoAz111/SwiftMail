// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Diagnostic Payload Repository Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import CryptoKit
import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct DiagnosticPayloadRepositoryTests {
    @Test func validJSONUsesDeterministicUTCTimestampAndContentFingerprint() async throws {
        let root = try makeDiagnosticsTemporaryDirectory().appending(path: "Diagnostics")
        let repository = DiagnosticPayloadRepository(rootURL: root)
        let payload = Data(#"{"diagnostic":"hang"}"#.utf8)
        let receivedAt = try #require(utcDate("2026-07-10T09:08:07.654Z"))

        try await repository.persist(payload, kind: .diagnostic, receivedAt: receivedAt)

        let files = try diagnosticsFiles(at: root)
        let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        #expect(files.map(\.lastPathComponent) == ["diagnostic-20260710T090807.654Z-\(digest).json"])
        #expect(try Data(contentsOf: #require(files.first)) == payload)
        #expect(try permissions(of: root) == 0o700)
        #expect(try permissions(of: #require(files.first)) == 0o600)
        #expect(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try #require(files.first).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func exactBytesAreDeduplicatedAcrossRepositoryLifetimes() async throws {
        let root = try makeDiagnosticsTemporaryDirectory().appending(path: "Diagnostics")
        let payload = Data(#"{"diagnostic":"cpu"}"#.utf8)
        let firstRepository = DiagnosticPayloadRepository(rootURL: root)
        try await firstRepository.persist(
            payload,
            kind: .diagnostic,
            receivedAt: try #require(utcDate("2026-07-10T09:00:00.000Z"))
        )

        let secondRepository = DiagnosticPayloadRepository(rootURL: root)
        try await secondRepository.persist(
            payload,
            kind: .diagnostic,
            receivedAt: try #require(utcDate("2026-07-11T09:00:00.000Z"))
        )

        #expect(try diagnosticsFiles(at: root).count == 1)
    }

    @Test func distinctPayloadsReceivedAtSameTimeBothSurvive() async throws {
        let root = try makeDiagnosticsTemporaryDirectory().appending(path: "Diagnostics")
        let repository = DiagnosticPayloadRepository(rootURL: root)
        let receivedAt = try #require(utcDate("2026-07-10T09:00:00.000Z"))

        try await repository.persist(Data(#"{"diagnostic":"cpu"}"#.utf8), kind: .diagnostic, receivedAt: receivedAt)
        try await repository.persist(Data(#"{"diagnostic":"disk"}"#.utf8), kind: .diagnostic, receivedAt: receivedAt)

        let files = try diagnosticsFiles(at: root)
        #expect(files.count == 2)
        #expect(Set(try files.map { try Data(contentsOf: $0) }).count == 2)
    }

    @Test func rotationDeletesOldestOwnedFilesButToleratesCorruptAndUnrelatedFiles() async throws {
        let container = try makeDiagnosticsTemporaryDirectory()
        let root = container.appending(path: "Diagnostics")
        let repository = DiagnosticPayloadRepository(
            rootURL: root,
            retention: .init(maximumFileCount: 20)
        )
        let firstDate = try #require(utcDate("2026-07-01T00:00:00.000Z"))

        for offset in 0..<21 {
            let payload = Data("{\"sequence\":\(offset)}".utf8)
            try await repository.persist(
                payload,
                kind: .diagnostic,
                receivedAt: firstDate.addingTimeInterval(TimeInterval(offset))
            )
        }

        let unrelated = root.appending(path: "notes.txt")
        try Data("keep".utf8).write(to: unrelated)
        let corruptOwned = root.appending(
            path: "diagnostic-20260702T000000.000Z-\(String(repeating: "a", count: 64)).json"
        )
        try Data("not-json".utf8).write(to: corruptOwned)
        try await repository.persist(
            Data(#"{"sequence":21}"#.utf8),
            kind: .diagnostic,
            receivedAt: firstDate.addingTimeInterval(21)
        )

        let ownedFiles = try diagnosticsFiles(at: root)
        #expect(ownedFiles.count == 20)
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(FileManager.default.fileExists(atPath: corruptOwned.path))
        #expect(!ownedFiles.contains(where: { $0.lastPathComponent.contains("20260701T000000.000Z") }))
        #expect(!ownedFiles.contains(where: { $0.lastPathComponent.contains("20260701T000001.000Z") }))
        #expect(!ownedFiles.contains(where: { $0.lastPathComponent.contains("20260701T000002.000Z") }))
    }

    @Test func snapshotCopiesAStableSortedImmutableSetWithPrivatePermissions() async throws {
        let container = try makeDiagnosticsTemporaryDirectory()
        let root = container.appending(path: "Diagnostics")
        let snapshotRoot = container.appending(path: "Snapshot")
        let repository = DiagnosticPayloadRepository(rootURL: root)
        let first = Data(#"{"diagnostic":"first"}"#.utf8)
        let second = Data(#"{"diagnostic":"second"}"#.utf8)
        try await repository.persist(
            second,
            kind: .diagnostic,
            receivedAt: try #require(utcDate("2026-07-10T10:00:00.000Z"))
        )
        try await repository.persist(
            first,
            kind: .diagnostic,
            receivedAt: try #require(utcDate("2026-07-10T09:00:00.000Z"))
        )

        let snapshot = try await repository.snapshot(into: snapshotRoot)
        let names = snapshot.map(\.lastPathComponent)
        #expect(names == names.sorted())
        #expect(try permissions(of: snapshotRoot) == 0o700)
        for file in snapshot {
            #expect(file.deletingLastPathComponent().standardizedFileURL.path == snapshotRoot.standardizedFileURL.path)
            #expect(try permissions(of: file) == 0o600)
        }

        try await repository.persist(
            Data(#"{"diagnostic":"third"}"#.utf8),
            kind: .diagnostic,
            receivedAt: try #require(utcDate("2026-07-10T11:00:00.000Z"))
        )

        #expect(try diagnosticsFiles(at: snapshotRoot).map(\.lastPathComponent) == names)
        #expect(Set(try snapshot.map { try Data(contentsOf: $0) }) == Set([first, second]))
    }

    @Test func invalidJSONIsRejectedWithoutLeavingAFile() async throws {
        let root = try makeDiagnosticsTemporaryDirectory().appending(path: "Diagnostics")
        let repository = DiagnosticPayloadRepository(rootURL: root)

        await #expect(throws: DiagnosticPayloadRepositoryError.invalidJSON) {
            try await repository.persist(
                Data("not-json".utf8),
                kind: .diagnostic,
                receivedAt: Date(timeIntervalSince1970: 0)
            )
        }

        #expect((try? diagnosticsFiles(at: root))?.isEmpty != false)
    }

    @Test func directoryPreparationRemovesOnlyStaleOwnedWriteArtifacts() async throws {
        let root = try makeDiagnosticsTemporaryDirectory().appending(path: "Diagnostics")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let staleWrite = root.appending(
            path: ".diagnostic-write-89AFC7F4-3C10-4CB2-9F84-7BD970A85925.tmp"
        )
        let unrelatedHiddenFile = root.appending(path: ".diagnostic-write-not-a-uuid.tmp")
        try Data("partial".utf8).write(to: staleWrite)
        try Data("preserve".utf8).write(to: unrelatedHiddenFile)
        let repository = DiagnosticPayloadRepository(rootURL: root)

        try await repository.persist(
            Data(#"{"diagnostic":"fresh"}"#.utf8),
            kind: .diagnostic,
            receivedAt: Date(timeIntervalSince1970: 0)
        )

        #expect(!FileManager.default.fileExists(atPath: staleWrite.path))
        #expect(FileManager.default.fileExists(atPath: unrelatedHiddenFile.path))
    }

    @Test func collectorRegistersAndIngestsPastPayloadsOnlyOnce() async throws {
        let root = try makeDiagnosticsTemporaryDirectory().appending(path: "Diagnostics")
        let repository = DiagnosticPayloadRepository(rootURL: root)
        let pastPayload = Data(#"{"diagnostic":"past"}"#.utf8)
        let source = MetricKitPayloadSourceSpy(pastPayloads: [pastPayload])
        let collector = MetricKitCollector(
            source: source,
            repository: repository,
            now: { Date(timeIntervalSince1970: 1_700_000_000) }
        )

        await collector.start()
        await collector.start()

        #expect(source.startCallCount == 1)
        #expect(try diagnosticsFiles(at: root).count == 1)
        #expect(try Data(contentsOf: #require(diagnosticsFiles(at: root).first)) == pastPayload)
    }

    @Test func collectorForwardsEmittedPayloadDataToDurableStorage() async throws {
        let root = try makeDiagnosticsTemporaryDirectory().appending(path: "Diagnostics")
        let repository = DiagnosticPayloadRepository(rootURL: root)
        let source = MetricKitPayloadSourceSpy()
        let collector = MetricKitCollector(source: source, repository: repository)
        let emittedPayload = Data(#"{"diagnostic":"callback"}"#.utf8)
        await collector.start()

        await source.emit([emittedPayload])

        #expect(try diagnosticsFiles(at: root).count == 1)
        #expect(try Data(contentsOf: #require(diagnosticsFiles(at: root).first)) == emittedPayload)
    }

    @Test func collectorStopsOnceAndCannotRestartAfterStopping() async {
        let root = (try? makeDiagnosticsTemporaryDirectory())?.appending(path: "Diagnostics")
            ?? FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let repository = DiagnosticPayloadRepository(rootURL: root)
        let source = MetricKitPayloadSourceSpy()
        let collector = MetricKitCollector(source: source, repository: repository)

        await collector.start()
        collector.stop()
        collector.stop()
        await collector.start()

        #expect(source.startCallCount == 1)
        #expect(source.stopCallCount == 1)
    }

    @Test func collectorDropsInvalidDeliveredDataWithoutExposingItThroughItsAPI() async throws {
        let root = try makeDiagnosticsTemporaryDirectory().appending(path: "Diagnostics")
        let repository = DiagnosticPayloadRepository(rootURL: root)
        let source = MetricKitPayloadSourceSpy()
        let collector = MetricKitCollector(source: source, repository: repository)
        await collector.start()

        await source.emit([Data("person@example.com token-secret".utf8)])

        #expect(try diagnosticsFiles(at: root).isEmpty)
    }

    @Test func persistenceFailureReporterReceivesNoPayloadErrorOrPathArgument() async throws {
        let root = try makeDiagnosticsTemporaryDirectory().appending(path: "Diagnostics")
        let repository = DiagnosticPayloadRepository(rootURL: root)
        let source = MetricKitPayloadSourceSpy()
        let reporter = PersistenceFailureReporterSpy()
        let collector = MetricKitCollector(
            source: source,
            repository: repository,
            persistenceFailureReporter: { reporter.report() }
        )
        await collector.start()

        await source.emit([Data("person@example.com token-secret /private/secret".utf8)])

        #expect(reporter.callCount == 1)
    }

    @Test func diagnosticsEnvironmentDisablesWhenApplicationSupportIsUnavailable() {
        let result = DiagnosticsEnvironment.make(applicationSupportURL: nil)

        switch result {
        case .success:
            Issue.record("Diagnostics must not silently change storage class")
        case .failure(let error):
            #expect(error == .applicationSupportUnavailable)
        }
    }

    @Test func productionMetricKitAndApplicationLifecycleUseOneRetainedEnvironment() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let services = packageRoot.appending(path: "Sources/ZenMailNative/Services/Diagnostics")
        let source = try String(
            contentsOf: services.appending(path: "MetricKitCollector.swift"),
            encoding: .utf8
        )
        let environment = try String(
            contentsOf: services.appending(path: "DiagnosticsEnvironment.swift"),
            encoding: .utf8
        )
        let app = try String(
            contentsOf: packageRoot.appending(path: "Sources/ZenMailNative/App/ZenMailNativeApp.swift"),
            encoding: .utf8
        )

        #expect(source.contains("final class MetricKitPayloadSource: NSObject, MXMetricManagerSubscriber"))
        #expect(source.contains("MXMetricManager.shared"))
        #expect(source.contains("pastDiagnosticPayloads"))
        #expect(source.contains("jsonRepresentation()"))
        #expect(source.contains("func didReceive(_ payloads: [MXDiagnosticPayload])"))
        #expect(source.contains("func didReceive(_ payloads: [MXMetricPayload])"))
        #expect(source.contains("drainPastDiagnosticsIfNeeded()"))
        #expect(source.contains("Apple exposes past diagnostics only after"))
        #expect(source.contains("private let persistenceFailureReporter: @Sendable () -> Void"))
        #expect(source.contains(#"ZenLog.sync.error("diagnostic payload persistence failed")"#))
        #expect(!source.contains(#"diagnostic payload persistence failed \("#))
        #expect(!source.contains("localizedDescription"))
        #expect(environment.contains("static let shared: Result<DiagnosticsEnvironment, DiagnosticsEnvironmentError>"))
        #expect(environment.contains("static func make("))
        #expect(environment.contains("applicationSupportURL: URL?"))
        #expect(!environment.contains("temporaryDirectory"))
        #expect(environment.contains("let repository: DiagnosticPayloadRepository"))
        #expect(environment.contains("let collector: MetricKitCollector"))
        #expect(app.contains("private let diagnostics = DiagnosticsEnvironment.shared"))
        #expect(app.contains("switch diagnostics"))
        #expect(app.contains("await environment.collector.start()"))
        #expect(app.contains("environment.collector.stop()"))
        #expect(app.contains("func applicationWillTerminate"))
        #expect(!app.contains("DiagnosticPayloadRepository(rootURL:"))
    }
}

private final class MetricKitPayloadSourceSpy: MetricKitPayloadSourcing, @unchecked Sendable {
    private(set) var startCallCount = 0
    private(set) var stopCallCount = 0
    private let pastPayloads: [Data]
    private var receiver: (@Sendable ([Data]) async -> Void)?

    init(pastPayloads: [Data] = []) {
        self.pastPayloads = pastPayloads
    }

    func start(receive: @escaping @Sendable ([Data]) async -> Void) -> [Data] {
        startCallCount += 1
        receiver = receive
        return pastPayloads
    }

    func stop() {
        stopCallCount += 1
        receiver = nil
    }

    func emit(_ payloads: [Data]) async {
        await receiver?(payloads)
    }
}

private final class PersistenceFailureReporterSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var storedCallCount = 0

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedCallCount
    }

    func report() {
        lock.lock()
        storedCallCount += 1
        lock.unlock()
    }
}

private func makeDiagnosticsTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "ZenMailDiagnosticsTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func utcDate(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: value)
}

private func diagnosticsFiles(at root: URL) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: root.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(
        at: root,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
    )
    .filter { $0.lastPathComponent.hasPrefix("diagnostic-") && $0.pathExtension == "json" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
}

private func permissions(of url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return try #require((attributes[.posixPermissions] as? NSNumber)?.intValue)
}
