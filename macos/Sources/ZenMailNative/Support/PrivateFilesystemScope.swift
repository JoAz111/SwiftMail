// SPDX-License-Identifier: MIT
//
// This file provides shared Private Filesystem Scope helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import CryptoKit
import Foundation

/// Produces stable, non-reversible directory components and applies the
/// on-disk policy shared by private, app-managed mail files.
enum PrivateFilesystemScope {
    static func component(for value: String) -> String {
        SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// Creates or repairs a directory whose contents must stay private to the
    /// current user and do not belong in backups.
    static func createPrivateDirectory(at url: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        try excludeFromBackupAndVerify(url)
    }

    /// File writes may replace the underlying item, resetting its attributes.
    /// Apply privacy and cache metadata only after the final file is published.
    static func protectPrivateFile(at url: URL, fileManager: FileManager = .default) throws {
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try excludeFromBackupAndVerify(url)
    }

    private static func excludeFromBackupAndVerify(_ url: URL) throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = url
        try mutableURL.setResourceValues(values)
        guard try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
            throw PrivateFilesystemScopeError.backupExclusionFailed
        }
    }
}

private enum PrivateFilesystemScopeError: Error {
    case backupExclusionFailed
}
