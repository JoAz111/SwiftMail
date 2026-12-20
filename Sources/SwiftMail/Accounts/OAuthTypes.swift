// SPDX-License-Identifier: MIT

import AppAuth
import Foundation
import Security

struct OAuthRefreshFlightRegistry<Value> {
    struct Entry {
        let token: UInt64
        let value: Value
    }

    private var entries: [String: Entry] = [:]

    subscript(account: String) -> Entry? {
        get { entries[account] }
        set { entries[account] = newValue }
    }

    mutating func clear(account: String, completingToken: UInt64) {
        guard entries[account]?.token == completingToken else { return }
        entries[account] = nil
    }
}

enum NativeOAuthClientError: Error, Equatable {
    case missingClientID
    case oauthNotStarted
    case invalidCallback
    case oauthDenied
    case stateMismatch
    case tokenExchangeFailed(String)
    case reauthenticationRequired
    case accountMismatch
    case missingTokenPayload
    case invalidIdentityToken
    case missingIdentity
    case tokenStoreFailed
    case accountUnavailable
    case credentialRegistrationFailed
}

extension NativeOAuthClientError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .missingClientID:
            "Enter the OAuth client ID for this account."
        case .oauthNotStarted:
            "OAuth finish called without a pending start."
        case .invalidCallback:
            "OAuth callback was invalid."
        case .oauthDenied:
            "OAuth authorization was denied."
        case .stateMismatch:
            "OAuth callback state did not match the pending request."
        case .tokenExchangeFailed(let details):
            "OAuth token exchange failed: \(details)"
        case .reauthenticationRequired:
            "Authorization must be renewed."
        case .accountMismatch:
            "The authorized account did not match."
        case .missingTokenPayload:
            "OAuth token exchange did not return the required tokens."
        case .invalidIdentityToken:
            "OAuth identity token was invalid."
        case .missingIdentity:
            "OAuth identity token did not include an email."
        case .tokenStoreFailed:
            "OAuth tokens could not be stored securely."
        case .accountUnavailable:
            "The account is no longer available."
        case .credentialRegistrationFailed:
            "Credential cleanup registration could not be persisted."
        }
    }
}
