// SPDX-License-Identifier: MIT
//
// Builds the compact author list shown beside a thread. Persistence supplies
// authors oldest-first so this deterministic transform stays UI-independent.

import Foundation

struct ThreadParticipantAuthor: Equatable, Sendable {
    let name: String?
    let email: String?
    let isSelf: Bool
}

enum ThreadParticipantSummary {
    /// Keeps persisted identity data intact while making dense list rows read
    /// like a conversation: "Rowan, me, Mina" instead of full contact names.
    static func compactNames<S: Sequence>(
        from names: S,
        preservingFullNames: Set<String> = []
    ) -> [String]
    where S.Element == String {
        let normalizedPreservedNames = Set(preservingFullNames.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })
        return names.compactMap { rawName -> String? in
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            if name.caseInsensitiveCompare("me") == .orderedSame { return "me" }

            if name.contains("@") { return name }
            if normalizedPreservedNames.contains(name.lowercased()) { return name }
            guard SenderIdentityHeuristics.isLikelyPersonName(name) else { return name }
            return name.split(whereSeparator: \.isWhitespace).first.map(String.init)
        }
    }

    static func names<S: Sequence>(from authors: S) -> [String]
    where S.Element == ThreadParticipantAuthor {
        var names: [String] = []
        var indexByIdentity: [String: Int] = [:]

        for author in authors {
            if author.isSelf {
                guard indexByIdentity["self"] == nil else { continue }
                indexByIdentity["self"] = names.count
                names.append("me")
                continue
            }

            let name = author.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let email = author.email?.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName: String
            if let name, !name.isEmpty {
                displayName = name
            } else if let email, !email.isEmpty {
                displayName = email
            } else {
                continue
            }

            let identity: String
            if let email, !email.isEmpty {
                identity = "email:\(email.lowercased())"
            } else {
                identity = "name:\(displayName.lowercased())"
            }
            if let index = indexByIdentity[identity] {
                if let email, names[index] == email, let name, !name.isEmpty {
                    names[index] = name
                }
                continue
            }
            indexByIdentity[identity] = names.count
            names.append(displayName)
        }
        return names
    }
}
