// SPDX-License-Identifier: MIT
//
// This file defines the Mail Operation Catalog service boundary. It owns integration with native frameworks or external services and keeps those side effects out of SwiftUI views and observable stores.

struct MailOperationCatalog: Sendable {
    static let builtIn = try! MailOperationCatalog(descriptors: [
        descriptor(id: "searchMail", risk: .read, maximumResultCount: 50),
        descriptor(id: "getThread", risk: .read, maximumResultCount: 1),
        descriptor(id: "getThreadMessages", risk: .read, maximumResultCount: 50),
        descriptor(id: "archiveThread", risk: .mailboxMutation),
        descriptor(id: "markRead", risk: .mailboxMutation),
        descriptor(id: "markUnread", risk: .mailboxMutation),
        descriptor(id: "snoozeThread", risk: .mailboxMutation),
        descriptor(id: "setFollowUpReminder", risk: .mailboxMutation),
        descriptor(id: "trashThread", risk: .mailboxMutation),
        descriptor(id: "untrashThread", risk: .mailboxMutation),
        descriptor(id: "markSpam", risk: .mailboxMutation),
        descriptor(id: "unmarkSpam", risk: .mailboxMutation),
        descriptor(id: "starThread", risk: .mailboxMutation),
        descriptor(id: "unstarThread", risk: .mailboxMutation),
        descriptor(id: "applyLabel", risk: .mailboxMutation),
        descriptor(id: "removeLabel", risk: .mailboxMutation),
        descriptor(id: "createDraft", risk: .draftWrite),
        descriptor(id: "updateDraft", risk: .draftWrite),
        descriptor(id: "deleteDraft", risk: .destructive),
        descriptor(id: "sendMail", risk: .send),
        descriptor(id: "respondToInvite", risk: .send),
        descriptor(id: "undoSend", risk: .draftWrite),
    ])

    let descriptors: [MailOperationDescriptor]
    private let descriptorsByID: [String: MailOperationDescriptor]

    init(descriptors: [MailOperationDescriptor]) throws {
        var descriptorsByID: [String: MailOperationDescriptor] = [:]
        for descriptor in descriptors {
            guard descriptorsByID[descriptor.id] == nil else {
                throw MailOperationCatalogError.duplicateID(descriptor.id)
            }
            descriptorsByID[descriptor.id] = descriptor
        }
        self.descriptors = descriptors
        self.descriptorsByID = descriptorsByID
    }

    func descriptor(id: String) -> MailOperationDescriptor? {
        descriptorsByID[id]
    }

    private static func descriptor(
        id: String,
        risk: MailOperationRisk,
        maximumResultCount: Int? = nil
    ) -> MailOperationDescriptor {
        MailOperationDescriptor(
            id: id,
            risk: risk,
            inputSchema: MailOperationSchema(name: "\(id).input", version: 1),
            outputSchema: MailOperationSchema(name: "\(id).output", version: 1),
            maximumResultCount: maximumResultCount
        )
    }
}

enum MailOperationCatalogError: Error, Equatable, Sendable {
    case duplicateID(String)
}
