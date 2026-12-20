// SPDX-License-Identifier: MIT

import Foundation

enum DiagnosticExportRedaction {
    private static let forbiddenFields: Set<String> = [
        "email", "subject", "body", "token", "callback", "license", "threadid", "messageid", "attachmentid",
    ]
    private static let neutralValues: Set<String> = ["[redacted]", "[email]", "[token]", "[url]", "[path]"]

    static func sanitizeLogEntry(_ entry: String) -> String? {
        let initiallySanitized = AppLogRedaction.sanitize(entry)
        guard !hasUnsafeForbiddenAssignment(initiallySanitized) else { return nil }
        var result = ""
        var index = initiallySanitized.startIndex
        while index < initiallySanitized.endIndex {
            if initiallySanitized[index].isWhitespace {
                result.append(initiallySanitized[index])
                initiallySanitized.formIndex(after: &index)
                continue
            }
            let start = index
            while index < initiallySanitized.endIndex, !initiallySanitized[index].isWhitespace {
                initiallySanitized.formIndex(after: &index)
            }
            result += sanitizeToken(String(initiallySanitized[start..<index]))
        }
        return containsForbiddenValue(result) ? nil : result
    }

    static func isSafeDiagnosticJSON(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        return isSafeJSONValue(object)
    }

    private static func sanitizeToken(_ token: String) -> String {
        if let separator = token.firstIndex(where: { $0 == "=" || $0 == ":" }) {
            let key = normalizedField(String(token[..<separator]))
            if forbiddenFields.contains(key) {
                let prefix = token[...separator]
                let value = String(token[token.index(after: separator)...])
                if neutralValues.contains(value.lowercased()) { return token }
                return "\(prefix)[redacted]"
            }
        }
        if token.contains("://") { return "[url]" }
        if containsAbsolutePathToken(token) { return "[path]" }
        return token
    }

    private static func containsForbiddenValue(_ text: String) -> Bool {
        if AppLogRedaction.containsSensitiveValue(text) { return true }
        return text.split(whereSeparator: \.isWhitespace).contains { substring in
            let token = String(substring)
            if token.contains("://") || containsAbsolutePathToken(token) { return true }
            guard let separator = token.firstIndex(where: { $0 == "=" || $0 == ":" }),
                  forbiddenFields.contains(normalizedField(String(token[..<separator])))
            else { return false }
            return !neutralValues.contains(String(token[token.index(after: separator)...]).lowercased())
        }
    }

    private static func normalizedField(_ field: String) -> String {
        field.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// A forbidden assignment can contain arbitrary mail content, including
    /// whitespace. Unless its value is already a neutral marker, omit the
    /// whole entry rather than guessing where the value ends.
    private static func hasUnsafeForbiddenAssignment(_ text: String) -> Bool {
        for delimiter in text.indices where text[delimiter] == "=" || text[delimiter] == ":" {
            var keyEnd = delimiter
            while keyEnd > text.startIndex {
                let previous = text.index(before: keyEnd)
                let character = text[previous]
                guard character.isWhitespace || "\"'])}".contains(character) else { break }
                keyEnd = previous
            }
            var keyStart = keyEnd
            while keyStart > text.startIndex {
                let previous = text.index(before: keyStart)
                let character = text[previous]
                guard character.isLetter || character.isNumber || character == "_" || character == "-" else { break }
                keyStart = previous
            }
            guard forbiddenFields.contains(normalizedField(String(text[keyStart..<keyEnd]))) else { continue }

            var valueStart = text.index(after: delimiter)
            while valueStart < text.endIndex, text[valueStart].isWhitespace {
                text.formIndex(after: &valueStart)
            }
            if !hasNeutralValuePrefix(text[valueStart...]) { return true }
        }
        return false
    }

    private static func hasNeutralValuePrefix(_ value: Substring) -> Bool {
        var candidate = value
        if let first = candidate.first, "\"'".contains(first) { candidate = candidate.dropFirst() }
        for marker in neutralValues where candidate.lowercased().hasPrefix(marker) {
            let boundary = candidate.index(candidate.startIndex, offsetBy: marker.count)
            guard boundary < candidate.endIndex else { return true }
            let character = candidate[boundary]
            if character.isWhitespace || "\"',;)]}".contains(character) { return true }
        }
        return false
    }

    private static func isSafeJSONValue(_ value: Any) -> Bool {
        if let dictionary = value as? [String: Any] {
            return dictionary.allSatisfy { key, nested in
                !forbiddenFields.contains(normalizedField(key)) && isSafeJSONValue(nested)
            }
        }
        if let array = value as? [Any] { return array.allSatisfy(isSafeJSONValue) }
        if let string = value as? String {
            return !AppLogRedaction.containsSensitiveValue(string)
                && !hasUnsafeForbiddenAssignment(string)
                && !string.contains("://")
                && !containsAbsolutePathToken(string)
        }
        return true
    }

    private static func containsAbsolutePathToken(_ value: String) -> Bool {
        value.indices.contains { index in
            guard value[index] == "/" else { return false }
            guard index > value.startIndex else { return true }
            let previous = value[value.index(before: index)]
            return !(previous.isLetter || previous.isNumber || previous == "_" || previous == "-" || previous == ".")
        }
    }
}
