// SPDX-License-Identifier: MIT
//
// This file contains executable tests for the persisted RDAP cache behind ZenMail Shield's domain-age
// signal. Registration dates never change and IANA's bootstrap registry changes rarely, so a relaunch
// must not re-ask the network for either; concurrent lookups must share one bootstrap fetch.

import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct DomainRegistrationCacheTests {
    @Test func relaunchedServiceMakesNoRequestsForKnownDomains() async throws {
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cacheURL = directory.appending(path: "domain-registration.json")

        let firstTransport = FakeRDAPTransport()
        let first = DomainRegistrationService(transport: firstTransport, cacheURL: cacheURL)
        let firstDate = await first.registrationDate(for: "example.com")
        #expect(firstDate == FakeRDAPTransport.exampleDate)
        #expect(await firstTransport.bootstrapRequests.count == 1)
        #expect(await firstTransport.rdapDomains == ["example.com"])

        let relaunchTransport = FakeRDAPTransport()
        let relaunched = DomainRegistrationService(transport: relaunchTransport, cacheURL: cacheURL)
        let relaunchedDate = await relaunched.registrationDate(for: "mail.example.com")

        #expect(relaunchedDate == FakeRDAPTransport.exampleDate)
        #expect(await relaunchTransport.bootstrapRequests.isEmpty)
        #expect(await relaunchTransport.rdapDomains.isEmpty)
    }

    /// The cache is keyed by registrable domain: a known domain must never
    /// answer for a different one, and a fresh persisted bootstrap still
    /// routes the unknown domain without refetching IANA.
    @Test func persistedEntriesAreScopedPerDomain() async throws {
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cacheURL = directory.appending(path: "domain-registration.json")

        _ = await DomainRegistrationService(transport: FakeRDAPTransport(), cacheURL: cacheURL)
            .registrationDate(for: "example.com")

        let transport = FakeRDAPTransport()
        let relaunched = DomainRegistrationService(transport: transport, cacheURL: cacheURL)
        let other = await relaunched.registrationDate(for: "other.org")

        #expect(other == FakeRDAPTransport.otherDate)
        #expect(await transport.bootstrapRequests.isEmpty)
        #expect(await transport.rdapDomains == ["other.org"])
    }

    /// IANA serves the registry with `max-age=86400` and an ETag. After a day
    /// the service revalidates; a 304 keeps the persisted endpoints and resets
    /// the clock so the next launch doesn't revalidate again.
    @Test func expiredBootstrapRevalidatesWithETagAndHonorsNotModified() async throws {
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cacheURL = directory.appending(path: "domain-registration.json")
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        _ = await DomainRegistrationService(
            transport: FakeRDAPTransport(),
            cacheURL: cacheURL,
            now: { start }
        ).registrationDate(for: "example.com")

        let later = start.addingTimeInterval(25 * 60 * 60)
        let revalidating = FakeRDAPTransport(bootstrapStatus: 304)
        let afterExpiry = await DomainRegistrationService(
            transport: revalidating,
            cacheURL: cacheURL,
            now: { later }
        ).registrationDate(for: "other.org")

        #expect(afterExpiry == FakeRDAPTransport.otherDate)
        #expect(await revalidating.bootstrapRequests == [FakeRDAPTransport.etag])

        let next = FakeRDAPTransport()
        _ = await DomainRegistrationService(
            transport: next,
            cacheURL: cacheURL,
            now: { later.addingTimeInterval(60) }
        ).registrationDate(for: "third.com")
        #expect(await next.bootstrapRequests.isEmpty)
        #expect(await next.rdapDomains == ["third.com"])
    }

    @Test func bootstrapWithinTTLIsNotRefetched() async throws {
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cacheURL = directory.appending(path: "domain-registration.json")
        let start = Date(timeIntervalSince1970: 1_800_000_000)

        _ = await DomainRegistrationService(
            transport: FakeRDAPTransport(),
            cacheURL: cacheURL,
            now: { start }
        ).registrationDate(for: "example.com")

        let transport = FakeRDAPTransport()
        _ = await DomainRegistrationService(
            transport: transport,
            cacheURL: cacheURL,
            now: { start.addingTimeInterval(23 * 60 * 60) }
        ).registrationDate(for: "other.org")

        #expect(await transport.bootstrapRequests.isEmpty)
    }

    /// Opening a thread looks up several sender/link domains at once; actor
    /// reentrancy used to let every one of them fetch the registry.
    @Test func concurrentLookupsShareOneBootstrapFetch() async throws {
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = FakeRDAPTransport(bootstrapDelay: .milliseconds(100))
        let service = DomainRegistrationService(
            transport: transport,
            cacheURL: directory.appending(path: "domain-registration.json")
        )

        let dates = await withTaskGroup(of: Date?.self) { group in
            for domain in ["example.com", "other.org", "third.com", "fourth.com", "fifth.com"] {
                group.addTask { await service.registrationDate(for: domain) }
            }
            var dates: [Date?] = []
            for await date in group { dates.append(date) }
            return dates
        }

        #expect(dates.allSatisfy { $0 != nil })
        #expect(await transport.bootstrapRequests.count == 1)
    }

    @Test func corruptCacheFileIsIgnoredAndRebuilt() async throws {
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cacheURL = directory.appending(path: "domain-registration.json")
        try Data("{not json".utf8).write(to: cacheURL)

        let transport = FakeRDAPTransport()
        let date = await DomainRegistrationService(transport: transport, cacheURL: cacheURL)
            .registrationDate(for: "example.com")
        #expect(date == FakeRDAPTransport.exampleDate)
        #expect(await transport.bootstrapRequests.count == 1)

        let relaunchTransport = FakeRDAPTransport()
        let relaunched = await DomainRegistrationService(transport: relaunchTransport, cacheURL: cacheURL)
            .registrationDate(for: "example.com")
        #expect(relaunched == FakeRDAPTransport.exampleDate)
        #expect(await relaunchTransport.bootstrapRequests.isEmpty)
        #expect(await relaunchTransport.rdapDomains.isEmpty)
    }

    /// Misses keep the existing 15-minute in-memory backoff and are never
    /// persisted, so a transient RDAP failure can't hide a domain's age forever.
    @Test func unavailableDomainsBackOffInMemoryButAreRetriedAfterRelaunch() async throws {
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cacheURL = directory.appending(path: "domain-registration.json")

        let transport = FakeRDAPTransport(missingDomains: ["missing.com"])
        let service = DomainRegistrationService(transport: transport, cacheURL: cacheURL)
        #expect(await service.registrationDate(for: "missing.com") == nil)
        #expect(await service.registrationDate(for: "missing.com") == nil)
        #expect(await transport.rdapDomains == ["missing.com"])

        let relaunchTransport = FakeRDAPTransport()
        let relaunched = await DomainRegistrationService(transport: relaunchTransport, cacheURL: cacheURL)
            .registrationDate(for: "missing.com")
        #expect(relaunched == FakeRDAPTransport.missingRecoveredDate)
        #expect(await relaunchTransport.rdapDomains == ["missing.com"])
    }

    @Test func cacheFileIsPrivateToTheUser() async throws {
        let directory = try makeCacheDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cacheDirectory = directory.appending(path: "ZenMail", directoryHint: .isDirectory)
        let cacheURL = cacheDirectory.appending(path: "domain-registration.json")

        _ = await DomainRegistrationService(transport: FakeRDAPTransport(), cacheURL: cacheURL)
            .registrationDate(for: "example.com")

        let fileAttributes = try FileManager.default.attributesOfItem(atPath: cacheURL.path)
        let directoryAttributes = try FileManager.default.attributesOfItem(atPath: cacheDirectory.path)
        #expect((fileAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect((directoryAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }
}

// MARK: - Fixtures

private actor FakeRDAPTransport: DomainRegistrationHTTPTransport {
    static let etag = #"W/"11637-65b9e4651f2c0-br""#
    static let exampleDate = ISO8601DateFormatter().date(from: "1995-08-14T04:00:00Z")!
    static let otherDate = ISO8601DateFormatter().date(from: "2001-01-01T00:00:00Z")!
    static let missingRecoveredDate = ISO8601DateFormatter().date(from: "2010-05-05T00:00:00Z")!

    /// If-None-Match value sent with each bootstrap request (nil when absent).
    private(set) var bootstrapRequests: [String?] = []
    private(set) var rdapDomains: [String] = []
    private let bootstrapStatus: Int
    private let bootstrapDelay: Duration?
    private let missingDomains: Set<String>

    init(bootstrapStatus: Int = 200, bootstrapDelay: Duration? = nil, missingDomains: Set<String> = []) {
        self.bootstrapStatus = bootstrapStatus
        self.bootstrapDelay = bootstrapDelay
        self.missingDomains = missingDomains
    }

    func get(_ url: URL, accept: String, ifNoneMatch: String?) async throws -> DomainRegistrationHTTPResponse {
        if url.host() == "data.iana.org" {
            bootstrapRequests.append(ifNoneMatch)
            if let bootstrapDelay { try await Task.sleep(for: bootstrapDelay) }
            if bootstrapStatus == 304 {
                return DomainRegistrationHTTPResponse(statusCode: 304, body: Data(), etag: Self.etag)
            }
            let body = Data(#"""
            {"services": [
              [["com", "net"], ["https://rdap.example.test/com/"]],
              [["org"], ["https://rdap.example.test/org/"]]
            ]}
            """#.utf8)
            return DomainRegistrationHTTPResponse(statusCode: 200, body: body, etag: Self.etag)
        }

        let domain = url.lastPathComponent
        rdapDomains.append(domain)
        if missingDomains.contains(domain) {
            return DomainRegistrationHTTPResponse(statusCode: 404, body: Data(), etag: nil)
        }
        let date: String = switch domain {
        case "example.com": "1995-08-14T04:00:00Z"
        case "missing.com": "2010-05-05T00:00:00Z"
        default: "2001-01-01T00:00:00Z"
        }
        let body = Data(#"{"events":[{"eventAction":"registration","eventDate":"\#(date)"}]}"#.utf8)
        return DomainRegistrationHTTPResponse(statusCode: 200, body: body, etag: nil)
    }
}

private func makeCacheDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "rdap-cache-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}
