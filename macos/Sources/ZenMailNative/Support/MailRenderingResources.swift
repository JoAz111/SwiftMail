// SPDX-License-Identifier: MIT
//
// This file provides shared Mail Rendering Resources helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import CryptoKit
import Foundation
import WebKit

/// Loads and compiles the app-owned resources used by the live email WebKit
/// surface. Keeping these helpers independent of a script-message host makes
/// the active rendering path explicit and removes the abandoned frame host.
@MainActor
enum MailRenderingResources {
    nonisolated static func trackerRuleListJSON() throws -> String {
        try String(contentsOf: resourceURL(name: "MailTrackerRules", extension: "json"), encoding: .utf8)
    }

    static func compileTrackerRules(identifier: String, json: String) async throws -> WKContentRuleList {
        try await compileTrackerRules(identifier: identifier, json: json, in: WKContentRuleListStore.default())
    }

    static func compileTrackerRules(
        identifier: String,
        json: String,
        in store: WKContentRuleListStore?
    ) async throws -> WKContentRuleList {
        guard let ruleList = try await store?.compileContentRuleList(
            forIdentifier: identifier,
            encodedContentRuleList: json
        ) else {
            throw CocoaError(.fileReadUnknown)
        }
        return ruleList
    }

    static func loadTrackerRules() async throws -> WKContentRuleList {
        try await loadTrackerRules(in: WKContentRuleListStore.default())
    }

    static func loadTrackerRules(
        in store: WKContentRuleListStore?
    ) async throws -> WKContentRuleList {
        let json = try trackerRuleListJSON()
        let digest = SHA256.hash(data: Data(json.utf8)).map { String(format: "%02x", $0) }.joined()
        let identifier = "ZenMailTrackerRules.\(digest)"
        guard let store else {
            throw CocoaError(.featureUnsupported)
        }
        if let persisted = try await lookup(identifier: identifier, in: store) {
            return persisted
        }
        return try await compileTrackerRules(identifier: identifier, json: json, in: store)
    }

    static func lookup(
        identifier: String,
        in store: WKContentRuleListStore
    ) async throws -> WKContentRuleList? {
        try await withCheckedThrowingContinuation { continuation in
            store.lookUpContentRuleList(forIdentifier: identifier) { rules, error in
                if let error {
                    // WebKit reports "no list with this identifier" (a fresh
                    // install or a new rules digest) and a list persisted by an
                    // older WebKit as errors. Both mean "compile it now".
                    if let error = error as? WKError,
                       error.code == .contentRuleListStoreLookUpFailed
                        || error.code == .contentRuleListStoreVersionMismatch {
                        continuation.resume(returning: nil)
                    } else {
                        continuation.resume(throwing: error)
                    }
                } else {
                    continuation.resume(returning: rules)
                }
            }
        }
    }

    static func script(named name: String) throws -> String {
        try String(contentsOf: resourceURL(name: name, extension: "js"), encoding: .utf8)
    }

    nonisolated private static func resourceURL(name: String, extension fileExtension: String) throws -> URL {
        guard let url = Bundle.module.url(
            forResource: name,
            withExtension: fileExtension,
            subdirectory: "MailRendering"
        ) ?? Bundle.module.url(
            forResource: name,
            withExtension: fileExtension
        ) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return url
    }
}
