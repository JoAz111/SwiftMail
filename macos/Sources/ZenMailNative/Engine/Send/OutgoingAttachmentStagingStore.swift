// SPDX-License-Identifier: MIT
//
// This file implements the native mail-engine Outgoing Attachment Staging Store layer. It handles deterministic parsing, transformation, synchronization, actions, drafts, or sending without owning SwiftUI presentation.

import Darwin
import Foundation

struct OutgoingAttachment: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let filename: String
    let mimeType: String
    let byteCount: Int64
}

enum OutgoingAttachmentError: Error, Equatable, LocalizedError, Sendable {
    case sourceLimitExceeded(actualBytes: Int64)
    case messageLimitExceeded(actualBytes: Int64)
    case unavailable
    case corrupt
    case alreadyExists

    var errorDescription: String? {
        switch self {
        case .sourceLimitExceeded:
            return "Attachments exceed Gmail's 25 MB limit. Remove one or more files and try again."
        case .messageLimitExceeded:
            return "The complete message is too large for Gmail. Remove an attachment and try again."
        case .unavailable:
            return "An attachment is no longer available. Remove it or try adding it again."
        case .corrupt:
            return "An attachment changed or could not be read. Remove it or try adding it again."
        case .alreadyExists:
            return "That attachment is already staged."
        }
    }
}

enum OutgoingAttachmentPolicy {
    static let maximumSourceBytes: Int64 = 25_000_000
    static let maximumMessageBytes: Int64 = 36_700_160

    static func validateSourceBytes(_ attachments: [OutgoingAttachment]) throws {
        var total: Int64 = 0
        for attachment in attachments {
            guard attachment.byteCount >= 0 else { throw OutgoingAttachmentError.corrupt }
            let addition = total.addingReportingOverflow(attachment.byteCount)
            guard !addition.overflow else { throw OutgoingAttachmentError.corrupt }
            total = addition.partialValue
        }
        guard total <= maximumSourceBytes else {
            throw OutgoingAttachmentError.sourceLimitExceeded(actualBytes: total)
        }
    }

    static func validateMessageBytes(_ byteCount: Int64) throws {
        guard byteCount >= 0 else { throw OutgoingAttachmentError.corrupt }
        guard byteCount <= maximumMessageBytes else {
            throw OutgoingAttachmentError.messageLimitExceeded(actualBytes: byteCount)
        }
    }
}

/// Owns immutable copies of outbound files. Manifests contain no external URL
/// or local path, so drafts remain safe to persist and survive sandbox grants.
final class OutgoingAttachmentStagingStore: @unchecked Sendable {
    private let rootURL: URL
    private let makeID: @Sendable () -> String
    private let fileManager: FileManager
    private let startSecurityScopedAccess: @Sendable (URL) -> Bool
    private let stopSecurityScopedAccess: @Sendable (URL) -> Void
    private let cloneFile: @Sendable (URL, URL) throws -> Bool

    init(
        rootURL: URL? = nil,
        makeID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() },
        startSecurityScopedAccess: @escaping @Sendable (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
        stopSecurityScopedAccess: @escaping @Sendable (URL) -> Void = { $0.stopAccessingSecurityScopedResource() },
        cloneFile: (@Sendable (URL, URL) throws -> Bool)? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        self.rootURL = rootURL ?? Self.defaultRoot(fileManager: fileManager)
        self.makeID = makeID
        self.startSecurityScopedAccess = startSecurityScopedAccess
        self.stopSecurityScopedAccess = stopSecurityScopedAccess
        if let cloneFile {
            self.cloneFile = cloneFile
        } else {
            self.cloneFile = { source, destination in
                try Self.cloneFileIfSupported(source, destination)
            }
        }
    }

    func stage(
        _ data: Data,
        filename: String,
        mimeType: String,
        accountID: String,
        draftID: String
    ) throws -> OutgoingAttachment {
        let manifest = OutgoingAttachment(
            id: makeID(),
            filename: Self.safeBasename(filename),
            mimeType: Self.safeMIMEType(mimeType),
            byteCount: Int64(data.count)
        )
        try OutgoingAttachmentPolicy.validateSourceBytes([manifest])
        try publish(manifest, accountID: accountID, draftID: draftID) { temporary in
            try data.write(to: temporary, options: .atomic)
        }
        return manifest
    }

