import Foundation
import Observation

@MainActor
@Observable
final class AppIntentRouter {
    struct DraftReplyRequest: Identifiable, Equatable, Sendable {
        let id = UUID()
        let recipient: String
        let message: String
    }

    enum Destination: Equatable, Sendable {
        case section(String)
        case draftReply(DraftReplyRequest)
    }

    static let shared = AppIntentRouter()

    private(set) var pendingDestination: Destination?

    private init() {}

    func route(to destination: Destination) {
        pendingDestination = destination
    }

    func consumePendingDestination() -> Destination? {
        defer { pendingDestination = nil }
        return pendingDestination
    }
}
