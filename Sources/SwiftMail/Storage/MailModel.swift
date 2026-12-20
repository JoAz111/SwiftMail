// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    static func makeModel() -> NSManagedObjectModel {
        let model = NSManagedObjectModel()
        let account = accountEntity()
        let operationRecord = mailOperationRecordEntity()
        let thread = threadEntity()
        let message = messageEntity()
        connectOperations(operationRecord, to: account)
        connectMessages(message, to: thread)
        indexThreads(thread)
        indexMessages(message)
        let entities = [
            account,
            thread,
            message,
            messageContentEntity(),
            attachmentEntity(),
            legacySenderDecisionEntity(),
            snoozedItemEntity(),
            followUpReminderEntity(),
            draftEntity(),
            userActionEntity(),
            identityEntity(),
            metaEntity(),
            operationRecord,
            domainAvatarEntity(),
            contactIndexEntity(),
        ]
        model.entities = entities + calendarModel()
        return model
    }

    private static func connectOperations(_ operationRecord: NSEntityDescription, to account: NSEntityDescription) {
        let operationRecords = NSRelationshipDescription()
        operationRecords.name = "operationRecords"
        operationRecords.destinationEntity = operationRecord
        operationRecords.isOptional = true
        operationRecords.isOrdered = false
        operationRecords.minCount = 0
        operationRecords.maxCount = 0
        operationRecords.deleteRule = .cascadeDeleteRule
        let operationAccount = NSRelationshipDescription()
        operationAccount.name = "account"
        operationAccount.destinationEntity = account
        operationAccount.isOptional = false
        operationAccount.minCount = 1
        operationAccount.maxCount = 1
        operationAccount.deleteRule = .nullifyDeleteRule
        operationRecords.inverseRelationship = operationAccount
        operationAccount.inverseRelationship = operationRecords
        account.properties.append(operationRecords)
        operationRecord.properties.append(operationAccount)
        operationRecord.indexes = [
            NSFetchIndexDescription(
                name: "byAccountRequest",
                elements: [
                    NSFetchIndexElementDescription(
                        property: operationRecord.attributesByName["accountID"]!,
                        collationType: .binary
                    ),
                    NSFetchIndexElementDescription(
                        property: operationRecord.attributesByName["requestID"]!,
                        collationType: .binary
                    ),
                ]
            )
        ]
    }

    private static func connectMessages(_ message: NSEntityDescription, to thread: NSEntityDescription) {
        let messages = NSRelationshipDescription()
        messages.name = "messages"
        messages.destinationEntity = message
        messages.isOptional = true
        messages.isOrdered = false
        messages.minCount = 0
        messages.maxCount = 0
        messages.deleteRule = .nullifyDeleteRule
        let owner = NSRelationshipDescription()
        owner.name = "thread"
        owner.destinationEntity = thread
        owner.isOptional = true
        owner.minCount = 0
        owner.maxCount = 1
        owner.deleteRule = .nullifyDeleteRule
        messages.inverseRelationship = owner
        owner.inverseRelationship = messages
        thread.properties.append(messages)
        message.properties.append(owner)
    }

    private static func indexThreads(_ thread: NSEntityDescription) {
        let byAccountLastMessageAt = NSFetchIndexDescription(
            name: "byAccountLastMessageAt",
            elements: [
                NSFetchIndexElementDescription(
                    property: thread.attributesByName["accountID"]!,
                    collationType: .binary
                ),
                NSFetchIndexElementDescription(
                    property: thread.attributesByName["lastMessageAt"]!,
                    collationType: .binary
                ),
            ]
        )
        let byAccountMailboxLastMessageAt = NSFetchIndexDescription(
            name: "byAccountMailboxLastMessageAt",
            elements: [
                NSFetchIndexElementDescription(
                    property: thread.attributesByName["accountID"]!,
                    collationType: .binary
                ),
                NSFetchIndexElementDescription(
                    property: thread.attributesByName["labels"]!,
                    collationType: .binary
                ),
                NSFetchIndexElementDescription(
                    property: thread.attributesByName["lastMessageAt"]!,
                    collationType: .binary
                ),
            ]
        )
        func threadIndex(_ name: String, properties: [String]) -> NSFetchIndexDescription {
            NSFetchIndexDescription(
                name: name,
                elements: properties.map {
                    NSFetchIndexElementDescription(
                        property: thread.attributesByName[$0]!,
                        collationType: .binary
                    )
                }
            )
        }
        // Assign indexes after relationships are appended. Reassigning an
        // entity's properties can discard index descriptions already attached
        // by the entity factory.
        thread.indexes = [
            byAccountLastMessageAt,
            byAccountMailboxLastMessageAt,
            threadIndex("byAccountInboxLastMessageAt", properties: ["accountID", "inInbox", "lastMessageAt"]),
            threadIndex("byAccountSentLastMessageAt", properties: ["accountID", "inSent", "lastMessageAt"]),
            threadIndex("byAccountDraftLastMessageAt", properties: ["accountID", "inDraft", "lastMessageAt"]),
            threadIndex("byAccountSpamLastMessageAt", properties: ["accountID", "inSpam", "lastMessageAt"]),
            threadIndex("byAccountTrashLastMessageAt", properties: ["accountID", "inTrash", "lastMessageAt"]),
            threadIndex("byAccountStarredLastMessageAt", properties: ["accountID", "starred", "lastMessageAt"]),
            threadIndex(
                "byAccountSpamTrashLastMessageAt",
                properties: ["accountID", "inSpam", "inTrash", "lastMessageAt"]
            ),
        ]
    }

    private static func indexMessages(_ message: NSEntityDescription) {
        message.indexes = [
            NSFetchIndexDescription(
                name: "byAccountThreadDate",
                elements: [
                    NSFetchIndexElementDescription(
                        property: message.attributesByName["accountID"]!,
                        collationType: .binary
                    ),
                    NSFetchIndexElementDescription(
                        property: message.attributesByName["threadID"]!,
                        collationType: .binary
                    ),
                    NSFetchIndexElementDescription(
                        property: message.attributesByName["date"]!,
                        collationType: .binary
                    ),
                ]
            )
        ]
    }
}
