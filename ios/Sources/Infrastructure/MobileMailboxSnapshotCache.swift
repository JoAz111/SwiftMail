import CryptoKit
import Foundation
import ZenMailCore

/// Rebuildable, account-scoped inbox cache. OAuth credentials remain in the
/// Keychain; this file contains only the bounded mailbox projection needed for
/// an instant cold launch.
actor MobileMailboxSnapshotCache {
    private let directory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(fileManager: FileManager = .default) {
        let applicationSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory
        directory = applicationSupport
            .appendingPathComponent("ZenMail", isDirectory: true)
            .appendingPathComponent("MailboxSnapshots", isDirectory: true)
    }

    func load(accountID: MailAccountID) -> MailboxSnapshot? {
        let url = fileURL(accountID: accountID)
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? decoder.decode(
                  MailboxSnapshot.self,
                  from: data
              ),
              snapshot.accountID == accountID,
              snapshot.hasConsistentAccountScope
        else {
            return nil
        }
        return snapshot
    }

    func save(_ snapshot: MailboxSnapshot) throws {
        guard snapshot.hasConsistentAccountScope else {
            throw MobileMailboxCacheError.inconsistentAccount
        }

        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [
                .protectionKey:
                    FileProtectionType.completeUntilFirstUserAuthentication,
            ]
        )
        let data = try encoder.encode(snapshot)
        try data.write(to: fileURL(accountID: snapshot.accountID), options: .atomic)
        try? FileManager.default.setAttributes(
            [
                .protectionKey:
                    FileProtectionType.completeUntilFirstUserAuthentication,
            ],
            ofItemAtPath: fileURL(accountID: snapshot.accountID).path
        )
    }

    private func fileURL(accountID: MailAccountID) -> URL {
        let digest = SHA256.hash(data: Data(accountID.rawValue.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return directory.appendingPathComponent("\(digest).json")
    }
}

actor CachingMailboxService: MailboxServing {
    private let remote: any MailboxServing
    private let cache: MobileMailboxSnapshotCache

    init(
        remote: any MailboxServing,
        cache: MobileMailboxSnapshotCache
    ) {
        self.remote = remote
        self.cache = cache
    }

    func fetchInbox() async throws -> MailboxSnapshot {
        let snapshot = try await remote.fetchInbox()
        try await cache.save(snapshot)
        return snapshot
    }

    func perform(_ operation: MailOperation) async throws {
        try await remote.perform(operation)
    }
}

private enum MobileMailboxCacheError: LocalizedError {
    case inconsistentAccount

    var errorDescription: String? {
        "The mailbox snapshot contains data from another account."
    }
}
