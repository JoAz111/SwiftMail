// SPDX-License-Identifier: MIT
//
// This file defines the Diagnostic Payload Repository service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import CryptoKit
import Foundation

enum DiagnosticPayloadKind: String, Sendable {
    case diagnostic
}

struct DiagnosticRetentionPolicy: Sendable, Equatable {
    let maximumFileCount: Int
}

protocol DiagnosticPayloadReading: Sendable {
    func snapshot(into directory: URL) async throws -> [URL]
}

enum DiagnosticPayloadRepositoryError: Error, Equatable {
    case invalidJSON
}

/// Stores Apple diagnostic payloads independently of MetricKit's delivery window.
///
/// All enumeration, rotation, and snapshot work is actor-isolated so an export
/// cannot race a newly delivered diagnostic or expose files later mutated by
/// retention.
actor DiagnosticPayloadRepository: DiagnosticPayloadReading {
    private static let ownedFilenameExpression = try! NSRegularExpression(
        pattern: #"^diagnostic-\d{8}T\d{6}\.\d{3}Z-[0-9a-f]{64}\.json$"#
    )
    private static let ownedTemporaryFilenameExpression = try! NSRegularExpression(
        pattern: #"^\.diagnostic-write-[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\.tmp$"#
    )

    private let rootURL: URL
    private let retention: DiagnosticRetentionPolicy
    private let fileManager: FileManager

    init(
        rootURL: URL,
        retention: DiagnosticRetentionPolicy = .init(maximumFileCount: 20),
        fileManager: FileManager = .default
    ) {
        self.rootURL = rootURL
        self.retention = retention
        self.fileManager = fileManager
    }

    func persist(_ data: Data, kind: DiagnosticPayloadKind, receivedAt: Date) throws {
        try Self.validateJSON(data)
        try prepareRootDirectory()

        let fingerprint = Self.fingerprint(for: data)
        let existingFiles = try ownedFiles()
        guard !existingFiles.contains(where: { $0.lastPathComponent.hasSuffix("-\(fingerprint).json") }) else {
            return
        }

        let filename = "\(kind.rawValue)-\(Self.timestamp(receivedAt))-\(fingerprint).json"
        let destination = rootURL.appending(path: filename)
        let temporary = rootURL.appending(path: ".diagnostic-write-\(UUID().uuidString).tmp")

        defer { try? fileManager.removeItem(at: temporary) }
        try data.write(to: temporary, options: .atomic)
        try hardenFile(temporary)
        try fileManager.moveItem(at: temporary, to: destination)
        try hardenFile(destination)
        try rotateIfNeeded()
    }

    func snapshot(into directory: URL) throws -> [URL] {
        try prepareRootDirectory()
        try prepareDirectory(directory)

        return try ownedFiles().map { source in
            let destination = directory.appending(path: source.lastPathComponent)
            try fileManager.copyItem(at: source, to: destination)
            try hardenFile(destination)
            return destination
        }
    }

    func performMaintenance() throws {
        try prepareRootDirectory()
        try rotateIfNeeded()
    }

    private func rotateIfNeeded() throws {
        let files = try ownedFiles()
        let retainedCount = max(0, retention.maximumFileCount)
        guard files.count > retainedCount else { return }

        for file in files.prefix(files.count - retainedCount) {
            try fileManager.removeItem(at: file)
        }
    }

    private func ownedFiles() throws -> [URL] {
        try fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter(Self.isOwnedFile)
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func prepareDirectory(_ directory: URL) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o700))],
            ofItemAtPath: directory.path
        )
        try excludeFromBackup(directory)
    }

    private func prepareRootDirectory() throws {
        try prepareDirectory(rootURL)
        let contents = try fileManager.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey]
        )
        for file in contents where Self.isOwnedTemporaryFile(file) {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            try fileManager.removeItem(at: file)
        }
    }

    private func hardenFile(_ file: URL) throws {
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: file.path
        )
        try excludeFromBackup(file)
    }

    private func excludeFromBackup(_ url: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try mutableURL.setResourceValues(values)
    }

    private static func validateJSON(_ data: Data) throws {
        let value: Any
        do {
            value = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw DiagnosticPayloadRepositoryError.invalidJSON
        }
        guard value is [String: Any] || value is [Any] else {
            throw DiagnosticPayloadRepositoryError.invalidJSON
        }
    }

    private static func fingerprint(for data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS'Z'"
        return formatter.string(from: date)
    }

    private static func isOwnedFile(_ url: URL) -> Bool {
        let filename = url.lastPathComponent
        let range = NSRange(filename.startIndex..<filename.endIndex, in: filename)
        return ownedFilenameExpression.firstMatch(in: filename, range: range) != nil
    }

    private static func isOwnedTemporaryFile(_ url: URL) -> Bool {
        let filename = url.lastPathComponent
        let range = NSRange(filename.startIndex..<filename.endIndex, in: filename)
        return ownedTemporaryFilenameExpression.firstMatch(in: filename, range: range) != nil
    }
}
