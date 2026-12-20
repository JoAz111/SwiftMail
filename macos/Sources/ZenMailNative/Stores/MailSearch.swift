// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    /// Instant, local filter over the loaded threads (INSTANCY: shown while
    /// the Gmail-backed search is in flight).
    func localSearchMatches(_ query: String) -> [MailThread] {
        guard !query.isEmpty else { return threads }
        return threads.filter {
            $0.subject.localizedCaseInsensitiveContains(query)
                || $0.sender.localizedCaseInsensitiveContains(query)
                || $0.senderEmail.localizedCaseInsensitiveContains(query)
                || $0.snippet.localizedCaseInsensitiveContains(query)
        }
    }

    @MainActor
    func searchQueryChanged(to query: String) {
        searchGeneration &+= 1
        activeSearchQuery = query
        if remoteSearchQuery != query {
            remoteSearchQuery = nil
            remoteSearchResults = nil
            remoteSearchNextPageToken = nil
            searchPageLoadID = nil
        }
    }

    /// Remote results if they belong to this exact query, else nil.
    @MainActor
    func searchResults(for query: String) -> [MailThread]? {
        remoteSearchQuery == query ? remoteSearchResults : nil
    }

    /// The next cursor belongs to the exact query that produced it. Keeping
    /// that association in the store prevents delayed UI callbacks from
    /// paging a different account or search generation.
    @MainActor
    func searchNextPageToken(for query: String) -> String? {
        remoteSearchQuery == query ? remoteSearchNextPageToken : nil
    }

    /// A lazy stack can report its final row more than once while laying out.
    /// Coalesce those callbacks here so the view stays declarative and the
    /// same Gmail page is never requested concurrently.
    @MainActor
    func loadNextSearchPage(for query: String) async {
        guard searchPageLoadID == nil,
              let pageToken = searchNextPageToken(for: query)
        else { return }
        let loadID = UUID()
        searchPageLoadID = loadID
        defer {
            if searchPageLoadID == loadID {
                searchPageLoadID = nil
            }
        }
        _ = await runBackendSearch(query, pageToken: pageToken)
    }

    /// Recipient autocomplete for the compose fields. Fragments shorter than
    /// two characters would match half the mailbox, so they return nothing.
    func contactSuggestions(for token: String) async -> [Contact] {
        guard token.count >= 2 else { return [] }
        return (try? await engine.searchContacts(query: token)) ?? []
    }

    @MainActor
    func searchMailbox(_ query: String) async {
        guard !query.isEmpty, activeSearchQuery == query, let accountID = visibleAccountID else { return }
        guard !online else {
            _ = await runBackendSearch(query)
            return
        }
        let generation = searchGeneration
        guard let cached = try? await engine.cachedSearch(query: query, accountID: accountID),
              !Task.isCancelled, visibleAccountID == accountID, searchGeneration == generation,
              activeSearchQuery == query else { return }
        remoteSearchQuery = query
        remoteSearchResults = cached
        remoteSearchNextPageToken = nil
    }

    @MainActor
    func runBackendSearch(
        _ query: String,
        pageToken: String? = nil
    ) async -> MailOperationAdapterResult<SearchPage> {
        if let pageToken {
            guard activeSearchQuery == query,
                  remoteSearchQuery == query,
                  remoteSearchNextPageToken == pageToken
            else {
                return .localFailure(.staleRequest)
            }
        }
        activeSearchQuery = query
        searchGeneration &+= 1
        let generation = searchGeneration
        guard let accountID = visibleAccountID else { return .localFailure(.missingAccount) }
        guard !query.isEmpty else { return .localFailure(.emptyResource) }
        let requestID = uuid()
        let input = SearchMailInput(
            schemaVersion: 1,
            query: query,
            pageToken: pageToken,
            limit: 50
        )
        let envelope = await execute(
            id: "searchMail",
            input: input,
            accountID: accountID,
            requestID: requestID,
            scope: .mailboxReadOnly(accountID: accountID)
        )
        guard visibleAccountID == accountID else { return .localFailure(.staleAccount) }
        guard searchGeneration == generation, activeSearchQuery == query else {
            return .localFailure(.staleRequest)
        }
        guard case .success(_, .searchMail(let operationThreads, let nextPageToken)) = envelope.outcome else {
            if case .failure = envelope.outcome { return .executorFailure(envelope) }
            return .localFailure(.unexpectedOutput)
        }
        let page = SearchPage(
            threads: operationThreads.map(Self.mailThread(from:)),
            nextPageToken: nextPageToken
        )
        remoteSearchQuery = query
        if pageToken == nil {
            remoteSearchResults = page.threads
        } else {
            var merged = remoteSearchResults ?? []
            var seenThreadIDs = Set(merged.map(\.id))
            merged.append(contentsOf: page.threads.filter {
                seenThreadIDs.insert($0.id).inserted
            })
            remoteSearchResults = merged
        }
        remoteSearchNextPageToken = page.nextPageToken
        return .success(value: page, envelope: envelope)
    }

    /// Concatenated HTML of the opened thread's messages (real backend bodies),
    /// falling back to the thread's own preview HTML while messages load.
    var openedBodyHTML: String {
        let bodies = openedMessages.map(\.bodyHTML).filter { !$0.isEmpty }
        guard !bodies.isEmpty else { return openedThread?.bodyHTML ?? "" }
        return bodies.joined(separator: "\n<hr class=\"zen-msg-sep\"/>\n")
    }
}
