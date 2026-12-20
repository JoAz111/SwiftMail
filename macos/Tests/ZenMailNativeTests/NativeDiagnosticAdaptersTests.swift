// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Native Diagnostic Adapters Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import AppleArchive
import Foundation
import OSLog
import System
import Testing
@testable import ZenMailNative

@Suite("Native diagnostic adapters", .serialized)
struct NativeDiagnosticAdaptersTests {
    @Test func productionSourceUsesCurrentProcessLogsAndMinimalNativeArchiveChain() throws {
        let source = try nativeAdapterSource()

        #expect(source.contains("OSLogStore(scope: .currentProcessIdentifier)"))
        #expect(source.contains("position(date: startDate)"))
        #expect(source.contains("getEntries(with: [], at: position, matching: predicate)"))
        #expect(source.contains("NSPredicate(format: \"subsystem == %@\", ZenLog.subsystem)"))
        #expect(source.contains("OSLogEntryLog"))
        #expect(source.contains("composedMessage"))
        #expect(!source.contains("OSLogStore.local"))
        #expect(source.contains("ArchiveByteStream.fileStream"))
        #expect(source.contains("ArchiveByteStream.compressionStream(using: .lzfse"))
        #expect(source.contains("ArchiveStream.encodeStream"))
        #expect(source.contains("ArchiveHeader.FieldKeySet(\"TYP,PAT,DAT\")"))
        #expect(!source.contains("defaultForArchive"))
        #expect(source.contains("writeDirectoryContents"))
        #expect(source.contains("closeEncoder"))
        #expect(source.contains("closeCompression"))
        #expect(source.contains("closeFile"))
        #expect(source.contains("defer { encoderStream = nil }"))
        #expect(source.contains("defer { compressionStream = nil }"))
        #expect(source.contains("defer { fileStream = nil }"))
    }

    @Test func successfulSessionClosesInReverseOrderAndAtomicallyPublishesPrivateArchive() throws {
        let fixture = try ArchiveWriterFixture()
        defer { fixture.remove() }

        try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)

