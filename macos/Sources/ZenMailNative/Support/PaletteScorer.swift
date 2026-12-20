// SPDX-License-Identifier: MIT
//
// This file provides shared Palette Scorer helpers and presentation primitives. The helpers keep repeated policy deterministic and testable without moving feature side effects into view code.

import Foundation

/// Deterministic fuzzy scorer for the bounded command palette. A candidate
/// must contain the query as an ordered subsequence; prefix, word-boundary,
/// and contiguous runs rank familiar commands above merely possible matches.
enum PaletteScorer {
    static func score(query: String, candidate: String) -> Int? {
        let queryCharacters = normalizedCharacters(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !queryCharacters.isEmpty else { return 0 }
        let candidateCharacters = normalizedCharacters(candidate)
        guard !candidateCharacters.isEmpty else { return nil }

        var previousScores = Array<Int?>(repeating: nil, count: candidateCharacters.count)
        for (queryIndex, queryCharacter) in queryCharacters.enumerated() {
            var scores = Array<Int?>(repeating: nil, count: candidateCharacters.count)
            for candidateIndex in candidateCharacters.indices
            where candidateCharacters[candidateIndex] == queryCharacter {
                let boundary = isBoundary(candidateIndex, in: candidateCharacters)
                if queryIndex == 0 {
                    scores[candidateIndex] = 10
                        + (boundary ? 20 : 0)
                        + (candidateIndex == 0 ? 120 : (boundary ? 60 : 0))
                        - candidateIndex * 2
                    continue
                }

                for previousIndex in 0..<candidateIndex {
                    guard let previousScore = previousScores[previousIndex] else { continue }
                    let transition = candidateIndex == previousIndex + 1
                        ? 30
                        : -(candidateIndex - previousIndex - 1)
                    let score = previousScore + 10 + (boundary ? 20 : 0) + transition
                    scores[candidateIndex] = max(scores[candidateIndex] ?? .min, score)
                }
            }
            previousScores = scores
        }
        return previousScores.compactMap { $0 }.max()
    }

    private static func normalizedCharacters(_ value: String) -> [Character] {
        Array(value.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        ))
    }

    private static func isBoundary(_ index: Int, in characters: [Character]) -> Bool {
        guard index > 0 else { return true }
        let previous = characters[index - 1]
        return !previous.isLetter && !previous.isNumber
    }
}