    func stage(
        fileURL: URL,
        filename: String? = nil,
        mimeType: String,
        accountID: String,
        draftID: String,
        expectedByteCount: Int64? = nil
    ) throws -> OutgoingAttachment {
        let accessedSecurityScope = startSecurityScopedAccess(fileURL)
        defer {
            if accessedSecurityScope { stopSecurityScopedAccess(fileURL) }
        }
        let values: URLResourceValues
        do {
            values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        } catch {
            throw OutgoingAttachmentError.unavailable
        }
        guard values.isRegularFile == true, let fileSize = values.fileSize, fileSize >= 0 else {
            throw OutgoingAttachmentError.unavailable
        }
        let sourceByteCount = Int64(fileSize)
        if let expectedByteCount, sourceByteCount != expectedByteCount {
            throw OutgoingAttachmentError.corrupt
        }
        let manifest = OutgoingAttachment(
            id: makeID(),
            filename: Self.safeBasename(filename ?? fileURL.lastPathComponent),
            mimeType: Self.safeMIMEType(mimeType),
            // A cache caller supplies its metadata-derived size. publish()
            // verifies the copied file again, so a replacement after this
            // read cannot change the staged manifest silently.
            byteCount: expectedByteCount ?? sourceByteCount
        )
        try OutgoingAttachmentPolicy.validateSourceBytes([manifest])
        try publish(manifest, accountID: accountID, draftID: draftID) { temporary in
            if try !cloneFile(fileURL, temporary) {
                try fileManager.copyItem(at: fileURL, to: temporary)
            }
        }
        return manifest
    }

