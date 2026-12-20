// SPDX-License-Identifier: MIT

import Foundation

enum MailShieldDomain {
    private static let commonMultiLabelSuffixes: Set<String> = [
        "ac.uk", "co.jp", "co.nz", "co.uk", "com.au", "com.br", "com.mx",
        "gov.uk", "net.au", "org.au", "org.uk",
    ]

    static func registrableDomain(fromEmail email: String?) -> String? {
        guard let email else { return nil }
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let at = trimmed.lastIndex(of: "@") else { return nil }
        return registrableDomain(String(trimmed[trimmed.index(after: at)...]))
    }

    static func registrableDomain(fromURL value: String) -> String? {
        guard let host = URLComponents(string: value)?.host,
              !isIPAddress(host)
        else { return nil }
        return registrableDomain(host)
    }

    static func registrableDomain(_ rawDomain: String) -> String? {
        let cleaned = rawDomain
            .trimmingCharacters(in: CharacterSet(charactersIn: " <>\"'[]()"))
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !cleaned.isEmpty,
              cleaned.unicodeScalars.allSatisfy({
                  CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "."
              })
        else { return nil }

        let labels = cleaned.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return nil }
        let lastTwo = labels.suffix(2).joined(separator: ".")
        if commonMultiLabelSuffixes.contains(lastTwo), labels.count >= 3 {
            return labels.suffix(3).joined(separator: ".")
        }
        return lastTwo
    }

    static func identityLabel(_ domain: String) -> String? {
        guard let registrable = registrableDomain(domain) else { return nil }
        let labels = registrable.split(separator: ".")
        if labels.count >= 3,
           commonMultiLabelSuffixes.contains(labels.suffix(2).joined(separator: "."))
        {
            return labels.dropLast(2).last.map(String.init)
        }
        return labels.dropLast().last.map(String.init)
    }

    static func isPunycode(_ domain: String) -> Bool {
        domain.split(separator: ".").contains { $0.hasPrefix("xn--") }
    }

    static func isIPAddress(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return false }
        return octets.allSatisfy {
            guard let value = Int($0) else { return false }
            return (0...255).contains(value)
        }
    }

    static func damerauLevenshteinDistance(_ lhs: String, _ rhs: String) -> Int {
        let left = Array(lhs)
        let right = Array(rhs)
        guard !left.isEmpty else { return right.count }
        guard !right.isEmpty else { return left.count }

        var matrix = Array(
            repeating: Array(repeating: 0, count: right.count + 1),
            count: left.count + 1
        )
        for index in 0...left.count { matrix[index][0] = index }
        for index in 0...right.count { matrix[0][index] = index }

        for leftIndex in 1...left.count {
            for rightIndex in 1...right.count {
                let substitutionCost = left[leftIndex - 1] == right[rightIndex - 1] ? 0 : 1
                matrix[leftIndex][rightIndex] = min(
                    min(
                        matrix[leftIndex - 1][rightIndex] + 1,
                        matrix[leftIndex][rightIndex - 1] + 1
                    ),
                    matrix[leftIndex - 1][rightIndex - 1] + substitutionCost
                )
                if leftIndex > 1,
                   rightIndex > 1,
                   left[leftIndex - 1] == right[rightIndex - 2],
                   left[leftIndex - 2] == right[rightIndex - 1]
                {
                    matrix[leftIndex][rightIndex] = min(
                        matrix[leftIndex][rightIndex],
                        matrix[leftIndex - 2][rightIndex - 2] + 1
                    )
                }
            }
        }
        return matrix[left.count][right.count]
    }
}
