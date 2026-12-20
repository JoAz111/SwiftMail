// SPDX-License-Identifier: MIT

import Foundation

enum MailOperationFailureCode: String, Codable, Equatable, Sendable {
    case unsupportedOperation
    case invalidInput
    case unauthorized
    case approvalRequired
    case approvalDenied
    case idempotencyConflict
    case operationInProgress
    case resultNotReplayable
    case accountNotFound
    case resourceNotFound
    case cancelled
    case executionFailed
}

struct MailOperationFailure: Codable, Equatable, Sendable {
    let code: MailOperationFailureCode
    let reason: String?
    let field: String?

    enum CodingKeys: String, CodingKey {
        case code
        case reason
        case field
    }

    init(code: MailOperationFailureCode, reason: String?, field: String?) {
        self.code = code
        self.reason = reason
        self.field = field
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        code = try container.decode(MailOperationFailureCode.self, forKey: .code)
        reason = try container.decodeIfPresent(String.self, forKey: .reason)
        field = try container.decodeIfPresent(String.self, forKey: .field)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(code, forKey: .code)
        if let reason {
            try container.encode(reason, forKey: .reason)
        } else {
            try container.encodeNil(forKey: .reason)
        }
        if let field {
            try container.encode(field, forKey: .field)
        } else {
            try container.encodeNil(forKey: .field)
        }
    }
}

enum MailOperationOutcome: Codable, Equatable, Sendable {
    case success(outputSchema: MailOperationSchema, output: MailOperationOutput)
    case failure(MailOperationFailure)

    enum Tag: String {
        case success
        case failure
    }

    enum CodingKeys: String, CodingKey {
        case type
        case outputSchema
        case output
        case error
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawTag = try container.decode(String.self, forKey: .type)
        guard let tag = Tag(rawValue: rawTag) else {
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown mail operation outcome type: \(rawTag)"
            )
        }
        switch tag {
        case .success:
            self = .success(
                outputSchema: try container.decode(
                    MailOperationSchema.self,
                    forKey: .outputSchema
                ),
                output: try container.decode(MailOperationOutput.self, forKey: .output)
            )
        case .failure:
            self = .failure(
                try container.decode(MailOperationFailure.self, forKey: .error))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .success(let outputSchema, let output):
            try container.encode(Tag.success.rawValue, forKey: .type)
            try container.encode(outputSchema, forKey: .outputSchema)
            try container.encode(output, forKey: .output)
        case .failure(let error):
            try container.encode(Tag.failure.rawValue, forKey: .type)
            try container.encode(error, forKey: .error)
        }
    }
}

struct MailOperationEnvelope: Codable, Equatable, Sendable {
    let operationID: String
    let requestID: UUID
    let outcome: MailOperationOutcome

    enum CodingKeys: String, CodingKey {
        case operationID
        case requestID
        case outcome
    }

    init(operationID: String, requestID: UUID, outcome: MailOperationOutcome) {
        self.operationID = operationID
        self.requestID = requestID
        self.outcome = outcome
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        operationID = try container.decode(String.self, forKey: .operationID)
        let requestIDString = try container.decode(String.self, forKey: .requestID)
        guard let requestID = UUID(uuidString: requestIDString) else {
            throw DecodingError.dataCorruptedError(
                forKey: .requestID,
                in: container,
                debugDescription: "Invalid UUID string"
            )
        }
        self.requestID = requestID
        outcome = try container.decode(MailOperationOutcome.self, forKey: .outcome)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(operationID, forKey: .operationID)
        try container.encode(requestID.uuidString, forKey: .requestID)
        try container.encode(outcome, forKey: .outcome)
    }
}
