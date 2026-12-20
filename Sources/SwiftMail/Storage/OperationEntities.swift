// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    static func draftEntity() -> NSEntityDescription {
        entity("Draft", [
            attr("draftID", defaultValue: ""),
            attr("accountID", defaultValue: ""),
            attr("mode", defaultValue: ""),
            attr("threadID", optional: true),
            attr("replyToRFCMessageID", optional: true),
            attr("gmailDraftID", optional: true),
            attr("toList", optional: true),
            attr("ccList", optional: true),
            attr("bccList", optional: true),
            attr("subject", defaultValue: ""),
            attr("bodyHTML", defaultValue: ""),
            attr("attachmentsJSON", optional: true),
            attr("syncState", defaultValue: ""),
            attr("pendingOperationRequestID", optional: true),
            attr("preDeleteSyncState", optional: true),
            // Added with a default so existing SQLite drafts migrate as
            // ordinary dirty drafts and can never be duplicated remotely.
            attr("requiresRemoteCreate", .booleanAttributeType, defaultValue: false),
            // Newly inserted drafts are live unless a Gmail deletion marks
            // them tombstoned during the normal draft lifecycle.
            attr("tombstoned", .booleanAttributeType, defaultValue: false),
            attr("createdAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("updatedAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
        ], constraints: [["accountID", "draftID"]])
    }

    static func userActionEntity() -> NSEntityDescription {
        let entity = entity("UserAction", [
            attr("actionID", defaultValue: ""),
            attr("accountID", defaultValue: ""),
            attr("kind", defaultValue: ""),
            // Matches the literal `"thread"` `enqueueAction` sets for every
            // newly inserted action — the only kind of target it supports today.
            attr("targetKind", defaultValue: "thread"),
            attr("targetID", defaultValue: ""),
            // Matches the literal `ActionStatus.pending` `enqueueAction` sets
            // for every newly inserted action.
            attr("status", defaultValue: ActionStatus.pending.rawValue),
            // Matches the literal `Int64(0)` `enqueueAction` sets for every
            // newly inserted action.
            attr("tryCount", .integer64AttributeType, defaultValue: Int64(0)),
            attr("lastError", optional: true),
            attr("executeAfter", .dateAttributeType, optional: true),
            attr("dedupeKey", defaultValue: ""),
            attr("operationRequestID", optional: true),
            attr("payload", optional: true),
            attr("createdAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("updatedAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            // Per-account order of intents; the fold replays and the queue claims in this order.
            attr("sequence", .integer64AttributeType, defaultValue: Int64(0)),
            // True from Gmail accepting a mailbox action until a sync read that began after that
            // commits. Until then the action stays in the prediction fold, so a read that started
            // before Gmail applied the change cannot visibly undo it.
            attr("awaitingSyncEcho", .booleanAttributeType, defaultValue: false),
            // The sync-read epoch current when Gmail accepted the action (`beginSyncRead`).
            attr("acceptedEpoch", .integer64AttributeType, defaultValue: Int64(0)),
            // Transport failures while online. Offline waits and rate-limit retries do not count
            // toward `NativeActionQueue.maxTransportAttempts`.
            attr("transportFailures", .integer64AttributeType, defaultValue: Int64(0)),
        ], constraints: [["actionID"]])

        let byStatusExecuteAfter = NSFetchIndexDescription(
            name: "byStatusExecuteAfter",
            elements: [
                NSFetchIndexElementDescription(property: entity.attributesByName["status"]!, collationType: .binary),
                NSFetchIndexElementDescription(property: entity.attributesByName["executeAfter"]!, collationType: .binary),
            ]
        )
        // The prediction fold reads every intent for one thread on each sync write.
        let byAccountTarget = NSFetchIndexDescription(
            name: "byAccountTarget",
            elements: [
                NSFetchIndexElementDescription(property: entity.attributesByName["accountID"]!, collationType: .binary),
                NSFetchIndexElementDescription(property: entity.attributesByName["targetID"]!, collationType: .binary),
            ]
        )
        let byAccountSequence = NSFetchIndexDescription(
            name: "byAccountSequence",
            elements: [
                NSFetchIndexElementDescription(property: entity.attributesByName["accountID"]!, collationType: .binary),
                NSFetchIndexElementDescription(property: entity.attributesByName["sequence"]!, collationType: .binary),
            ]
        )
        entity.indexes = [byStatusExecuteAfter, byAccountTarget, byAccountSequence]
        return entity
    }

    static func mailOperationRecordEntity() -> NSEntityDescription {
        let entity = entity("MailOperationRecord", [
            attr("accountID", defaultValue: ""),
            attr("requestID", defaultValue: ""),
            attr("operationID", defaultValue: ""),
            attr("inputFingerprint", defaultValue: ""),
            attr("state", defaultValue: "inProgress"),
            attr("createdAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("completedAt", .dateAttributeType, optional: true),
            attr("envelopeData", .binaryDataAttributeType, optional: true),
            attr("accountHash", defaultValue: ""),
            attr("resourceHashesData", .binaryDataAttributeType, defaultValue: Data()),
            attr("actorKind", defaultValue: ""),
            attr("actorSessionHash", optional: true),
            attr("risk", defaultValue: ""),
            attr("approvalOutcome", defaultValue: "notEvaluated"),
            attr("resultCode", defaultValue: ""),
            attr("durationMilliseconds", .integer64AttributeType, defaultValue: Int64(0)),
        ], constraints: [["accountID", "requestID"]])

        return entity
    }

    static func identityEntity() -> NSEntityDescription {
        entity("Identity", [
            attr("accountID", defaultValue: ""),
            attr("email", defaultValue: ""),
            attr("displayName", optional: true),
            attr("replyToAddress", optional: true),
            attr("signatureHTML", optional: true),
            // Matches `setIdentitySignature`'s own `?? false` fallback for a
            // freshly inserted identity.
            attr("isPrimary", .booleanAttributeType, defaultValue: false),
        ], constraints: [["accountID", "email"]])
    }

    static func metaEntity() -> NSEntityDescription {
        entity("Meta", [
            attr("accountID", defaultValue: ""),
            attr("key", defaultValue: ""),
            attr("value", defaultValue: ""),
        ], constraints: [["accountID", "key"]])
    }

    static func domainAvatarEntity() -> NSEntityDescription {
        let entity = entity("DomainAvatar", [
            attr("domain", defaultValue: ""),
            attr("imageData", .binaryDataAttributeType, optional: true),
            attr("fetchedAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
        ], constraints: [["domain"]])

        let byDomain = NSFetchIndexDescription(
            name: "byDomain",
            elements: [
                NSFetchIndexElementDescription(property: entity.attributesByName["domain"]!, collationType: .binary),
            ]
        )
        entity.indexes = [byDomain]
        return entity
    }

    static func contactIndexEntity() -> NSEntityDescription {
        let entity = entity("ContactIndex", [
            attr("accountID", defaultValue: ""),
            attr("email", defaultValue: ""),
            attr("normalizedEmail", defaultValue: ""),
            attr("displayName", optional: true),
            attr("normalizedName", defaultValue: ""),
            attr("firstSeenAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
            attr("nameSeenAt", .dateAttributeType, optional: true),
            attr("lastSeenAt", .dateAttributeType, defaultValue: Date(timeIntervalSince1970: 0)),
        ], constraints: [["accountID", "email"]])
        entity.indexes = [
            NSFetchIndexDescription(
                name: "byAccountContactEmail",
                elements: [
                    NSFetchIndexElementDescription(property: entity.attributesByName["accountID"]!, collationType: .binary),
                    NSFetchIndexElementDescription(property: entity.attributesByName["normalizedEmail"]!, collationType: .binary),
                ]
            ),
            NSFetchIndexDescription(
                name: "byAccountContactName",
                elements: [
                    NSFetchIndexElementDescription(property: entity.attributesByName["accountID"]!, collationType: .binary),
                    NSFetchIndexElementDescription(property: entity.attributesByName["normalizedName"]!, collationType: .binary),
                ]
            ),
        ]
        return entity
    }

    static func entity(
        _ name: String,
        _ properties: [NSPropertyDescription],
        constraints: [[String]] = []
    ) -> NSEntityDescription {
        let entity = NSEntityDescription()
        entity.name = name
        entity.managedObjectClassName = "NSManagedObject"
        entity.properties = properties
        entity.uniquenessConstraints = constraints
        return entity
    }

    static func attr(
        _ name: String,
        _ type: NSAttributeType = .stringAttributeType,
        optional: Bool = false,
        defaultValue: Any? = nil
    ) -> NSAttributeDescription {
        let attr = NSAttributeDescription()
        attr.name = name
        attr.attributeType = type
        attr.isOptional = optional
        attr.defaultValue = defaultValue
        return attr
    }
}
