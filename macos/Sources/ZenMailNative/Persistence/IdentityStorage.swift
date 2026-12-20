// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func domainAvatar(domain: String) throws -> DomainAvatarCacheEntry {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "DomainAvatar")
            request.predicate = NSPredicate(format: "domain == %@", domain)
            request.fetchLimit = 1
            guard let saved = try context.fetch(request).first else {
                return .missing
            }
            guard let data = saved.value(forKey: "imageData") as? Data else {
                return .fallback
            }
            return .image(data)
        }
    }

    func upsertDomainAvatar(domain: String, imageData: Data?, fetchedAt: Date = Date()) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let saved = try fetchOrInsertDomainAvatar(domain: domain, in: context)
                    saved.setValue(domain, forKey: "domain")
                    saved.setValue(imageData, forKey: "imageData")
                    saved.setValue(fetchedAt, forKey: "fetchedAt")
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }

    func deleteMetaValue(accountID: String, key: String, matching version: String? = nil) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Meta")
                    request.predicate = NSPredicate(format: "accountID == %@ AND key == %@", accountID, key)
                    for value in try context.fetch(request) {
                        if let version, value.value(forKey: "value") as? String != version { continue }
                        context.delete(value)
                    }
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }

    func identities(accountID: String) throws -> [SendAsIdentity] {
        let context = readContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "Identity")
            request.predicate = NSPredicate(format: "accountID == %@", accountID)
            request.sortDescriptors = [
                NSSortDescriptor(key: "isPrimary", ascending: false),
                NSSortDescriptor(key: "email", ascending: true),
            ]
            return try context.fetch(request).compactMap { identity in
                guard let email = identity.value(forKey: "email") as? String else {
                    return nil
                }
                return SendAsIdentity(
                    email: email,
                    displayName: identity.value(forKey: "displayName") as? String,
                    signatureHTML: (identity.value(forKey: "signatureHTML") as? String) ?? "",
                    isPrimary: identity.value(forKey: "isPrimary") as? Bool ?? false
                )
            }
        }
    }

    func setIdentitySignature(accountID: String, email: String, signatureHTML: String) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let identity = try fetchOrInsertIdentity(accountID: accountID, email: email, in: context)
                    identity.setValue(accountID, forKey: "accountID")
                    identity.setValue(email, forKey: "email")
                    identity.setValue(signatureHTML, forKey: "signatureHTML")
                    identity.setValue(identity.value(forKey: "isPrimary") as? Bool ?? false, forKey: "isPrimary")
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }

    func upsertIdentity(accountID: String, identity: SendAsIdentity) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let saved = try fetchOrInsertIdentity(accountID: accountID, email: identity.email, in: context)
                    saved.setValue(accountID, forKey: "accountID")
                    saved.setValue(identity.email, forKey: "email")
                    saved.setValue(identity.displayName, forKey: "displayName")
                    saved.setValue(identity.signatureHTML, forKey: "signatureHTML")
                    saved.setValue(identity.isPrimary, forKey: "isPrimary")
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }

    func replaceIdentities(accountID: String, identities: [SendAsIdentity]) throws {
        try accountMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let emails = Set(identities.map(\.email))
                    let request = NSFetchRequest<NSManagedObject>(entityName: "Identity")
                    request.predicate = NSPredicate(format: "accountID == %@", accountID)
                    for saved in try context.fetch(request) {
                        guard let email = saved.value(forKey: "email") as? String, emails.contains(email) else {
                            context.delete(saved)
                            continue
                        }
                    }
                    for identity in identities {
                        let saved = try fetchOrInsertIdentity(accountID: accountID, email: identity.email, in: context)
                        saved.setValue(accountID, forKey: "accountID")
                        saved.setValue(identity.email, forKey: "email")
                        saved.setValue(identity.displayName, forKey: "displayName")
                        saved.setValue(identity.signatureHTML, forKey: "signatureHTML")
                        saved.setValue(identity.isPrimary, forKey: "isPrimary")
                    }
                    if context.hasChanges {
                        try context.save()
                    }
                } catch {
                    capturedError = error
                }
            }
            if let capturedError {
                throw capturedError
            }
        }
    }

    func contacts(accountID: String, query: String, limit: Int) throws -> [Contact] {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedQuery.count >= 2, limit > 0 else { return [] }

        let context = projectionContext
        return try context.performAndWait {
            let request = NSFetchRequest<NSManagedObject>(entityName: "ContactIndex")
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "accountID == %@", accountID),
                NSCompoundPredicate(orPredicateWithSubpredicates: [
                    NSPredicate(format: "normalizedEmail CONTAINS %@", normalizedQuery),
                    NSPredicate(format: "normalizedName CONTAINS %@", normalizedQuery),
                ]),
            ])
            request.sortDescriptors = [
                NSSortDescriptor(key: "normalizedName", ascending: true),
                NSSortDescriptor(key: "normalizedEmail", ascending: true),
            ]
            request.fetchLimit = limit
            return try context.fetch(request).compactMap { row in
                guard let email = row.value(forKey: "email") as? String else { return nil }
                return Contact(
                    email: email,
                    name: row.value(forKey: "displayName") as? String
                )
            }
        }
    }
}
