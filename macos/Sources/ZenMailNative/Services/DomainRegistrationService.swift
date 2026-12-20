// SPDX-License-Identifier: MIT
//
// This file defines the Domain Registration Service service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import Foundation

protocol DomainRegistrationProviding: Sendable {
    func registrationDate(for domain: String) async -> Date?
}

struct DomainRegistrationHTTPResponse: Sendable {
    let statusCode: Int
    let body: Data
    var etag: String? = nil
}

protocol DomainRegistrationHTTPTransport: Sendable {
    func get(_ url: URL, accept: String, ifNoneMatch: String?) async throws -> DomainRegistrationHTTPResponse
}

struct URLSessionDomainRegistrationHTTPTransport: DomainRegistrationHTTPTransport {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func get(_ url: URL, accept: String, ifNoneMatch: String?) async throws -> DomainRegistrationHTTPResponse {
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.httpMethod = "GET"
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("SwiftMail Shield/1", forHTTPHeaderField: "User-Agent")
        if let ifNoneMatch {
            // The service owns revalidation; bypass URLCache so a 304 reaches
            // it instead of being answered from a cache entry it never sees.
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
        }
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw DomainRegistrationServiceError.invalidResponse
        }
        return DomainRegistrationHTTPResponse(
            statusCode: httpResponse.statusCode,
            body: data,
            etag: httpResponse.value(forHTTPHeaderField: "ETag")
        )
    }
}

enum DomainRegistrationServiceError: Error {
    case invalidResponse
}

