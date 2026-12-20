// SPDX-License-Identifier: MIT

import Foundation
import Testing
import WebKit
@testable import SwiftMail

@Suite("Mail rendering resources")
@MainActor
struct MailRenderingResourcesTests {
    /// A fresh install has no persisted rule list. WebKit reports that as
    /// `WKError.contentRuleListStoreLookUpFailed`, which must fall through to
    /// compilation; otherwise tracker blocking silently never turns on.
    @Test func trackerRulesCompileIntoAnEmptyStoreAndAreThenServedByLookup() async throws {
        let directory = try Self.temporaryStoreDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try #require(WKContentRuleListStore(url: directory))

        let first = try await MailRenderingResources.loadTrackerRules(in: store)

        #expect(first.identifier.hasPrefix("SwiftMailTrackerRules."))
        #expect(await store.availableIdentifiers() == [first.identifier])

        // The compiled list is persisted, so the next launch is a lookup hit
        // rather than a recompile.
        let persisted = try await MailRenderingResources.lookup(identifier: first.identifier, in: store)
        #expect(persisted?.identifier == first.identifier)
        let second = try await MailRenderingResources.loadTrackerRules(in: store)
        #expect(second.identifier == first.identifier)
        #expect(await store.availableIdentifiers() == [first.identifier])
    }

    @Test func lookupOfMissingIdentifierReturnsNilInsteadOfThrowing() async throws {
        let directory = try Self.temporaryStoreDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try #require(WKContentRuleListStore(url: directory))

        let missing = try await MailRenderingResources.lookup(identifier: "SwiftMailTrackerRules.missing", in: store)

        #expect(missing == nil)
    }

    private static func temporaryStoreDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SwiftMailRuleStore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }
}