        #expect(fixture.session.events == [.openFile, .openCompression, .openEncoder, .write, .closeEncoder, .closeCompression, .closeFile])
        #expect(fixture.session.keySet == "TYP,PAT,DAT")
        #expect(try Data(contentsOf: fixture.destination) == Data("archive".utf8))
        #expect(try permissions(of: fixture.destination) == 0o600)
        #expect(try fixture.destination.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #expect(try fixture.temporaryArtifacts().isEmpty)
    }

    @Test func unavailableFileStreamIsTypedAndPublishesNothing() throws {
        let fixture = try ArchiveWriterFixture(failure: .openFile)
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.fileStreamUnavailable) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        #expect(fixture.session.events == [.openFile])
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
        #expect(try fixture.temporaryArtifacts().isEmpty)
    }

    @Test func unavailableCompressionStreamStillClosesFile() throws {
        let fixture = try ArchiveWriterFixture(failure: .openCompression)
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.compressionStreamUnavailable) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        #expect(fixture.session.events == [.openFile, .openCompression, .closeFile])
        #expect(try fixture.temporaryArtifacts().isEmpty)
    }

    @Test func unavailableEncoderStillClosesCompressionThenFile() throws {
        let fixture = try ArchiveWriterFixture(failure: .openEncoder)
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.encoderStreamUnavailable) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        #expect(fixture.session.events == [.openFile, .openCompression, .openEncoder, .closeCompression, .closeFile])
        #expect(try fixture.temporaryArtifacts().isEmpty)
    }

    @Test func unavailableEncoderWinsOverLaterCompressionAndFileCloseFailures() throws {
        let fixture = try ArchiveWriterFixture(failure: .openEncoderAndLaterCloses)
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.encoderStreamUnavailable) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        #expect(fixture.session.events == [.openFile, .openCompression, .openEncoder, .closeCompression, .closeFile])
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
        #expect(try fixture.temporaryArtifacts().isEmpty)
    }

    @Test func directoryWriteFailureWinsWhileEveryCloseIsAttempted() throws {
        let fixture = try ArchiveWriterFixture(failure: .writeAndAllCloses)
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.directoryWriteFailed) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        #expect(fixture.session.events.suffix(3) == [.closeEncoder, .closeCompression, .closeFile])
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
        #expect(try fixture.temporaryArtifacts().isEmpty)
    }

    @Test func encoderCloseFailureWinsAndLaterClosesAreAttempted() throws {
        let fixture = try ArchiveWriterFixture(failure: .allCloses)
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.encoderCloseFailed) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        #expect(fixture.session.events.suffix(3) == [.closeEncoder, .closeCompression, .closeFile])
        #expect(try fixture.temporaryArtifacts().isEmpty)
    }

    @Test func compressionCloseFailureWinsWhenEncoderCloseSucceeds() throws {
        let fixture = try ArchiveWriterFixture(failure: .compressionAndFileClose)
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.compressionCloseFailed) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        #expect(fixture.session.events.suffix(3) == [.closeEncoder, .closeCompression, .closeFile])
        #expect(try fixture.temporaryArtifacts().isEmpty)
    }

    @Test func fileCloseFailureIsTyped() throws {
        let fixture = try ArchiveWriterFixture(failure: .fileClose)
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.fileCloseFailed) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        #expect(fixture.session.events.suffix(3) == [.closeEncoder, .closeCompression, .closeFile])
        #expect(try fixture.temporaryArtifacts().isEmpty)
    }

    @Test func failurePreservesPriorArchiveAndUnrelatedHiddenFiles() throws {
        let fixture = try ArchiveWriterFixture(failure: .write)
        defer { fixture.remove() }
        let prior = fixture.exports.appending(path: "diagnostics-prior.aar")
        let unrelated = fixture.exports.appending(path: ".diagnostics-write-not-a-uuid.aar.tmp")
        try Data("prior".utf8).write(to: prior)
        try Data("unrelated".utf8).write(to: unrelated)

        #expect(throws: NativeDiagnosticArchiveError.directoryWriteFailed) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }

        #expect(try Data(contentsOf: prior) == Data("prior".utf8))
        #expect(try Data(contentsOf: unrelated) == Data("unrelated".utf8))
        #expect(!FileManager.default.fileExists(atPath: fixture.destination.path))
    }

    @Test func invalidArchiveDestinationIsTypedWithoutFilesystemMutation() throws {
        let fixture = try FileOperationFailureFixture(failure: .none, destinationExtension: "zip")
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.invalidDestination) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        try fixture.expectNoMutation()
    }

    @Test func preparationFailureIsTypedWithoutCreatingATemporaryOrOutput() throws {
        let fixture = try FileOperationFailureFixture(failure: .preparation)
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.preparationFailed) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        try fixture.expectNoMutation()
    }

    @Test func permissionFailureRemovesCurrentTemporaryAndPreservesExistingFiles() throws {
        let fixture = try FileOperationFailureFixture(failure: .permissions)
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.securityFailed) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        try fixture.expectNoMutation()
    }

    @Test func backupExclusionFailureRemovesCurrentTemporaryAndPreservesExistingFiles() throws {
        let fixture = try FileOperationFailureFixture(failure: .backupExclusion)
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.securityFailed) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        try fixture.expectNoMutation()
    }

    @Test func publicationFailurePreservesPreexistingDestinationByteForByte() throws {
        let fixture = try FileOperationFailureFixture(failure: .publication, preexistingDestination: true)
        defer { fixture.remove() }

        #expect(throws: NativeDiagnosticArchiveError.publicationFailed) {
            try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)
        }
        try fixture.expectNoMutation(expectedDestination: Data("existing destination".utf8))
    }

    @Test func preparationRemovesOnlyStrictStaleRegularWriteArtifacts() throws {
        let fixture = try ArchiveWriterFixture()
        defer { fixture.remove() }
        let stale = fixture.exports.appending(path: ".diagnostics-write-AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA.aar.tmp")
        let malformed = fixture.exports.appending(path: ".diagnostics-write-nope.aar.tmp")
        let staleDirectory = fixture.exports.appending(path: ".diagnostics-write-BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB.aar.tmp")
        let target = fixture.exports.appending(path: "target")
        let staleSymlink = fixture.exports.appending(path: ".diagnostics-write-CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC.aar.tmp")
        try Data("stale".utf8).write(to: stale)
        try Data("keep".utf8).write(to: malformed)
        try FileManager.default.createDirectory(at: staleDirectory, withIntermediateDirectories: false)
        try Data("target".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: staleSymlink, withDestinationURL: target)

        try fixture.writer.writeArchive(from: fixture.source, to: fixture.destination)

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: malformed.path))
        #expect(FileManager.default.fileExists(atPath: staleDirectory.path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: staleSymlink.path) == target.path)
    }

    @Test func overlappingWriterInstancesNeverTreatAnotherActiveTemporaryAsStale() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "Source")
        let exports = root.appending(path: "Exports")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        let firstOpened = DispatchSemaphore(value: 0)
        let secondOpened = DispatchSemaphore(value: 0)
        let firstSession = CoordinatedArchiveSession(
            opened: firstOpened,
            peerOpened: secondOpened,
            waitsForPeer: true,
            bytes: Data("first".utf8)
        )
        let secondSession = CoordinatedArchiveSession(
            opened: secondOpened,
            peerOpened: firstOpened,
            waitsForPeer: false,
            bytes: Data("second".utf8)
        )
        let firstWriter = AppleArchiveDiagnosticWriter(
            uniqueIdentifier: { UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")! },
            sessionFactory: { firstSession }
        )
        let secondWriter = AppleArchiveDiagnosticWriter(
            uniqueIdentifier: { UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")! },
            sessionFactory: { secondSession }
        )
        let firstDestination = exports.appending(path: "first.aar")
        let secondDestination = exports.appending(path: "second.aar")

        let firstTask = Task.detached {
            try firstWriter.writeArchive(from: source, to: firstDestination)
        }
        let firstOpenResult = await wait(for: firstOpened, timeout: .now() + 2)
        #expect(firstOpenResult == .success)
        let secondTask = Task.detached {
            try secondWriter.writeArchive(from: source, to: secondDestination)
        }

        try await firstTask.value
        try await secondTask.value
        #expect(try Data(contentsOf: firstDestination) == Data("first".utf8))
        #expect(try Data(contentsOf: secondDestination) == Data("second".utf8))
        #expect(try FileManager.default.contentsOfDirectory(at: exports, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".diagnostics-write-") }.isEmpty)
    }

    @Test func productionArchiveRoundTripsExactSafeTreeThroughAppleArchive() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "Source")
        let nested = source.appending(path: "diagnostics", directoryHint: .isDirectory)
        let destination = root.appending(path: "diagnostics.aar")
        let extracted = root.appending(path: "Extracted")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("logs\n".utf8).write(to: source.appending(path: "logs.txt"))
        try Data([0, 1, 2, 255]).write(to: nested.appending(path: "payload.json"))

        try AppleArchiveDiagnosticWriter().writeArchive(from: source, to: destination)
        let decodedPaths = try decodedArchivePaths(at: destination)
        #expect(!decodedPaths.isEmpty)
        #expect(decodedPaths.allSatisfy(isSafeRelativeArchivePath))
        try extractArchive(at: destination, to: extracted)

        #expect(try relativeRegularFileTree(at: extracted) == ["diagnostics/payload.json", "logs.txt"])
        #expect(try Data(contentsOf: extracted.appending(path: "logs.txt")) == Data("logs\n".utf8))
        #expect(try Data(contentsOf: extracted.appending(path: "diagnostics/payload.json")) == Data([0, 1, 2, 255]))
        #expect((try FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.intValue ?? 0 > 0)
    }

    @Test func environmentFactoryReceivesTheExactStoredRepositoryAndScopedRoots() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let capture = ExporterFactoryCapture()

        let result = DiagnosticsEnvironment.make(
            applicationSupportURL: root,
            exporterFactory: { repository, diagnosticsRoot in
                capture.record(repository: repository, root: diagnosticsRoot)
                return NoopDiagnosticsExporter()
            }
        )
        let environment = try successfulEnvironment(result)

        #expect(capture.repository === environment.repository)
        #expect(capture.root == root.appending(path: "ZenMail/Diagnostics"))
        #expect(environment.exporter is NoopDiagnosticsExporter)
    }

    @Test func nilApplicationSupportDoesNotInvokeExporterFactory() {
        let capture = ExporterFactoryCapture()
        let result = DiagnosticsEnvironment.make(
            applicationSupportURL: nil,
            exporterFactory: { repository, root in
                capture.record(repository: repository, root: root)
                return NoopDiagnosticsExporter()
            }
        )

        switch result {
        case .success: Issue.record("Expected unavailable diagnostics")
        case .failure(let error): #expect(error == .applicationSupportUnavailable)
        }
        #expect(capture.repository == nil)
    }

    @Test func productionSharedDelegatesToMakeWithoutTemporaryStorage() throws {
        let source = try String(
            contentsOf: packageRoot().appending(path: "Sources/ZenMailNative/Services/Diagnostics/DiagnosticsEnvironment.swift"),
            encoding: .utf8
        )
        #expect(source.contains("static let shared: Result<DiagnosticsEnvironment, DiagnosticsEnvironmentError> = make("))
        #expect(!source.contains("temporaryDirectory"))
        #expect(source.contains("let exporter: any DiagnosticsExporting"))
        #expect(source.contains("stagingRoot: rootURL.appending(path: \"Staging\")"))
        #expect(source.contains("exportsRoot: rootURL.appending(path: \"Exports\")"))
    }
}

