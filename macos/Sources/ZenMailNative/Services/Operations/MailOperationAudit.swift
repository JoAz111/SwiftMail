// SPDX-License-Identifier: MIT
//
// This file defines the Mail Operation Audit service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

import CryptoKit
import Foundation
import Security

enum MailOperationRecordState: String, Codable, Equatable, Sendable {
    case inProgress
    case resumable
    case completed
    case failed
}

struct MailOperationResourceHash: Codable, Equatable, Sendable {
    let kind: String
    let hash: String

    private enum CodingKeys: String, CodingKey {
        case kind
        case hash
    }
}

struct MailOperationAuditMetadata: Equatable, Sendable {
    let accountHash: String
    let resourceHashes: [MailOperationResourceHash]
    let actorKind: String
    let actorSessionHash: String?
    let risk: MailOperationRisk
}

struct MailOperationClaimRequest: Equatable, Sendable {
    let accountID: String
    let requestID: UUID
    let operationID: String
    let inputFingerprint: String
    let resourceKind: String?
    /// Transient recovery identity used only to validate a resumable delete.
    /// This raw local identifier is never written to the operation record.
    let recoveryDraftID: String?
    let audit: MailOperationAuditMetadata

    init(
        accountID: String,
        requestID: UUID,
        operationID: String,
        inputFingerprint: String,
        resourceKind: String?,
        recoveryDraftID: String? = nil,
        audit: MailOperationAuditMetadata
    ) {
        self.accountID = accountID
        self.requestID = requestID
        self.operationID = operationID
        self.inputFingerprint = inputFingerprint
        self.resourceKind = resourceKind
        self.recoveryDraftID = recoveryDraftID
        self.audit = audit
    }
}

enum MailOperationClaimResult: Equatable, Sendable {
    case won
    case resumedDelete(approvalOutcome: MailOperationApprovalOutcome)
    case terminalReplay(Data)
    case terminalReadWithoutReplay
    case inProgress
    case conflict
    case accountNotFound
    case persistenceFailure
}

struct MailOperationFinalizeRequest: Equatable, Sendable {
    let accountID: String
    let requestID: UUID
    let operationID: String
    let inputFingerprint: String
    let state: MailOperationRecordState
    let envelopeData: Data?
    let resultCode: MailOperationResultCode
    let approvalOutcome: MailOperationApprovalOutcome
    let durationMilliseconds: Int64
}

enum MailOperationResultCode: Equatable, Sendable {
    case success
    case failure(MailOperationFailureCode)

    var persistedValue: String {
        switch self {
        case .success:
            return "success"
        case .failure(let code):
            return code.rawValue
        }
    }
}

enum MailOperationFinalizeResult: Equatable, Sendable {
    case finalized
    case alreadyTerminal
    case mismatch
    case persistenceFailure
}

enum MailOperationApprovalPersistenceResult: Equatable, Sendable {
    case recorded
    case alreadyRecorded
    case preparedNativeDraft
    case alreadyPreparedNativeDraft
    case invalidDraftState
    case mismatch
    case persistenceFailure
}

enum MailOperationDeleteCoordinationExpectation: Equatable, Sendable {
    case generic
    case required
}

enum MailOperationDeleteCoordinationOutcome: Equatable, Sendable {
    case transient
    case localSucceeded
    case succeeded
    case permanentFailure
}

enum MailOperationDeleteCoordinationResult: Equatable, Sendable {
    case resumable
    case finalized
    case mismatch
    case persistenceFailure
}

enum MailOperationDuration {
    static func milliseconds(start: Int64, end: Int64) -> Int64 {
        guard end > start else { return 0 }
        let subtraction = end.subtractingReportingOverflow(start)
        return subtraction.overflow ? Int64.max : subtraction.partialValue
    }
}

enum MailOperationAuditError: Error, Equatable, Sendable {
    case auditKeyUnavailable
}

struct MailOperationAuditKeyDescriptor: Equatable, Sendable {
    let service: String
    let account: String
    let accessibility: String
    let synchronizable: Bool

    static let operationAudit = MailOperationAuditKeyDescriptor(
        service: "app.zenmail.operation-audit",
        account: "hmac-v1",
        accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String,
        synchronizable: false
    )
}

protocol MailOperationKeychainClient: Sendable {
    func read(_ descriptor: MailOperationAuditKeyDescriptor) -> (OSStatus, Data?)
    func add(_ data: Data, descriptor: MailOperationAuditKeyDescriptor) -> OSStatus
}

protocol MailOperationRandomSource: Sendable {
    func bytes(count: Int) -> (OSStatus, Data?)
}

struct SystemMailOperationKeychainClient: MailOperationKeychainClient {
    func read(_ descriptor: MailOperationAuditKeyDescriptor) -> (OSStatus, Data?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: descriptor.service,
            kSecAttrAccount: descriptor.account,
            kSecAttrSynchronizable: descriptor.synchronizable,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ] as CFDictionary, &result)
        return (status, result as? Data)
    }

    func add(_ data: Data, descriptor: MailOperationAuditKeyDescriptor) -> OSStatus {
        SecItemAdd([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: descriptor.service,
            kSecAttrAccount: descriptor.account,
            kSecAttrAccessible: descriptor.accessibility,
            kSecAttrSynchronizable: descriptor.synchronizable,
            kSecValueData: data,
        ] as CFDictionary, nil)
    }
}

