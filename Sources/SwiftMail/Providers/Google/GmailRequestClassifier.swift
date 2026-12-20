// SPDX-License-Identifier: MIT
//
// This file deterministically classifies Gmail HTTP responses for retry and authentication
// policy, and produces credential-safe diagnostics. It does not perform requests or retries.

import Foundation

enum GmailRequestOutcome: Equatable, Sendable, CustomStringConvertible {
    case success
    case retryAfter(Date?)
    case authFailed
    case clockMismatch
    case permanentFailure

    var description: String {
        switch self {
        case .success:
            return "success"
        case .retryAfter(let date):
            guard let date else { return "retryAfter" }
            return "retryAfter(\(GmailRequestClassifier.httpDateFormatter.string(from: date)))"
        case .authFailed:
            return "authFailed"
        case .clockMismatch:
            return "clockMismatch"
        case .permanentFailure:
            return "permanentFailure"
        }
    }
}

enum GmailRequestClassifier {
    static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()

    static func classify(_ response: GmailHTTPResponse, now: Date = Date()) -> GmailRequestOutcome {
        if (200...299).contains(response.statusCode) {
            return .success
        }

        let bodySignals = jsonSignalText(from: response.body)
        let authHeader = headerValue(named: "WWW-Authenticate", in: response.headers)?.lowercased() ?? ""

        if hasClockMismatchSignal(body: bodySignals, authHeader: authHeader) {
            return .clockMismatch
        }

        if (response.statusCode == 401 || response.statusCode == 403) && hasAuthSignal(body: bodySignals, authHeader: authHeader) {
            return .authFailed
        }

        if response.googleRateLimited || response.statusCode == 429 || (500...599).contains(response.statusCode) {
            return .retryAfter(retryAfterDate(in: response.headers, now: now))
        }

        if (400...499).contains(response.statusCode) {
            return .permanentFailure
        }

        return .permanentFailure
    }

    static func sanitizedSummary(for response: GmailHTTPResponse) -> String {
        let headers = response.headers
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            .map { key, value in
                let safeValue = redactedHeaderValue(key: key, value: value)
                return "\(key)=\(safeValue)"
            }
            .joined(separator: ", ")
        return "status=\(response.statusCode) headers=[\(headers)] body=<redacted:\(response.body.count) bytes>"
    }

    static func retryAfterDate(in headers: [String: String], now: Date) -> Date? {
        guard let value = headerValue(named: "Retry-After", in: headers)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }

        if let seconds = TimeInterval(value), seconds.isFinite, seconds >= 0 {
            return now.addingTimeInterval(seconds)
        }

        return httpDateFormatter.date(from: value)
    }

    private static func headerValue(named name: String, in headers: [String: String]) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private static func jsonSignalText(from body: Data) -> String {
        guard !body.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: body) else {
            return ""
        }

        var values: [String] = []
        collectJSONStrings(from: json, into: &values)
        return values.joined(separator: " ").lowercased()
    }

    private static func collectJSONStrings(from value: Any, into values: inout [String]) {
        if let string = value as? String {
            values.append(string)
        } else if let array = value as? [Any] {
            array.forEach { collectJSONStrings(from: $0, into: &values) }
        } else if let dictionary = value as? [String: Any] {
            for key in ["error", "error_description", "message", "status", "reason"] {
                if let nested = dictionary[key] {
                    collectJSONStrings(from: nested, into: &values)
                }
            }
        }
    }

    private static func hasAuthSignal(body: String, authHeader: String) -> Bool {
        let authSignals = [
            "invalid credentials",
            "invalid authentication credentials",
            "invalid_token",
            "invalid_grant",
            "invalid jwt",
            "unauthenticated",
            "unauthorized",
            "login required",
            "autherror",
        ]
        return authSignals.contains(where: body.contains) || authSignals.contains(where: authHeader.contains)
    }

    private static func hasClockMismatchSignal(body: String, authHeader: String) -> Bool {
        let clockSignals = [
            "clock skew",
            "token used too early",
            "iat too far",
            "issued at future",
        ]
        return clockSignals.contains(where: body.contains) || clockSignals.contains(where: authHeader.contains)
    }

    private static func isSensitiveHeader(_ key: String) -> Bool {
        key.caseInsensitiveCompare("Authorization") == .orderedSame
    }

    private static func redactedHeaderValue(key: String, value: String) -> String {
        if isSensitiveHeader(key) {
            return "<redacted>"
        }

        if hasTokenDenseValue(value) {
            return "[token]"
        }

        return redactingBearerTokens(in: value)
    }

    private static func redactingBearerTokens(in value: String) -> String {
        value.replacingOccurrences(
            of: #"(?i)\bbearer\s+[^\s,;]+"#,
            with: "Bearer [token]",
            options: .regularExpression
        )
    }

    private static func hasTokenDenseValue(_ value: String) -> Bool {
        let separators = CharacterSet(charactersIn: " \t\r\n,;&?=")
        return value
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .contains(where: isTokenDenseCandidate)
    }

    private static func isTokenDenseCandidate(_ candidate: String) -> Bool {
        let scalars = candidate.unicodeScalars
        guard scalars.count >= 40 else { return false }
        guard !candidate.contains("://"), !candidate.hasPrefix("/") else { return false }

        let tokenScalars = scalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || scalar == "+"
                || scalar == "/"
                || scalar == "="
                || scalar == "-"
                || scalar == "_"
                || scalar == "."
        }

        return Double(tokenScalars.count) / Double(scalars.count) >= 0.95
    }
}