private enum SessionEvent: Equatable {
    case openFile, openCompression, openEncoder, write, closeEncoder, closeCompression, closeFile
}

private enum SessionFailure {
    case none, openFile, openCompression, openEncoder, openEncoderAndLaterCloses, write, fileClose
    case compressionAndFileClose, allCloses, writeAndAllCloses
}

private final class RecordingArchiveSession: DiagnosticArchiveStreamSession, @unchecked Sendable {
    private(set) var events: [SessionEvent] = []
    private(set) var keySet: String?
    private let failure: SessionFailure
    init(failure: SessionFailure) { self.failure = failure }

    func openFile(at url: URL) -> Bool {
        events.append(.openFile)
        if failure == .openFile { return false }
        openedURL = url
        FileManager.default.createFile(atPath: url.path, contents: nil)
        return true
    }

    func openCompression() -> Bool {
        events.append(.openCompression)
        return failure != .openCompression
    }

    func openEncoder() -> Bool {
        events.append(.openEncoder)
        return failure != .openEncoder && failure != .openEncoderAndLaterCloses
    }

    func writeDirectoryContents(from directory: URL, keySet: String) throws {
        events.append(.write)
        self.keySet = keySet
        if failure == .write || failure == .writeAndAllCloses { throw FixtureError.expected }
        try Data("archive".utf8).write(to: currentTemporaryURL())
    }