struct SystemMailOperationRandomSource: MailOperationRandomSource {
    func bytes(count: Int) -> (OSStatus, Data?) {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, count, bytes.baseAddress!)
        }
        return (status, status == errSecSuccess ? data : nil)
    }
}

final class MailOperationAuditKeyProvider: @unchecked Sendable {
    private let lock = NSLock()
    private let security: any MailOperationKeychainClient
    private let random: any MailOperationRandomSource
    private let hasExistingRecords: @Sendable () throws -> Bool
    private var cachedKey: Data?

    init(
        security: any MailOperationKeychainClient = SystemMailOperationKeychainClient(),
        random: any MailOperationRandomSource = SystemMailOperationRandomSource(),
        hasExistingRecords: @escaping @Sendable () throws -> Bool
    ) {
        self.security = security
        self.random = random
        self.hasExistingRecords = hasExistingRecords
    }

    func keyData() throws -> Data {
        try lock.withLock {
            if let cachedKey { return cachedKey }
            let descriptor = MailOperationAuditKeyDescriptor.operationAudit
            let (readStatus, existing) = security.read(descriptor)
            if readStatus == errSecSuccess {
                guard let existing, existing.count == 32 else {
                    throw MailOperationAuditError.auditKeyUnavailable
                }
                cachedKey = existing
                return existing
            }
            guard readStatus == errSecItemNotFound else {
                throw MailOperationAuditError.auditKeyUnavailable
            }
            guard !(try hasExistingRecords()) else {
                throw MailOperationAuditError.auditKeyUnavailable
            }
            let (randomStatus, candidate) = random.bytes(count: 32)
            guard randomStatus == errSecSuccess, let candidate, candidate.count == 32 else {
                throw MailOperationAuditError.auditKeyUnavailable
            }
            let addStatus = security.add(candidate, descriptor: descriptor)
            if addStatus == errSecSuccess {
                cachedKey = candidate
                return candidate
            }
            guard addStatus == errSecDuplicateItem else {
                throw MailOperationAuditError.auditKeyUnavailable
            }
            let (rereadStatus, winner) = security.read(descriptor)
            guard rereadStatus == errSecSuccess, let winner, winner.count == 32 else {
                throw MailOperationAuditError.auditKeyUnavailable
            }
            cachedKey = winner
            return winner
        }
    }
}

struct KeychainMailOperationAuditHasher: MailOperationAuditHashing {
    let provider: MailOperationAuditKeyProvider

    func hash(domain: String, value: String) throws -> String {
        try HMACMailOperationAuditHasher(keyData: provider.keyData()).hash(domain: domain, value: value)
    }
}

enum MailOperationApprovalOutcome: String, Codable, Equatable, Sendable {
    case notEvaluated
    case notRequired
    case approved
    case denied
    case missing
    case consumed
}

protocol MailOperationApprovalStore: Sendable {
    func consume(accountID: String, requestID: UUID, operationID: String) async
        -> MailOperationApprovalOutcome
}

struct MissingMailOperationApprovalStore: MailOperationApprovalStore {
    func consume(accountID: String, requestID: UUID, operationID: String) async
        -> MailOperationApprovalOutcome
    {
        .missing
    }
}

protocol MailOperationAuditHashing: Sendable {
    func hash(domain: String, value: String) throws -> String
}

struct HMACMailOperationAuditHasher: MailOperationAuditHashing {
    let key: SymmetricKey

    init(keyData: Data) {
        key = SymmetricKey(data: keyData)
    }

    func hash(domain: String, value: String) throws -> String {
        let data = Data("\(domain)\0\(value)".utf8)
        return HMAC<SHA256>.authenticationCode(for: data, using: key)
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

protocol MailOperationWallClock: Sendable { func now() -> Date }
struct SystemMailOperationWallClock: MailOperationWallClock { func now() -> Date { Date() } }

protocol MailOperationMonotonicClock: Sendable { func nowMilliseconds() -> Int64 }
struct ContinuousMailOperationClock: MailOperationMonotonicClock {
    private let clock = ContinuousClock()
    private let origin: ContinuousClock.Instant

    init() {
        origin = clock.now
    }

    func nowMilliseconds() -> Int64 {
        let components = origin.duration(to: clock.now).components
        let seconds = max(0, components.seconds)
        let millisFromSeconds = seconds > Int64.max / 1_000 ? Int64.max : seconds * 1_000
        let millisFromAttoseconds = max(0, components.attoseconds / 1_000_000_000_000_000)
        return millisFromSeconds > Int64.max - millisFromAttoseconds
            ? Int64.max : millisFromSeconds + millisFromAttoseconds
    }
}
