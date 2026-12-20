// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Outgoing Attachment Staging Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct OutgoingAttachmentStagingTests {
    @Test func stagingCopiesBytesIntoOpaqueAccountAndDraftScope() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OutgoingAttachmentStagingStore(
            rootURL: root,
            makeID: { "opaque-attachment" }
        )

        let manifest = try store.stage(
            Data("payload".utf8),
            filename: "../../secret/report.pdf",
            mimeType: "application/pdf\r\nX-Evil: yes",
            accountID: "account/A",
            draftID: "draft/one"
        )

        #expect(manifest.id == "opaque-attachment")
        #expect(manifest.filename == "report.pdf")
        #expect(manifest.mimeType == "application/octet-stream")
        #expect(manifest.byteCount == 7)
        #expect(try store.data(for: manifest, accountID: "account/A", draftID: "draft/one") == Data("payload".utf8))
        let stagedURL = try store.fileURL(for: manifest, accountID: "account/A", draftID: "draft/one")
        #expect(stagedURL.path.contains("secret") == false)
        #expect(stagedURL.path.contains("report.pdf") == false)
        #expect(stagedURL.path.contains("account/A") == false)
        #expect(stagedURL.path.contains("draft/one") == false)
        let values = try stagedURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        for directory in [root, stagedURL.deletingLastPathComponent(), stagedURL.deletingLastPathComponent().deletingLastPathComponent()] {
            #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        }
    }

    @Test func identicalOpaqueIDsRemainIsolatedByAccountAndDraft() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OutgoingAttachmentStagingStore(rootURL: root, makeID: { "same-id" })

        let first = try store.stage(Data("A".utf8), filename: "a.txt", mimeType: "text/plain", accountID: "A", draftID: "draft")
        let second = try store.stage(Data("B".utf8), filename: "b.txt", mimeType: "text/plain", accountID: "B", draftID: "draft")

        #expect(try store.data(for: first, accountID: "A", draftID: "draft") == Data("A".utf8))
        #expect(try store.data(for: second, accountID: "B", draftID: "draft") == Data("B".utf8))
        #expect(try store.data(for: first, accountID: "B", draftID: "draft") == Data("B".utf8))
        #expect(throws: OutgoingAttachmentError.self) {
            _ = try store.data(for: first, accountID: "B", draftID: "different-draft")
        }
    }

    @Test func aggregateSourcePolicyUsesOriginalBytesAndAllowsExactlyTwentyFiveMillion() throws {
        let allowed = [
            OutgoingAttachment(id: "a", filename: "a.bin", mimeType: "application/octet-stream", byteCount: 12_500_000),
            OutgoingAttachment(id: "b", filename: "b.bin", mimeType: "application/octet-stream", byteCount: 12_500_000),
        ]
        try OutgoingAttachmentPolicy.validateSourceBytes(allowed)

        let rejected = allowed + [
            OutgoingAttachment(id: "c", filename: "c.bin", mimeType: "application/octet-stream", byteCount: 1),
        ]
        #expect(throws: OutgoingAttachmentError.sourceLimitExceeded(actualBytes: 25_000_001)) {
            try OutgoingAttachmentPolicy.validateSourceBytes(rejected)
        }
    }

    @Test func sourcePolicyRejectsNegativeAndOverflowingManifestByteCountsAsCorrupt() throws {
        let negative = OutgoingAttachment(
            id: "negative",
            filename: "negative.bin",
            mimeType: "application/octet-stream",
            byteCount: -1
        )
        #expect(throws: OutgoingAttachmentError.corrupt) {
            try OutgoingAttachmentPolicy.validateSourceBytes([negative])
        }

        let overflowing = [
            OutgoingAttachment(
                id: "maximum",
                filename: "maximum.bin",
                mimeType: "application/octet-stream",
                byteCount: .max
            ),
            OutgoingAttachment(
                id: "one-more",
                filename: "one-more.bin",
                mimeType: "application/octet-stream",
                byteCount: 1
            ),
        ]
        #expect(throws: OutgoingAttachmentError.corrupt) {
            try OutgoingAttachmentPolicy.validateSourceBytes(overflowing)
        }
    }

    @Test func fileStagingRejectsActualOversizedSparseFileBeforeCopyAndBalancesSecurityScope() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        let source = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-oversized-\(UUID().uuidString).bin")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: source)
        }
        #expect(FileManager.default.createFile(atPath: source.path, contents: nil))
        let handle = try FileHandle(forWritingTo: source)
        try handle.truncate(atOffset: UInt64(OutgoingAttachmentPolicy.maximumSourceBytes + 1))
        try handle.close()
        let access = SecurityScopeCounter()
        let store = OutgoingAttachmentStagingStore(
            rootURL: root,
            makeID: { "must-not-publish" },
            startSecurityScopedAccess: { url in access.start(url); return true },
            stopSecurityScopedAccess: { access.stop($0) }
        )

        #expect(throws: OutgoingAttachmentError.sourceLimitExceeded(
            actualBytes: OutgoingAttachmentPolicy.maximumSourceBytes + 1
        )) {
            _ = try store.stage(
                fileURL: source,
                mimeType: "application/octet-stream",
                accountID: "A",
                draftID: "D"
            )
        }
        #expect(access.started == [source])
        #expect(access.stopped == [source])
        #expect(FileManager.default.fileExists(atPath: root.path) == false)
    }

    @Test func mimeTypeRequiresNonemptyRFC2045TypeAndSubtypeTokens() {
        #expect(OutgoingAttachmentStagingStore.safeMIMEType("text/plain") == "text/plain")
        for invalid in [
            "", "text", "text/", "/plain", "text//plain", "text /plain",
            "text/pl@in", "text/pla(in", "téxt/plain"
        ] {
            #expect(
                OutgoingAttachmentStagingStore.safeMIMEType(invalid) == "application/octet-stream",
                "Expected strict MIME fallback for \(invalid.debugDescription)"
            )
        }
    }

    @Test func corruptOrMissingStagedContentFailsLoudWithoutExposingPath() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OutgoingAttachmentStagingStore(rootURL: root, makeID: { "missing" })
        let manifest = OutgoingAttachment(id: "missing", filename: "file.bin", mimeType: "application/octet-stream", byteCount: 4)

        do {
            _ = try store.data(for: manifest, accountID: "A", draftID: "D")
            Issue.record("Expected unavailable staged attachment")
        } catch let error as OutgoingAttachmentError {
            #expect(error == .unavailable)
            #expect(error.localizedDescription.contains(root.path) == false)
        }
    }

    @Test func removeRejectsNonOpaqueIDsBeforeTouchingDisk() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OutgoingAttachmentStagingStore(rootURL: root)
        let invalid = OutgoingAttachment(
            id: "../not-opaque",
            filename: "file.bin",
            mimeType: "application/octet-stream",
            byteCount: 1
        )

        #expect(throws: OutgoingAttachmentError.unavailable) {
            try store.remove(invalid, accountID: "A", draftID: "D")
        }
    }

    @Test func discardingOneDraftScopeLeavesSiblingDraftIntact() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let ids = LockedIDSequence(["first", "second"])
        let store = OutgoingAttachmentStagingStore(rootURL: root, makeID: { ids.next() })
        let first = try store.stage(Data("A".utf8), filename: "a", mimeType: "text/plain", accountID: "A", draftID: "compose:new")
        let second = try store.stage(Data("B".utf8), filename: "b", mimeType: "text/plain", accountID: "A", draftID: "forward:1")

        try store.removeDraft(accountID: "A", draftID: "compose:new")

        #expect(throws: OutgoingAttachmentError.unavailable) {
            _ = try store.data(for: first, accountID: "A", draftID: "compose:new")
        }
        #expect(try store.data(for: second, accountID: "A", draftID: "forward:1") == Data("B".utf8))
    }

    @Test func securityScopeAccessIsBalancedOnSuccessAndFailure() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        let source = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-source-\(UUID().uuidString).txt")
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-source-dir-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: directory)
        }
        try Data("bytes".utf8).write(to: source)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let access = SecurityScopeCounter()
        let ids = LockedIDSequence(["success", "failure"])
        let store = OutgoingAttachmentStagingStore(
            rootURL: root,
            makeID: { ids.next() },
            startSecurityScopedAccess: { url in access.start(url); return true },
            stopSecurityScopedAccess: { access.stop($0) }
        )

        _ = try store.stage(fileURL: source, mimeType: "text/plain", accountID: "A", draftID: "D")
        #expect(throws: OutgoingAttachmentError.unavailable) {
            _ = try store.stage(fileURL: directory, mimeType: "text/plain", accountID: "A", draftID: "D")
        }

        #expect(access.started == [source, directory])
        #expect(access.stopped == [source, directory])
    }

    @Test func fileStagingAttemptsCloneBeforePublishingVerifiedPrivateCopy() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        let source = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-clone-source-\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: source)
        }
        let payload = Data("clone payload".utf8)
        try payload.write(to: source)
        let attempts = CloneAttemptRecorder()
        let store = OutgoingAttachmentStagingStore(
            rootURL: root,
            makeID: { "cloned" },
            cloneFile: { from, to in
                attempts.record(from: from, to: to)
                try FileManager.default.copyItem(at: from, to: to)
                return true
            }
        )

        let attachment = try store.stage(
            fileURL: source,
            mimeType: "text/plain",
            accountID: "A",
            draftID: "D"
        )
        let stagedURL = try store.fileURL(for: attachment, accountID: "A", draftID: "D")
        let attributes = try FileManager.default.attributesOfItem(atPath: stagedURL.path)

        #expect(attempts.sources == [source])
        #expect(attachment.byteCount == Int64(payload.count))
        #expect(try Data(contentsOf: stagedURL) == payload)
        #expect((attributes[.size] as? NSNumber)?.int64Value == Int64(payload.count))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try stagedURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    @Test func unsupportedCloneFallsBackToSynchronousFoundationCopy() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        let source = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-fallback-source-\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: source)
        }
        let payload = Data("fallback payload".utf8)
        try payload.write(to: source)
        let attempts = CloneAttemptRecorder()
        let store = OutgoingAttachmentStagingStore(
            rootURL: root,
            makeID: { "fallback" },
            cloneFile: { from, to in
                attempts.record(from: from, to: to)
                return false
            }
        )

        let attachment = try store.stage(
            fileURL: source,
            mimeType: "text/plain",
            accountID: "A",
            draftID: "D"
        )

        #expect(attempts.sources == [source])
        #expect(try store.data(for: attachment, accountID: "A", draftID: "D") == payload)
    }

    @Test func cloneSizeMismatchIsRejectedAndNeverPublished() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        let source = FileManager.default.temporaryDirectory
            .appending(path: "zenmail-mismatch-source-\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: source)
        }
        try Data("expected payload".utf8).write(to: source)
        let store = OutgoingAttachmentStagingStore(
            rootURL: root,
            makeID: { "mismatched" },
            cloneFile: { _, to in
                try Data("short".utf8).write(to: to)
                return true
            }
        )

        #expect(throws: OutgoingAttachmentError.corrupt) {
            _ = try store.stage(
                fileURL: source,
                mimeType: "text/plain",
                accountID: "A",
                draftID: "D"
            )
        }
        let regularFiles = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))?
            .compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true } ?? []
        #expect(regularFiles.isEmpty)
    }
}

private final class LockedIDSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String]

    init(_ values: [String]) { self.values = values }

    func next() -> String {
        lock.withLock { values.removeFirst() }
    }
}

private final class SecurityScopeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _started: [URL] = []
    private var _stopped: [URL] = []
    var started: [URL] { lock.withLock { _started } }
    var stopped: [URL] { lock.withLock { _stopped } }
    func start(_ url: URL) { lock.withLock { _started.append(url) } }
    func stop(_ url: URL) { lock.withLock { _stopped.append(url) } }
}

private final class CloneAttemptRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _sources: [URL] = []
    private var _destinations: [URL] = []
    var sources: [URL] { lock.withLock { _sources } }
    var destinations: [URL] { lock.withLock { _destinations } }
    func record(from source: URL, to destination: URL) {
        lock.withLock {
            _sources.append(source)
            _destinations.append(destination)
        }
    }
}
