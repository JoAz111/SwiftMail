// SPDX-License-Identifier: MIT

import CoreServices
import Foundation

struct AttachmentFileStore: Sendable {
    let cacheDirectory: URL
    let downloadsDirectory: URL

    static func defaultStore() -> AttachmentFileStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return AttachmentFileStore(
            cacheDirectory: support.appending(path: "SwiftMail/Attachments"),
            downloadsDirectory: downloads
        )
    }

    func writeCache(
        _ data: Data,
        accountID: String,
        messageID: String,
        attachmentID: String,
        filename: String
    ) throws -> String {
        let url = cacheURL(
            accountID: accountID,
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename
        )
        let fileManager = FileManager.default
        try PrivateFilesystemScope.createPrivateDirectory(
            at: url.deletingLastPathComponent(),
            fileManager: fileManager
        )
        try data.write(to: url, options: .atomic)
        do {
            try PrivateFilesystemScope.protectPrivateFile(at: url, fileManager: fileManager)
            try quarantine(url)
        } catch {
            try? fileManager.removeItem(at: url)
            throw error
        }
        return url.path
    }

    /// Returns a verified cache hit for click-to-open after ensuring older
    /// cache entries also carry current email-attachment provenance.
    func reusableCachedFilePath(
        accountID: String,
        messageID: String,
        attachmentID: String,
        filename: String,
        expectedByteCount: Int64
    ) throws -> String? {
        guard let url = cachedFileURL(
            accountID: accountID,
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename,
            expectedByteCount: expectedByteCount
        ) else { return nil }
        do {
            let values = try url.resourceValues(forKeys: [.quarantinePropertiesKey])
            if values.quarantineProperties == nil {
                try quarantine(url)
            }
            return url.path
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    func cachedFileURL(
        accountID: String,
        messageID: String,
        attachmentID: String,
        filename: String,
        expectedByteCount: Int64
    ) -> URL? {
        guard expectedByteCount >= 0 else { return nil }
        let url = cacheURL(
            accountID: accountID,
            messageID: messageID,
            attachmentID: attachmentID,
            filename: filename
        )
        // `isRegularFile` explicitly excludes directories and symbolic links.
        // The staging clone independently uses CLONE_NOFOLLOW to close the
        // final-component race between validation and the clone operation.
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              Int64(size) == expectedByteCount else {
            return nil
        }
        return url
    }

    func writeDownload(_ data: Data, filename: String) throws -> String {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        let url = uniqueDownloadURL(for: filename)
        try data.write(to: url, options: .atomic)
        do {
            try quarantine(url)
        } catch {
            try? fileManager.removeItem(at: url)
            throw error
        }
        return url.path
    }

    /// Deletes regular cache files older than `cutoff`. Directory entries and
    /// symbolic links are never treated as cached attachment bytes.
    func pruneCache(olderThan cutoff: Date) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: cacheDirectory.path) else { return }
        let keys: Set<URLResourceKey> = [
            .contentModificationDateKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
        ]
        guard let enumerator = fileManager.enumerator(
            at: cacheDirectory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants]
        ) else { return }

        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  let modified = values.contentModificationDate,
                  modified < cutoff
            else { continue }
            try fileManager.removeItem(at: url)
        }
    }

    private func uniqueDownloadURL(for filename: String) -> URL {
        let basename = safeBasename(filename)
        let first = downloadsDirectory.appending(path: basename)
        guard FileManager.default.fileExists(atPath: first.path) else { return first }

        let ext = first.pathExtension
        let stem = first.deletingPathExtension().lastPathComponent
        var index = 2
        while true {
            let name = ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
            let candidate = downloadsDirectory.appending(path: name)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }

    private func quarantine(_ url: URL) throws {
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeEmailAttachment,
            kLSQuarantineAgentNameKey as String: "SwiftMail",
        ]
        var mutableURL = url
        do {
            try mutableURL.setResourceValues(values)
        } catch let error as NSError {
            throw AttachmentFileStoreError.quarantineFailed(error.code)
        }
    }

    private func safeBasename(_ filename: String) -> String {
        let raw = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || raw == "." || raw == ".." || raw.hasSuffix("/") {
            return "attachment"
        }
        let basename = URL(fileURLWithPath: filename).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return basename.isEmpty || basename == "." || basename == ".." ? "attachment" : basename
    }

    private func cacheExtension(_ filename: String) -> String? {
        let rawExtension = URL(fileURLWithPath: safeBasename(filename)).pathExtension
        let safeBytes = rawExtension.utf8.filter { byte in
            switch byte {
            case 45, 48...57, 65...90, 95, 97...122:
                true
            default:
                false
            }
        }
        let pathExtension = String(decoding: safeBytes.prefix(32), as: UTF8.self)
        return pathExtension.isEmpty ? nil : pathExtension
    }

    func removePreviews(accountID: String) throws {
        let folder = cacheDirectory.appending(path: PrivateFilesystemScope.component(for: accountID))
        do { try FileManager.default.removeItem(at: folder) }
        catch CocoaError.fileNoSuchFile { }
    }

    private func cacheURL(accountID: String, messageID: String, attachmentID: String, filename: String) -> URL {
        let accountDirectory = cacheDirectory.appending(
            path: PrivateFilesystemScope.component(for: accountID),
            directoryHint: .isDirectory
        )
        // Gmail attachment identifiers can exceed 400 bytes. Hash the remote
        // identity so the cache file always fits macOS's 255-byte name limit,
        // while retaining a short extension so Quick Look can infer the type.
        let identity = PrivateFilesystemScope.component(
            for: "\(messageID)\u{0}\(attachmentID)"
        )
        let name = cacheExtension(filename).map { "\(identity).\($0)" } ?? identity
        return accountDirectory.appending(path: name, directoryHint: .notDirectory)
    }
}

enum AttachmentFileStoreError: Error, Equatable {
    case quarantineFailed(Int)
}

enum AttachmentRepairError: Error, Equatable, Sendable {
    case noMatch
    case ambiguous
    case emptyFreshID
    case unchangedID
}

extension AttachmentRepairError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .noMatch: "Attachment repair found no matching MIME part."
        case .ambiguous: "Attachment repair found multiple matching MIME parts."
        case .emptyFreshID: "Attachment repair found an empty attachment identifier."
        case .unchangedID: "Attachment repair found only the stale attachment identifier."
        }
    }
}