/// Resolves authoritative RDAP endpoints from IANA's bootstrap registry and
/// caches immutable domain creation dates. Only the sender's registrable
/// domain is transmitted; message content and email addresses never leave the
/// device.
///
/// The bootstrap (1-day TTL, revalidated by ETag) and positive registration
/// dates persist in a private JSON file in Caches, so a relaunch doesn't
/// re-ask the network. Misses stay in memory with a 15-minute backoff.
actor DomainRegistrationService: DomainRegistrationProviding {
    static let shared = DomainRegistrationService()

    private static let bootstrapURL = URL(
        string: "https://data.iana.org/rdap/dns.json"
    )!
    /// IANA serves dns.json with `Cache-Control: max-age=86400`.
    private static let bootstrapTTL: TimeInterval = 24 * 60 * 60
    private let transport: any DomainRegistrationHTTPTransport
    private let cacheURL: URL?
    private let now: @Sendable () -> Date
    private var cache = DomainRegistrationCacheFile()
    private var hasLoadedCache = false
    private var bootstrapFetch: Task<[String: URL], any Error>?
    private var unavailableUntil: [String: Date] = [:]

    init(
        transport: any DomainRegistrationHTTPTransport = URLSessionDomainRegistrationHTTPTransport(),
        cacheURL: URL? = DomainRegistrationService.defaultCacheURL(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.cacheURL = cacheURL
        self.now = now
    }

    static func defaultCacheURL() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ZenMail", isDirectory: true)
            .appendingPathComponent("domain-registration.json", isDirectory: false)
    }

    func registrationDate(for domain: String) async -> Date? {
        guard let normalized = MailShieldDomain.registrableDomain(domain) else { return nil }
        loadCacheIfNeeded()
        if let cached = cache.registrationDates[normalized] { return cached }
        if let retryAfter = unavailableUntil[normalized], retryAfter > now() { return nil }

        do {
            guard let endpoint = try await endpoint(for: normalized) else {
                markTemporarilyUnavailable(normalized)
                return nil
            }
            let url = endpoint
                .appendingPathComponent("domain", isDirectory: true)
                .appendingPathComponent(normalized, isDirectory: false)
            let response = try await transport.get(url, accept: "application/rdap+json", ifNoneMatch: nil)
            guard response.statusCode == 200,
                  let date = Self.registrationDate(fromRDAP: response.body)
            else {
                markTemporarilyUnavailable(normalized)
                return nil
            }
            cache.registrationDates[normalized] = date
            unavailableUntil.removeValue(forKey: normalized)
            persistCache()
            return date
        } catch {
            markTemporarilyUnavailable(normalized)
            return nil
        }
    }

    private func endpoint(for domain: String) async throws -> URL? {
        let endpoints: [String: URL]
        if let bootstrap = cache.bootstrap,
           now().timeIntervalSince(bootstrap.fetchedAt) < Self.bootstrapTTL {
            endpoints = bootstrap.endpoints
        } else if let bootstrapFetch {
            endpoints = try await bootstrapFetch.value
        } else {
            // Single-flight: lookups that arrive while this is suspended await
            // the same task instead of each fetching the registry.
            let fetch = Task { try await self.refreshBootstrap() }
            bootstrapFetch = fetch
            defer { bootstrapFetch = nil }
            endpoints = try await fetch.value
        }
        let tld = domain.split(separator: ".").last.map(String.init) ?? ""
        return endpoints[tld]
    }

    private func refreshBootstrap() async throws -> [String: URL] {
        let stale = cache.bootstrap
        let response = try await transport.get(
            Self.bootstrapURL,
            accept: "application/json",
            ifNoneMatch: stale?.etag
        )
        let fetchedAt = now()
        if response.statusCode == 304, var stale {
            stale.fetchedAt = fetchedAt
            cache.bootstrap = stale
            persistCache()
            return stale.endpoints
        }
        guard response.statusCode == 200 else {
            throw DomainRegistrationServiceError.invalidResponse
        }
        let endpoints = Self.endpoints(fromBootstrap: response.body)
        cache.bootstrap = DomainRegistrationCacheFile.Bootstrap(
            fetchedAt: fetchedAt,
            etag: response.etag,
            endpoints: endpoints
        )
        persistCache()
        return endpoints
    }

    private func markTemporarilyUnavailable(_ domain: String) {
        unavailableUntil[domain] = now().addingTimeInterval(15 * 60)
    }

    /// A missing or unreadable file starts empty; the next write replaces it.
    private func loadCacheIfNeeded() {
        guard !hasLoadedCache else { return }
        hasLoadedCache = true
        guard let cacheURL,
              let data = try? Data(contentsOf: cacheURL),
              let decoded = try? JSONDecoder().decode(DomainRegistrationCacheFile.self, from: data),
              decoded.version == DomainRegistrationCacheFile.currentVersion
        else { return }
        cache = decoded
    }

    private func persistCache() {
        guard let cacheURL else { return }
        do {
            try PrivateFilesystemScope.createPrivateDirectory(at: cacheURL.deletingLastPathComponent())
            try JSONEncoder().encode(cache).write(to: cacheURL, options: .atomic)
            try PrivateFilesystemScope.protectPrivateFile(at: cacheURL)
        } catch {
            ZenLog.render.error("Shield domain registration cache write failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    static func endpoints(fromBootstrap data: Data) -> [String: URL] {
        guard let bootstrap = try? JSONDecoder().decode(RDAPBootstrap.self, from: data) else {
            return [:]
        }
        var endpoints: [String: URL] = [:]
        for service in bootstrap.services where service.count >= 2 {
            guard let rawURL = service[1].first,
                  let url = URL(string: rawURL)
            else { continue }
            for tld in service[0] {
                endpoints[tld.lowercased()] = url
            }
        }
        return endpoints
    }

    static func registrationDate(fromRDAP data: Data) -> Date? {
        guard let response = try? JSONDecoder().decode(RDAPDomainResponse.self, from: data),
              let value = response.events.first(where: {
                  $0.eventAction.caseInsensitiveCompare("registration") == .orderedSame
              })?.eventDate
        else { return nil }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        return ISO8601DateFormatter().date(from: value)
    }
}

private struct DomainRegistrationCacheFile: Codable {
    static let currentVersion = 1

    struct Bootstrap: Codable {
        var fetchedAt: Date
        var etag: String?
        var endpoints: [String: URL]
    }

    var version = Self.currentVersion
    var bootstrap: Bootstrap?
    var registrationDates: [String: Date] = [:]
}

private struct RDAPBootstrap: Decodable {
    let services: [[[String]]]
}

private struct RDAPDomainResponse: Decodable {
    struct Event: Decodable {
        let eventAction: String
        let eventDate: String
    }

    let events: [Event]
}
