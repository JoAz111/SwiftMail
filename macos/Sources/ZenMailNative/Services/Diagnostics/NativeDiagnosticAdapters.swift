// SPDX-License-Identifier: MIT
//
// This file defines the Native Diagnostic Adapters service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import AppleArchive
import Foundation
import OSLog
import System

/// Reads only unified-log entries emitted by this running process.
///
/// `currentProcessIdentifier` deliberately avoids privileged system-log access.
/// It cannot recover entries from a process that has already terminated.
struct CurrentProcessDiagnosticLogReader: DiagnosticLogReading {
    func entries(since startDate: Date) throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let position = store.position(date: startDate)
        let predicate = NSPredicate(format: "subsystem == %@", ZenLog.subsystem)
        return try store.getEntries(with: [], at: position, matching: predicate).compactMap { entry in
            (entry as? OSLogEntryLog)?.composedMessage
        }
    }
}

enum NativeDiagnosticArchiveError: Error, Equatable {
    case invalidDestination
    case preparationFailed
    case fileStreamUnavailable
    case compressionStreamUnavailable
    case encoderStreamUnavailable
    case directoryWriteFailed
    case encoderCloseFailed
    case compressionCloseFailed
    case fileCloseFailed
    case securityFailed
    case publicationFailed
}

/// Synchronous lifecycle seam for the three nested AppleArchive streams.
///
/// The production implementation owns its native objects only for one
/// `writeArchive` call. They are never stored on the Sendable writer or carried
/// across an asynchronous boundary.
protocol DiagnosticArchiveStreamSession: AnyObject {
    func openFile(at url: URL) -> Bool
    func openCompression() -> Bool
    func openEncoder() -> Bool
    func writeDirectoryContents(from directory: URL, keySet: String) throws
    func closeEncoder() throws
    func closeCompression() throws
    func closeFile() throws
}

/// Sendable filesystem boundary for deterministic security and publication
/// failures without allowing native archive streams to escape their session.
protocol DiagnosticArchiveFileOperations: Sendable {
    func contentsOfDirectory(at directory: URL) throws -> [URL]
    func isRegularFile(at url: URL) throws -> Bool
    func removeItem(at url: URL) throws
    func setPrivatePermissions(at url: URL) throws
    func excludeFromBackup(_ url: URL) throws
    func publish(_ temporary: URL, to destination: URL) throws
}

struct FoundationDiagnosticArchiveFileOperations: DiagnosticArchiveFileOperations {
    func contentsOfDirectory(at directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    }

    func isRegularFile(at url: URL) throws -> Bool {
        try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular
    }

    func removeItem(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    func setPrivatePermissions(at url: URL) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: url.path
        )
    }

    func excludeFromBackup(_ url: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try mutableURL.setResourceValues(values)
    }

    func publish(_ temporary: URL, to destination: URL) throws {
        try FileManager.default.moveItem(at: temporary, to: destination)
    }
}

struct AppleArchiveDiagnosticWriter: DiagnosticArchiveWriting {
    private static let transactionLock = NSLock()
    private static let fieldKeySet = "TYP,PAT,DAT"
    private static let temporaryPrefix = ".diagnostics-write-"
    private static let temporarySuffix = ".aar.tmp"

    private let fileOperations: any DiagnosticArchiveFileOperations
    private let uniqueIdentifier: @Sendable () -> UUID
    private let sessionFactory: @Sendable () -> any DiagnosticArchiveStreamSession

    init(
        fileOperations: any DiagnosticArchiveFileOperations = FoundationDiagnosticArchiveFileOperations(),
        uniqueIdentifier: @escaping @Sendable () -> UUID = { UUID() },
        sessionFactory: @escaping @Sendable () -> any DiagnosticArchiveStreamSession = {
            NativeAppleArchiveStreamSession()
        }
    ) {
        self.fileOperations = fileOperations
        self.uniqueIdentifier = uniqueIdentifier
        self.sessionFactory = sessionFactory
    }

