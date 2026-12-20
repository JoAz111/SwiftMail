import CryptoKit
import Foundation
import Security

struct GoogleOAuthPKCE: Equatable, Sendable {
    let verifier: String
    let challenge: String

    static func generate() throws -> Self {
        let verifier = try GoogleOAuthRandom.urlSafeString(byteCount: 32)
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Self(
            verifier: verifier,
            challenge: Base64URL.encode(Data(digest))
        )
    }
}

enum GoogleOAuthRandom {
    static func urlSafeString(byteCount: Int = 32) throws -> String {
        guard byteCount > 0 else {
            throw GoogleOAuthPKCEError.invalidByteCount
        }

        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        guard status == errSecSuccess else {
            throw GoogleOAuthPKCEError.randomGenerationFailed(status)
        }
        return Base64URL.encode(Data(bytes))
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

enum GoogleOAuthPKCEError: Error, Equatable, Sendable {
    case invalidByteCount
    case randomGenerationFailed(OSStatus)
}