    func data(for attachment: OutgoingAttachment, accountID: String, draftID: String) throws -> Data {
        let url = try fileURL(for: attachment, accountID: accountID, draftID: draftID)
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
            throw OutgoingAttachmentError.unavailable
        }
        guard data.count == attachment.byteCount else { throw OutgoingAttachmentError.corrupt }
        return data
    }

    func fileURL(for attachment: OutgoingAttachment, accountID: String, draftID: String) throws -> URL {
        guard Self.isOpaqueID(attachment.id) else { throw OutgoingAttachmentError.unavailable }
        let url = scopedURL(accountID: accountID, draftID: draftID)
            .appending(path: attachment.id, directoryHint: .notDirectory)
        guard fileManager.fileExists(atPath: url.path) else { throw OutgoingAttachmentError.unavailable }
        return url
    }

    func remove(_ attachment: OutgoingAttachment, accountID: String, draftID: String) throws {
        guard Self.isOpaqueID(attachment.id) else { throw OutgoingAttachmentError.unavailable }
        let url = scopedURL(accountID: accountID, draftID: draftID)
            .appending(path: attachment.id, directoryHint: .notDirectory)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    func removeDraft(accountID: String, draftID: String) throws {
        let url = scopedURL(accountID: accountID, draftID: draftID)
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    func removeAccount(accountID: String) throws {
        let url = rootURL.appending(
            path: PrivateFilesystemScope.component(for: accountID),
            directoryHint: .isDirectory
        )
        guard fileManager.fileExists(atPath: url.path) else { return }
        try fileManager.removeItem(at: url)
    }

    private func scopedURL(accountID: String, draftID: String) -> URL {
        rootURL
            .appending(path: PrivateFilesystemScope.component(for: accountID), directoryHint: .isDirectory)
            .appending(path: PrivateFilesystemScope.component(for: draftID), directoryHint: .isDirectory)
    }

    private func createScopedDirectories(accountID: String, draftID: String) throws {
        let accountURL = rootURL.appending(
            path: PrivateFilesystemScope.component(for: accountID),
            directoryHint: .isDirectory
        )
        let draftURL = accountURL.appending(
            path: PrivateFilesystemScope.component(for: draftID),
            directoryHint: .isDirectory
        )
        for url in [rootURL, accountURL, draftURL] {
            try createDirectory(url)
        }
    }

    /// Writes to a private temporary name, verifies the immutable copy, then
    /// atomically publishes with a hard link that cannot replace an existing ID.
    private func publish(
        _ manifest: OutgoingAttachment,
        accountID: String,
        draftID: String,
        populate: (URL) throws -> Void
    ) throws {
        guard Self.isOpaqueID(manifest.id) else { throw OutgoingAttachmentError.unavailable }
        let destination = scopedURL(accountID: accountID, draftID: draftID)
            .appending(path: manifest.id, directoryHint: .notDirectory)
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw OutgoingAttachmentError.alreadyExists
        }
        try createScopedDirectories(accountID: accountID, draftID: draftID)
        let temporary = destination.deletingLastPathComponent()
            .appending(path: ".staging-\(UUID().uuidString)", directoryHint: .notDirectory)
        var published = false
        do {
            try populate(temporary)
            try verifyRegularFileSize(temporary, expected: manifest.byteCount)
            try PrivateFilesystemScope.protectPrivateFile(at: temporary, fileManager: fileManager)

            // clonefile(2) and copyItem create a private temporary object. The
            // hard-link is the only publication point and fails on ID collision.
            try fileManager.linkItem(at: temporary, to: destination)
            published = true
            try verifyRegularFileSize(destination, expected: manifest.byteCount)
            try PrivateFilesystemScope.protectPrivateFile(at: destination, fileManager: fileManager)
            try fileManager.removeItem(at: temporary)
        } catch {
            try? fileManager.removeItem(at: temporary)
            if published { try? fileManager.removeItem(at: destination) }
            if let error = error as? OutgoingAttachmentError { throw error }
            if fileManager.fileExists(atPath: destination.path) {
                throw OutgoingAttachmentError.alreadyExists
            }
            throw OutgoingAttachmentError.unavailable
        }
    }

    private func verifyRegularFileSize(_ url: URL, expected: Int64) throws {
        guard expected >= 0 else { throw OutgoingAttachmentError.corrupt }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true,
              let size = values.fileSize,
              Int64(size) == expected else {
            throw OutgoingAttachmentError.corrupt
        }
    }

    private func createDirectory(_ url: URL) throws {
        try PrivateFilesystemScope.createPrivateDirectory(at: url, fileManager: fileManager)
    }

    private static func defaultRoot(fileManager: FileManager) -> URL {
        let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return applicationSupport
            .appending(path: "ZenMail", directoryHint: .isDirectory)
            .appending(path: "OutgoingAttachments", directoryHint: .isDirectory)
    }

    static func safeBasename(_ raw: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let basename = normalized.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? "attachment"
        let cleaned = basename.unicodeScalars.map { scalar -> Character in
            if scalar.value == 0 || scalar.value < 0x20 || scalar.value == 0x7F || scalar == "\"" {
                return "_"
            }
            return Character(String(scalar))
        }
        let result = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty || result == "." || result == ".." ? "attachment" : result
    }

    static func safeMIMEType(_ raw: String) -> String {
        let components = raw.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 2,
              components.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy(Self.isMIMETokenScalar) }) else {
            return "application/octet-stream"
        }
        return raw
    }

    private static func isMIMETokenScalar(_ scalar: UnicodeScalar) -> Bool {
        guard scalar.isASCII, scalar.value >= 33, scalar.value <= 126 else { return false }
        return !CharacterSet(charactersIn: "()<>@,;:\\\"/[]?=").contains(scalar)
    }

    /// `clonefile` is atomic and copy-on-write on supporting macOS volumes.
    /// Its documented unsupported/cross-volume results are the only cases in
    /// which falling back to a synchronous Foundation copy is safe.
    private static func cloneFileIfSupported(_ source: URL, _ destination: URL) throws -> Bool {
        // CLONE_NOFOLLOW rejects a final-component symlink without rejecting
        // normal macOS paths that traverse system aliases such as `/var`.
        // The regular-file and copied-size checks on both sides remain the
        // authoritative defense against source changes during publication.
        if Darwin.clonefile(source.path, destination.path, UInt32(CLONE_NOFOLLOW)) == 0 {
            return true
        }
        let cloneError = errno
        if cloneError == ENOTSUP || cloneError == EXDEV {
            return false
        }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(cloneError))
    }

    private static func isOpaqueID(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_")).contains($0)
        }
    }
}