    private var openedURL: URL?
    private func currentTemporaryURL() throws -> URL { try #require(openedURL) }

    func closeEncoder() throws {
        events.append(.closeEncoder)
        if failure == .allCloses || failure == .writeAndAllCloses { throw FixtureError.expected }
    }
    func closeCompression() throws {
        events.append(.closeCompression)
        if failure == .openEncoderAndLaterCloses || failure == .compressionAndFileClose
            || failure == .allCloses || failure == .writeAndAllCloses
        {
            throw FixtureError.expected
        }
    }
    func closeFile() throws {
        events.append(.closeFile)
        if failure == .openEncoderAndLaterCloses || failure == .fileClose
            || failure == .compressionAndFileClose || failure == .allCloses || failure == .writeAndAllCloses
        {
            throw FixtureError.expected
        }
    }
}

private final class CoordinatedArchiveSession: DiagnosticArchiveStreamSession, @unchecked Sendable {
    private let opened: DispatchSemaphore
    private let peerOpened: DispatchSemaphore
    private let waitsForPeer: Bool
    private let bytes: Data
    private var temporary: URL?

    init(
        opened: DispatchSemaphore,
        peerOpened: DispatchSemaphore,
        waitsForPeer: Bool,
        bytes: Data
    ) {
        self.opened = opened
        self.peerOpened = peerOpened
        self.waitsForPeer = waitsForPeer
        self.bytes = bytes
    }

