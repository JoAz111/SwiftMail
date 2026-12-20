// SPDX-License-Identifier: MIT

import Foundation

/// Each scheduler lane tracks its own consecutive failures. Retry-After is
/// a lower bound, including when the server supplies an HTTP date.
struct SyncRetry: Sendable {
    private(set) var due = Date.distantPast
    private var attempts = 0

    mutating func postpone(until deadline: Date?) {
        attempts = min(attempts + 1, 9)
        due = retryDelay(for: attempts, retryAfter: deadline, now: Date())
    }

    static func transient(_ error: Error) -> SyncRetryReason? {
        switch error {
        case ProviderSyncError.throttled(let date): return .init(deadline: date)
        case GmailServiceError.requestFailed(let failure):
            guard case .retryAfter(let date) = failure.outcome else { return nil }
            return .init(deadline: date)
        case GmailServiceError.transportFailed, ScheduleError.unavailable, is URLError:
            return .init(deadline: nil)
        default: return nil
        }
    }
}

struct SyncRetryReason: Sendable {
    let deadline: Date?
}

func retryDelay(for tryCount: Int, retryAfter: Date?, now: Date) -> Date {
    let ceiling = min(300.0, Double(1 << min(max(1, tryCount), 9)))
    let backoff = now.addingTimeInterval(Double.random(in: (ceiling / 2)...ceiling))
    return max(backoff, retryAfter ?? .distantPast)
}

enum ProviderSyncError: Error {
    case expired, missing
    case throttled(Date?)
}

extension GmailHTTPResponse {
    var retryAfter: Date? {
        GmailRequestClassifier.retryAfterDate(in: headers, now: Date())
    }

    /// A permission denial and a temporary quota rejection can both be 403.
    var googleRateLimited: Bool {
        guard statusCode == 403,
              let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let error = object["error"] as? [String: Any] else { return false }
        let reasons = error["errors"] as? [[String: Any]] ?? []
        return reasons.contains {
            guard let reason = $0["reason"] as? String else { return false }
            return reason == "rateLimitExceeded" || reason == "userRateLimitExceeded"
        }
    }
}
