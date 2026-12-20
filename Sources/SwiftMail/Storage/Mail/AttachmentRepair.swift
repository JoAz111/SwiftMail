// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func attachmentRepairRecord(
        accountID: String,
        messageID: String,
        attachmentID: String
    ) throws -> AttachmentRepairRecord? {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
            request.predicate = NSPredicate(
                format: "accountID == %@ AND gmailMessageID == %@ AND attachmentID == %@",
                accountID,
                messageID,
                attachmentID
            )
            request.fetchLimit = 2
            let rows = try context.fetch(request)
            guard !rows.isEmpty else { return nil }
            guard rows.count == 1 else {
                throw AttachmentRepairPersistenceError.ambiguousOrCorruptRecord
            }
            let row = rows[0]
            guard !row.objectID.isTemporaryID,
                  let rowAccountID = row.value(forKey: "accountID") as? String,
                  let rowMessageID = row.value(forKey: "gmailMessageID") as? String,
                  let rowAttachmentID = row.value(forKey: "attachmentID") as? String,
                  let filename = row.value(forKey: "filename") as? String,
                  let mimeType = row.value(forKey: "mimeType") as? String,
                  rowAccountID == accountID,
                  rowMessageID == messageID,
                  rowAttachmentID == attachmentID else {
                throw AttachmentRepairPersistenceError.ambiguousOrCorruptRecord
            }
            return AttachmentRepairRecord(
                rowURI: row.objectID.uriRepresentation(),
                accountID: rowAccountID,
                messageID: rowMessageID,
                attachmentID: rowAttachmentID,
                filename: filename,
                mimeType: mimeType,
                sizeBytes: row.value(forKey: "sizeBytes") as? Int64 ?? 0,
                contentID: row.value(forKey: "contentID") as? String,
                inline: row.value(forKey: "inline") as? Bool ?? false,
                downloadedPath: row.value(forKey: "downloadedPath") as? String
            )
        }
    }

    func replaceAttachmentID(record: AttachmentRepairRecord, freshID: String) throws {
        var updatedObjectID: NSManagedObjectID?
        var capturedError: Error?
        accountMutationQueue.sync {
            let context = newBackgroundContext()
            context.mergePolicy = NSErrorMergePolicy
            context.performAndWait {
                do {
                    guard let objectID = container.persistentStoreCoordinator.managedObjectID(
                        forURIRepresentation: record.rowURI
                    ) else { throw AttachmentRepairPersistenceError.invalidRowURI }
                    let row: NSManagedObject
                    do {
                        row = try context.existingObject(with: objectID)
                    } catch {
                        throw AttachmentRepairPersistenceError.rowNotFound
                    }
                    guard row.entity.name == "Attachment",
                          row.value(forKey: "accountID") as? String == record.accountID,
                          row.value(forKey: "gmailMessageID") as? String == record.messageID else {
                        throw AttachmentRepairPersistenceError.rowNotFound
                    }

                    let ownerRequest = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
                    ownerRequest.predicate = NSPredicate(
                        format: "accountID == %@ AND gmailMessageID == %@ AND attachmentID == %@",
                        record.accountID, record.messageID, freshID
                    )
                    ownerRequest.fetchLimit = 2
                    if try context.fetch(ownerRequest).contains(where: { $0.objectID != objectID }) {
                        context.rollback()
                        throw AttachmentRepairPersistenceError.collision
                    }

                    let currentID = row.value(forKey: "attachmentID") as? String
                    if currentID == freshID { return }
                    guard currentID == record.attachmentID else {
                        context.rollback()
                        throw AttachmentRepairPersistenceError.staleState
                    }
                    row.setValue(freshID, forKey: "attachmentID")
                    do {
                        try context.save()
                    } catch {
                        context.rollback()
                        if Self.containsCoreDataError(error, code: NSManagedObjectConstraintMergeError) {
                            throw AttachmentRepairPersistenceError.collision
                        }
                        if Self.containsCoreDataError(error, code: NSPersistentStoreSaveConflictsError) {
                            throw AttachmentRepairPersistenceError.staleState
                        }
                        throw error
                    }
                    updatedObjectID = objectID
                } catch {
                    capturedError = error
                }
            }
        }

        if let capturedError { throw capturedError }
        if let updatedObjectID {
            container.viewContext.performAndWait {
                NSManagedObjectContext.mergeChanges(
                    fromRemoteContextSave: [NSUpdatedObjectsKey: [updatedObjectID]],
                    into: [container.viewContext, readContext, projectionContext]
                )
            }
        }
    }
}