    func openFile(at url: URL) -> Bool {
        temporary = url
        let created = FileManager.default.createFile(atPath: url.path, contents: nil)
        opened.signal()
        return created
    }

    func openCompression() -> Bool { true }
    func openEncoder() -> Bool { true }

    func writeDirectoryContents(from directory: URL, keySet: String) throws {
        if waitsForPeer {
            _ = peerOpened.wait(timeout: .now() + 0.5)
        }
        let temporary = try #require(temporary)
        guard FileManager.default.fileExists(atPath: temporary.path) else {
            throw FixtureError.expected
        }
        try bytes.write(to: temporary)
    }

    func closeEncoder() throws {}
    func closeCompression() throws {}
    func closeFile() throws {}
}

private struct ArchiveWriterFixture {
    let root: URL
    let source: URL
    let exports: URL
    let destination: URL
    let session: RecordingArchiveSession
    let writer: AppleArchiveDiagnosticWriter

    init(failure: SessionFailure = .none) throws {
        root = try temporaryDirectory()
        source = root.appending(path: "Source")
        exports = root.appending(path: "Exports")
        destination = exports.appending(path: "diagnostics.aar")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: source.appending(path: "fixture.txt"))
        session = RecordingArchiveSession(failure: failure)
        let capturedSession = session
        writer = AppleArchiveDiagnosticWriter(
            uniqueIdentifier: { UUID(uuidString: "12345678-1234-1234-1234-123456789ABC")! },
            sessionFactory: { capturedSession }
        )
    }

    func temporaryArtifacts() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: exports, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(".diagnostics-write-") }
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

private enum FileOperationFailure {
    case none, preparation, permissions, backupExclusion, publication
}

private struct RecordingArchiveFileOperations: DiagnosticArchiveFileOperations {
    private let failure: FileOperationFailure
    init(failure: FileOperationFailure) { self.failure = failure }

    func contentsOfDirectory(at directory: URL) throws -> [URL] {
        if failure == .preparation { throw FixtureError.expected }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    func isRegularFile(at url: URL) throws -> Bool {
        try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular
    }

    func removeItem(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    func setPrivatePermissions(at url: URL) throws {
        if failure == .permissions { throw FixtureError.expected }
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: url.path
        )
    }

    func excludeFromBackup(_ url: URL) throws {
        if failure == .backupExclusion { throw FixtureError.expected }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try mutableURL.setResourceValues(values)
    }

    func publish(_ temporary: URL, to destination: URL) throws {
        if failure == .publication { throw FixtureError.expected }
        try FileManager.default.moveItem(at: temporary, to: destination)
    }
}

private struct FileOperationFailureFixture {
    let root: URL
    let source: URL
    let exports: URL
    let destination: URL
    let temporary: URL
    let prior: URL
    let unrelated: URL
    let writer: AppleArchiveDiagnosticWriter

    init(
        failure: FileOperationFailure,
        destinationExtension: String = "aar",
        preexistingDestination: Bool = false
    ) throws {
        root = try temporaryDirectory()
        source = root.appending(path: "Source")
        exports = root.appending(path: "Exports")
        destination = exports.appending(path: "destination.\(destinationExtension)")
        temporary = exports.appending(path: ".diagnostics-write-12345678-1234-1234-1234-123456789ABC.aar.tmp")
        prior = exports.appending(path: "diagnostics-prior.aar")
        unrelated = exports.appending(path: ".unrelated")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        try Data("prior".utf8).write(to: prior)
        try Data("unrelated".utf8).write(to: unrelated)
        if preexistingDestination {
            try Data("existing destination".utf8).write(to: destination)
        }
        let session = RecordingArchiveSession(failure: .none)
        writer = AppleArchiveDiagnosticWriter(
            fileOperations: RecordingArchiveFileOperations(failure: failure),
            uniqueIdentifier: { UUID(uuidString: "12345678-1234-1234-1234-123456789ABC")! },
            sessionFactory: { session }
        )
    }

