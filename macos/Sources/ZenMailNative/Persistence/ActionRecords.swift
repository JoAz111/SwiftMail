// SPDX-License-Identifier: MIT

import CoreData
import Foundation

extension MailPersistenceController {
    func updateAction(actionID: String, mutation: (NSManagedObject) throws -> Void) throws {
        try actionMutationQueue.sync {
            let context = newBackgroundContext()
            var capturedError: Error?
            context.performAndWait {
                do {
                    let action = try fetchAction(actionID: actionID, in: context)
                    try mutation(action)
                    action.setValue(Date(), forKey: "updatedAt")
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

    func fetchAction(actionID: String, in context: NSManagedObjectContext) throws -> NSManagedObject {
        let request = NSFetchRequest<NSManagedObject>(entityName: "UserAction")
        request.predicate = NSPredicate(format: "actionID == %@", actionID)
        request.fetchLimit = 1
        guard let action = try context.fetch(request).first else {
            throw NSError(domain: "MailPersistenceController", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "Missing user action \(actionID)."
            ])
        }
        return action
    }

    func nativeUserAction(from action: NSManagedObject) throws -> NativeUserAction {
        guard
            let actionID = action.value(forKey: "actionID") as? String,
            let accountID = action.value(forKey: "accountID") as? String,
            let kindRawValue = action.value(forKey: "kind") as? String,
            let kind = NativeActionKind(rawValue: kindRawValue),
            let targetID = action.value(forKey: "targetID") as? String,
            let statusRawValue = action.value(forKey: "status") as? String,
            let status = ActionStatus(rawValue: statusRawValue),
            let dedupeKey = action.value(forKey: "dedupeKey") as? String,
            let createdAt = action.value(forKey: "createdAt") as? Date,
            let updatedAt = action.value(forKey: "updatedAt") as? Date,
            let payload = decodeJSON(NativeUserActionPayload.self, from: action.value(forKey: "payload") as? String)
        else {
            throw NSError(domain: "MailPersistenceController", code: 422, userInfo: [
                NSLocalizedDescriptionKey: "Invalid user action row."
            ])
        }

        let operationRequestID: UUID?
        if let rawRequestID = action.value(forKey: "operationRequestID") as? String {
            guard let decodedRequestID = UUID(uuidString: rawRequestID) else {
                throw NSError(domain: "MailPersistenceController", code: 422, userInfo: [
                    NSLocalizedDescriptionKey: "Invalid user action correlation."
                ])
            }
            operationRequestID = decodedRequestID
        } else {
            operationRequestID = nil
        }

        return NativeUserAction(
            actionID: actionID,
            accountID: accountID,
            kind: kind,
            targetID: targetID,
            status: status,
            tryCount: Int(action.value(forKey: "tryCount") as? Int64 ?? 0),
            lastError: action.value(forKey: "lastError") as? String,
            executeAfter: action.value(forKey: "executeAfter") as? Date,
            dedupeKey: dedupeKey,
            operationRequestID: operationRequestID,
            payload: payload,
            createdAt: createdAt,
            updatedAt: updatedAt,
            transportFailures: Int(action.value(forKey: "transportFailures") as? Int64 ?? 0)
        )
    }
}
