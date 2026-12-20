// SPDX-License-Identifier: MIT

import Foundation

final class SyncEventBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var observers: [@Sendable (EngineEvent) -> Void] = []

    func register(_ observer: @escaping @Sendable (EngineEvent) -> Void) {
        lock.lock()
        observers.append(observer)
        lock.unlock()
    }

    func emit(_ event: EngineEvent) {
        lock.lock()
        let observers = observers
        lock.unlock()
        for observer in observers {
            observer(event)
        }
    }
}

enum CredentialAliasRegistrationError: Error {
    case emailOwnedByAnotherAccount
}

enum NativeSwiftMailEngineError: Error, Equatable {
    case notImplemented
    case customOAuthRequiresExplicitGmailServiceFactory
    case customGmailServiceFactoryRequiresExplicitActionQueue
    case customGmailServiceFactoryRequiresExplicitSendService
    case customGmailServiceFactoryRequiresExplicitDraftService
}

extension NativeSwiftMailEngineError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .notImplemented:
            "This native engine path is not implemented yet."
        case .customOAuthRequiresExplicitGmailServiceFactory:
            "Custom OAuth injection requires an explicit gmailServiceFactory."
        case .customGmailServiceFactoryRequiresExplicitActionQueue:
            "Custom gmailServiceFactory injection requires an explicit actionQueue."
        case .customGmailServiceFactoryRequiresExplicitSendService:
            "Custom gmailServiceFactory injection requires an explicit send service."
        case .customGmailServiceFactoryRequiresExplicitDraftService:
            "Custom gmailServiceFactory injection requires an explicit draft service."
        }
    }
}

extension NativeSyncScheduler {
    static func live() -> NativeSyncScheduler {
        NativeSyncScheduler(
            isFocused: { ApplicationActivityState.shared.isFocused },
            isVisible: { ApplicationActivityState.shared.isVisible },
            isEnergyConstrained: {
                let processInfo = ProcessInfo.processInfo
                if processInfo.isLowPowerModeEnabled { return true }
                switch processInfo.thermalState {
                case .serious, .critical: return true
                case .nominal, .fair: return false
                @unknown default: return true
                }
            }
        )
    }
}