    func expectNoMutation(expectedDestination: Data? = nil) throws {
        #expect(!FileManager.default.fileExists(atPath: temporary.path))
        #expect(try Data(contentsOf: prior) == Data("prior".utf8))
        #expect(try Data(contentsOf: unrelated) == Data("unrelated".utf8))
        if let expectedDestination {
            #expect(try Data(contentsOf: destination) == expectedDestination)
        } else {
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private enum FixtureError: Error { case expected }

private final class ExporterFactoryCapture: @unchecked Sendable {
    private(set) var repository: DiagnosticPayloadRepository?
    private(set) var root: URL?
    func record(repository: DiagnosticPayloadRepository, root: URL) {
        self.repository = repository
        self.root = root
    }
}

private struct NoopDiagnosticsExporter: DiagnosticsExporting {
    func exportDiagnostics() async throws -> URL { URL(fileURLWithPath: "/unused") }
}

private func successfulEnvironment(
    _ result: Result<DiagnosticsEnvironment, DiagnosticsEnvironmentError>
) throws -> DiagnosticsEnvironment {
    switch result {
    case .success(let environment): environment
    case .failure(let error): throw error
    }
}

private func nativeAdapterSource() throws -> String {
    try String(
        contentsOf: packageRoot().appending(path: "Sources/ZenMailNative/Services/Diagnostics/NativeDiagnosticAdapters.swift"),
        encoding: .utf8
    )
}

private func packageRoot() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}

private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func permissions(of url: URL) throws -> Int {
    (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

private func wait(
    for semaphore: DispatchSemaphore,
    timeout: DispatchTime
) async -> DispatchTimeoutResult {
    await withCheckedContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(returning: semaphore.wait(timeout: timeout))
        }
    }
}

private func decodedArchivePaths(at archive: URL) throws -> [String] {
    let file = try #require(ArchiveByteStream.fileStream(
        path: FilePath(archive.path), mode: .readOnly, options: [], permissions: []
    ))
    let decompression = try #require(ArchiveByteStream.decompressionStream(readingFrom: file))
    let decoder = try #require(ArchiveStream.decodeStream(readingFrom: decompression))
    var paths: [String] = []
    while let header = try decoder.readHeader() {
        if let path = header.entryPath { paths.append(path.string) }
    }
    try decoder.close()
    try decompression.close()
    try file.close()
    return paths
}

private func extractArchive(at archive: URL, to destination: URL) throws {
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let file = try #require(ArchiveByteStream.fileStream(
        path: FilePath(archive.path), mode: .readOnly, options: [], permissions: []
    ))
    let decompression = try #require(ArchiveByteStream.decompressionStream(readingFrom: file))
    let decoder = try #require(ArchiveStream.decodeStream(readingFrom: decompression))
    let extractor = try #require(ArchiveStream.extractStream(extractingTo: FilePath(destination.path)))
    _ = try ArchiveStream.process(readingFrom: decoder, writingTo: extractor)
    try extractor.close()
    try decoder.close()
    try decompression.close()
    try file.close()
}

private func isSafeRelativeArchivePath(_ path: String) -> Bool {
    guard !path.hasPrefix("/") else { return false }
    return !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
}

private func relativeRegularFileTree(at root: URL) throws -> [String] {
    let enumerator = try #require(FileManager.default.enumerator(
        at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
    ))
    let prefix = root.standardizedFileURL.path + "/"
    return try enumerator.compactMap { value -> String? in
        let url = try #require(value as? URL)
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return nil }
        return String(url.standardizedFileURL.path.dropFirst(prefix.count))
    }.sorted()
}
