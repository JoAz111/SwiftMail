// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    static func containsCoreDataError(_ error: Error, code: Int) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == code {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? Error,
           containsCoreDataError(underlying, code: code) {
            return true
        }
        if let detailed = error.userInfo[NSDetailedErrorsKey] as? [Error] {
            return detailed.contains { containsCoreDataError($0, code: code) }
        }
        return false
    }

    static func defaultStoreURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("SwiftMail", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("SwiftMail.sqlite")
    }

    static func account(from object: NSManagedObject) -> Account? {
        guard
            let id = object.value(forKey: "accountID") as? String,
            let email = object.value(forKey: "email") as? String
        else {
            return nil
        }
        return Account(
            id: id,
            email: email,
            displayName: object.value(forKey: "displayName") as? String,
            avatarColor: (object.value(forKey: "avatarColor") as? String) ?? "#505058"
        )
    }

    func fetchOrInsertMessage(
        accountID: String,
        gmailMessageID: String,
        entityName: String,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject {
        let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
        request.predicate = NSPredicate(
            format: "accountID == %@ AND gmailMessageID == %@",
            accountID,
            gmailMessageID
        )
        return try context.fetch(request).first
            ?? NSEntityDescription.insertNewObject(forEntityName: entityName, into: context)
    }

    func fetchFirst(
        entityName: String,
        predicate: NSPredicate,
        in context: NSManagedObjectContext
    ) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: entityName)
        request.predicate = predicate
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    func markOutgoingAttachmentDraftCleanup(
        accountID: String,
        draftID: String,
        in context: NSManagedObjectContext
    ) throws {
        let key = Self.outgoingAttachmentDraftCleanupMetaKeyPrefix + draftID
        let data = try JSONSerialization.data(
            withJSONObject: ["draftID": draftID, "status": "pendingDeleteCleanup"],
            options: [.sortedKeys]
        )
        let marker = try fetchOrInsertMeta(accountID: accountID, key: key, in: context)
        marker.setValue(accountID, forKey: "accountID")
        marker.setValue(key, forKey: "key")
        marker.setValue(String(decoding: data, as: UTF8.self), forKey: "value")
    }

    func fetchOrInsertMeta(accountID: String, key: String, in context: NSManagedObjectContext) throws -> NSManagedObject {
        try fetchFirst(
            entityName: "Meta",
            predicate: NSPredicate(format: "accountID == %@ AND key == %@", accountID, key),
            in: context
        ) ?? NSEntityDescription.insertNewObject(forEntityName: "Meta", into: context)
    }

    func hasUnresolvedSendIntent(
        accountID: String,
        draftID: String,
        in context: NSManagedObjectContext
    ) throws -> Bool {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Meta")
        request.predicate = NSPredicate(
            format: "accountID == %@ AND key BEGINSWITH %@",
            accountID,
            Self.sentReconciliationMetaKeyPrefix
        )
        for row in try context.fetch(request) {
            guard let value = row.value(forKey: "value") as? String,
                  let data = value.data(using: .utf8),
                  let marker = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                // An unreadable account-scoped intent cannot prove which
                // draft Gmail may already have accepted. Block explicit draft
                // sends in this account; nil-draft sends never call this scan.
                return true
            }
            guard let markerDraftID = marker["draftID"] as? String,
                  !markerDraftID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                // This can be a historical malformed marker or a valid
                // intent-only send. Neither can safely be attributed to a
                // particular draft, so explicit draft sends fail closed.
                return true
            }
            // Once a marker identifies its draft, any incomplete or unknown
            // status is still unresolved state for that draft. A marker is
            // deleted on terminal success, so its mere presence must block.
            if markerDraftID == draftID { return true }
        }
        return false
    }

    func fetchOrInsertDomainAvatar(domain: String, in context: NSManagedObjectContext) throws -> NSManagedObject {
        try fetchFirst(
            entityName: "DomainAvatar",
            predicate: NSPredicate(format: "domain == %@", domain),
            in: context
        ) ?? NSEntityDescription.insertNewObject(forEntityName: "DomainAvatar", into: context)
    }

    func fetchOrInsertIdentity(accountID: String, email: String, in context: NSManagedObjectContext) throws -> NSManagedObject {
        try fetchFirst(
            entityName: "Identity",
            predicate: NSPredicate(format: "accountID == %@ AND email == %@", accountID, email),
            in: context
        ) ?? NSEntityDescription.insertNewObject(forEntityName: "Identity", into: context)
    }

    func deleteMessageArtifacts(accountID: String, gmailMessageID: String, in context: NSManagedObjectContext) throws {
        let contentRequest = NSFetchRequest<NSManagedObject>(entityName: "MessageContent")
        contentRequest.predicate = NSPredicate(
            format: "accountID == %@ AND gmailMessageID == %@",
            accountID,
            gmailMessageID
        )
        for content in try context.fetch(contentRequest) {
            context.delete(content)
        }

        let attachmentRequest = NSFetchRequest<NSManagedObject>(entityName: "Attachment")
        attachmentRequest.predicate = NSPredicate(
            format: "accountID == %@ AND gmailMessageID == %@",
            accountID,
            gmailMessageID
        )
        for attachment in try context.fetch(attachmentRequest) {
            context.delete(attachment)
        }
    }
}

extension NSManagedObject {
    /// Sets `value` only when it differs from the stored one. Core Data marks an object updated
    /// (so the context saves and posts it) even when the new value equals the old one.
    /// - Returns: Whether the value changed.
    @discardableResult
    func setIfChanged(_ value: Any?, forKey key: String) -> Bool {
        guard (self.value(forKey: key) as? NSObject) != (value as? NSObject) else { return false }
        setValue(value, forKey: key)
        return true
    }
}
