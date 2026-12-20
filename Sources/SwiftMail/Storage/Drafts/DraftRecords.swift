// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func fetchOrInsertDraft(
        accountID: String,
        draftID: String,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject {
        if let existing = try fetchDraft(
            accountID: accountID,
            draftID: draftID,
            includeTombstoned: true,
            in: context
        ) {
            return existing
        }
        return NSEntityDescription.insertNewObject(forEntityName: "Draft", into: context)
    }

    func applyDraftRequest(
        _ request: DraftSaveRequest,
        accountID: String,
        to draft: NSManagedObject
    ) {
        draft.setValue(request.draftID, forKey: "draftID")
        draft.setValue(accountID, forKey: "accountID")
        draft.setValue(request.mode.rawValue, forKey: "mode")
        draft.setValue(request.threadID, forKey: "threadID")
        draft.setValue(request.replyToRFCMessageID, forKey: "replyToRFCMessageID")
        draft.setValue(encodeJSON(request.to), forKey: "toList")
        draft.setValue(encodeJSON(request.cc), forKey: "ccList")
        draft.setValue(encodeJSON(request.bcc), forKey: "bccList")
        draft.setValue(request.subject, forKey: "subject")
        draft.setValue(request.bodyHTML, forKey: "bodyHTML")
        draft.setValue(encodeJSON(request.attachments), forKey: "attachmentsJSON")
    }

    func draftContentMatches(
        _ draft: NSManagedObject,
        request: DraftSaveRequest
    ) -> Bool {
        guard
            let to = decodeStoredDraftArray(
                String.self,
                from: draft.value(forKey: "toList") as? String
            ),
            let cc = decodeStoredDraftArray(
                String.self,
                from: draft.value(forKey: "ccList") as? String
            ),
            let bcc = decodeStoredDraftArray(
                String.self,
                from: draft.value(forKey: "bccList") as? String
            ),
            let attachments = decodeStoredDraftArray(
                OutgoingAttachment.self,
                from: draft.value(forKey: "attachmentsJSON") as? String
            )
        else {
            return false
        }
        return draft.value(forKey: "mode") as? String == request.mode.rawValue
            && draft.value(forKey: "threadID") as? String == request.threadID
            && draft.value(forKey: "replyToRFCMessageID") as? String
                == request.replyToRFCMessageID
            && to == request.to
            && cc == request.cc
            && bcc == request.bcc
            && draft.value(forKey: "subject") as? String == request.subject
            && draft.value(forKey: "bodyHTML") as? String == request.bodyHTML
            && attachments == request.attachments
    }

    /// Legacy absent arrays represent empty values; present-but-invalid JSON
    /// remains distinguishable so corruption cannot satisfy an exact match.
    private func decodeStoredDraftArray<Element: Decodable>(
        _ elementType: Element.Type,
        from encoded: String?
    ) -> [Element]? {
        guard let encoded else { return [] }
        return decodeJSON([Element].self, from: encoded)
    }

    func fetchDraft(
        accountID: String,
        draftID: String,
        includeTombstoned: Bool,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Draft")
        if includeTombstoned {
            request.predicate = NSPredicate(format: "accountID == %@ AND draftID == %@", accountID, draftID)
        } else {
            request.predicate = NSPredicate(
                format: "accountID == %@ AND draftID == %@ AND tombstoned == NO",
                accountID,
                draftID
            )
        }
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    func draftRecord(from draft: NSManagedObject) throws -> DraftRecord {
        guard
            let draftID = draft.value(forKey: "draftID") as? String,
            let storedMode = draft.value(forKey: "mode") as? String,
            let mode = DraftMode(rawValue: storedMode),
            let subject = draft.value(forKey: "subject") as? String,
            let bodyHTML = draft.value(forKey: "bodyHTML") as? String,
            let storedSyncState = draft.value(forKey: "syncState") as? String,
            let syncState = DraftSyncState(rawValue: storedSyncState),
            let updatedAt = draft.value(forKey: "updatedAt") as? Date
        else {
            throw MailPersistenceError.loadFailed(NSError(domain: "swiftmail.draft", code: 1))
        }
        let attachments: [OutgoingAttachment]
        if let encodedAttachments = draft.value(forKey: "attachmentsJSON") as? String {
            guard let decoded = decodeJSON([OutgoingAttachment].self, from: encodedAttachments) else {
                throw MailPersistenceError.loadFailed(NSError(domain: "swiftmail.draft.attachments", code: 1))
            }
            attachments = decoded
        } else {
            attachments = []
        }
        let preDeleteSyncState = draft.value(forKey: "preDeleteSyncState") as? String
        let isTombstoned = (draft.value(forKey: "tombstoned") as? Bool) == true
        let gmailDraftID = draft.value(forKey: "gmailDraftID") as? String
        return DraftRecord(
            draftID: draftID,
            mode: mode,
            threadID: draft.value(forKey: "threadID") as? String,
            replyToRFCMessageID: draft.value(forKey: "replyToRFCMessageID") as? String,
            gmailDraftID: gmailDraftID,
            to: decodeJSON([String].self, from: draft.value(forKey: "toList") as? String) ?? [],
            cc: decodeJSON([String].self, from: draft.value(forKey: "ccList") as? String) ?? [],
            bcc: decodeJSON([String].self, from: draft.value(forKey: "bccList") as? String) ?? [],
            subject: subject,
            bodyHTML: bodyHTML,
            // The terminal flag is authoritative even for legacy rows whose
            // auxiliary state predates the explicit `tombstoned` value.
            syncState: isTombstoned ? .tombstoned : syncState,
            updatedAt: updatedAt,
            createdAt: draft.value(forKey: "createdAt") as? Date ?? Date(timeIntervalSince1970: 0),
            attachments: attachments,
            requiresRemoteCreate: (draft.value(forKey: "requiresRemoteCreate") as? Bool) ?? false,
            terminalCreateMayBeUnresolved: isTombstoned
                && gmailDraftID == nil
                && ([storedSyncState, preDeleteSyncState].compactMap { $0 }.contains {
                    $0 == "creating" || $0 == "createUncertain"
                })
        )
    }

    func matchingDraftForSend(accountID: String, email: OutgoingEmail) throws -> DraftRecord? {
        guard let id = email.draftID else { return nil }
        return try draft(accountID: accountID, draftID: id)
    }
}
