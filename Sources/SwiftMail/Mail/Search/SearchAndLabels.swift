// SPDX-License-Identifier: MIT

import Foundation

extension NativeSwiftMailEngine {
    func searchContacts(query: String) async throws -> [Contact] {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return []
        }
        return try persistence.contacts(accountID: activeAccountID, query: query, limit: 20)
    }

    func cachedSearch(query: String, accountID: String) async throws -> [MailThread] {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            try persistence.searchThreadProjection(accountID: accountID, query: query, limit: 50)
        }
    }

    func searchThreads(query: String, pageToken: String?) async throws -> SearchPage {
        guard let activeAccountID = try persistence.activeAccountID() else {
            return SearchPage(threads: [], nextPageToken: nil)
        }
        return try await searchThreads(query: query, pageToken: pageToken, limit: Int.max, accountID: activeAccountID)
    }

    func searchThreads(query: String, pageToken: String?, limit: Int, accountID: String) async throws -> SearchPage {
        let account = try explicitAccount(id: accountID)
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return SearchPage(threads: [], nextPageToken: nil)
        }
        return try await withAccountWork(account) {
            try await syncEngine.searchThreads(
                query: query,
                pageToken: pageToken,
                limit: limit,
                account: account
            )
        }
    }

    func labels(accountID: String) async throws -> [GmailLabel] {
        let account = try explicitAccount(id: accountID)
        return try await withAccountWork(account) {
            let response = try await gmailServiceFactory(account).fetchLabels()
            return (response.labels ?? [])
                .compactMap { label -> GmailLabel? in
                    guard label.type == "user",
                          let id = label.identifier,
                          let name = label.name,
                          !id.isEmpty,
                          !name.isEmpty,
                          id.utf8.count <= 1_024,
                          name.utf8.count <= 4_096 else { return nil }
                    return GmailLabel(id: id, name: name)
                }
                .sorted {
                    let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                    return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
                }
                .prefix(10_000)
                .map { $0 }
        }
    }

    /// Fetches optional label chrome separately so the sidebar can publish the
    /// label list immediately instead of waiting on one detail request per row.
    func labelDetails(_ label: GmailLabel, accountID: String) async throws -> GmailLabel {
        let account = try explicitAccount(id: accountID)
        let details = try await withAccountWork(account) {
            try await gmailServiceFactory(account).fetchLabel(id: label.id)
        }
        let unreadCount = max(0, details.threadsUnread?.intValue ?? 0)
        let colorHex = details.color?.backgroundColor.flatMap { value -> String? in
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let digits = normalized.hasPrefix("#") ? String(normalized.dropFirst()) : normalized
            guard digits.count == 6, UInt64(digits, radix: 16) != nil else { return nil }
            return "#\(digits)"
        }
        let name = details.name.flatMap { $0.isEmpty ? nil : $0 } ?? label.name
        return GmailLabel(
            id: label.id,
            name: name,
            colorHex: colorHex,
            unreadThreadCount: unreadCount
        )
    }

    func createLabel(
        name: String,
        backgroundColor: String,
        textColor: String,
        accountID: String
    ) async throws -> GmailLabel {
        let account = try explicitAccount(id: accountID)
        let created = try await withAccountWork(account) {
            try await gmailServiceFactory(account).createLabel(
                name: name,
                backgroundColor: backgroundColor,
                textColor: textColor
            )
        }
        guard let id = created.identifier, !id.isEmpty else {
            throw SwiftMailExplicitOperationError.unsupported
        }
        return GmailLabel(
            id: id,
            name: created.name.flatMap { $0.isEmpty ? nil : $0 } ?? name,
            colorHex: created.color?.backgroundColor ?? backgroundColor,
            unreadThreadCount: max(0, created.threadsUnread?.intValue ?? 0)
        )
    }

    func updateLabelColor(
        _ label: GmailLabel,
        backgroundColor: String,
        textColor: String,
        accountID: String
    ) async throws -> GmailLabel {
        let account = try explicitAccount(id: accountID)
        let updated = try await withAccountWork(account) {
            try await gmailServiceFactory(account).updateLabelColor(
                id: label.id,
                backgroundColor: backgroundColor,
                textColor: textColor
            )
        }
        return GmailLabel(
            id: label.id,
            name: updated.name.flatMap { $0.isEmpty ? nil : $0 } ?? label.name,
            colorHex: updated.color?.backgroundColor ?? backgroundColor,
            unreadThreadCount: updated.threadsUnread.map { max(0, $0.intValue) }
                ?? label.unreadThreadCount
        )
    }

    func deleteLabel(_ label: GmailLabel, accountID: String) async throws {
        let account = try explicitAccount(id: accountID)
        try await withAccountWork(account) {
            try await gmailServiceFactory(account).deleteLabel(id: label.id)
        }
    }
}