    func writeArchive(from directory: URL, to destination: URL) throws {
        Self.transactionLock.lock()
        defer { Self.transactionLock.unlock() }

        guard destination.pathExtension == "aar" else {
            throw NativeDiagnosticArchiveError.invalidDestination
        }

        let destinationDirectory = destination.deletingLastPathComponent()
        do {
            try removeStaleTemporaryArchives(in: destinationDirectory)
        } catch {
            throw NativeDiagnosticArchiveError.preparationFailed
        }

        let temporary = destinationDirectory.appending(
            path: ".diagnostics-write-\(uniqueIdentifier().uuidString).aar.tmp"
        )
        var published = false
        defer {
            if !published { try? fileOperations.removeItem(at: temporary) }
        }

        try runSession(sessionFactory(), source: directory, temporary: temporary)

        do {
            try fileOperations.setPrivatePermissions(at: temporary)
            try fileOperations.excludeFromBackup(temporary)
        } catch {
            throw NativeDiagnosticArchiveError.securityFailed
        }

        do {
            try fileOperations.publish(temporary, to: destination)
            published = true
        } catch {
            throw NativeDiagnosticArchiveError.publicationFailed
        }
    }

    private func runSession(
        _ session: any DiagnosticArchiveStreamSession,
        source: URL,
        temporary: URL
    ) throws {
        var firstError: NativeDiagnosticArchiveError?
        var fileOpened = false
        var compressionOpened = false
        var encoderOpened = false

        fileOpened = session.openFile(at: temporary)
        if !fileOpened {
            firstError = .fileStreamUnavailable
        } else {
            compressionOpened = session.openCompression()
            if !compressionOpened {
                firstError = .compressionStreamUnavailable
            } else {
                encoderOpened = session.openEncoder()
                if !encoderOpened {
                    firstError = .encoderStreamUnavailable
                } else {
                    do {
                        try session.writeDirectoryContents(from: source, keySet: Self.fieldKeySet)
                    } catch {
                        firstError = .directoryWriteFailed
                    }
                }
            }
        }

        if encoderOpened {
            do { try session.closeEncoder() }
            catch { if firstError == nil { firstError = .encoderCloseFailed } }
        }
        if compressionOpened {
            do { try session.closeCompression() }
            catch { if firstError == nil { firstError = .compressionCloseFailed } }
        }
        if fileOpened {
            do { try session.closeFile() }
            catch { if firstError == nil { firstError = .fileCloseFailed } }
        }

        if let firstError { throw firstError }
    }

    private func removeStaleTemporaryArchives(in directory: URL) throws {
        let candidates = try fileOperations.contentsOfDirectory(at: directory)
        for candidate in candidates {
            let name = candidate.lastPathComponent
            guard Self.isOwnedTemporaryName(name) else { continue }
            guard try fileOperations.isRegularFile(at: candidate) else { continue }
            try fileOperations.removeItem(at: candidate)
        }
    }

    private static func isOwnedTemporaryName(_ name: String) -> Bool {
        guard name.hasPrefix(temporaryPrefix), name.hasSuffix(temporarySuffix) else { return false }
        let identifierStart = name.index(name.startIndex, offsetBy: temporaryPrefix.count)
        let identifierEnd = name.index(name.endIndex, offsetBy: -temporarySuffix.count)
        let identifier = String(name[identifierStart..<identifierEnd])
        return identifier.count == 36 && UUID(uuidString: identifier) != nil
    }
}

private final class NativeAppleArchiveStreamSession: DiagnosticArchiveStreamSession {
    private var fileStream: ArchiveByteStream?
    private var compressionStream: ArchiveByteStream?
    private var encoderStream: ArchiveStream?

    func openFile(at url: URL) -> Bool {
        fileStream = ArchiveByteStream.fileStream(
            path: FilePath(url.path),
            mode: .writeOnly,
            options: [.create, .truncate],
            permissions: .ownerReadWrite
        )
        return fileStream != nil
    }

    func openCompression() -> Bool {
        guard let fileStream else { return false }
        compressionStream = ArchiveByteStream.compressionStream(using: .lzfse, writingTo: fileStream)
        return compressionStream != nil
    }

    func openEncoder() -> Bool {
        guard let compressionStream else { return false }
        encoderStream = ArchiveStream.encodeStream(writingTo: compressionStream)
        return encoderStream != nil
    }

    func writeDirectoryContents(from directory: URL, keySet: String) throws {
        guard let encoderStream,
              let fieldKeySet = ArchiveHeader.FieldKeySet("TYP,PAT,DAT"),
              keySet == "TYP,PAT,DAT"
        else { throw ArchiveError.invalidValue }
        try encoderStream.writeDirectoryContents(
            archiveFrom: FilePath(directory.path),
            keySet: fieldKeySet
        )
    }

    func closeEncoder() throws {
        defer { encoderStream = nil }
        try encoderStream?.close()
    }

    func closeCompression() throws {
        defer { compressionStream = nil }
        try compressionStream?.close()
    }

    func closeFile() throws {
        defer { fileStream = nil }
        try fileStream?.close()
    }
}
