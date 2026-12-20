// SPDX-License-Identifier: MIT

import Foundation

enum DecodedInput {
    case search(SearchMailInput)
    case getThread(GetThreadInput)
    case getMessages(GetThreadMessagesInput)
    case thread(ThreadOperationInput)
    case label(LabelThreadInput)
    case snooze(SnoozeThreadInput)
    case followUp(SetFollowUpReminderInput)
    case draft(DraftOperationInput)
    case deleteDraft(DeleteDraftInput)
    case send(SendMailInput)
    case respondToInvite(RespondToInviteInput)
    case undoSend(UndoSendInput)

    var schemaVersion: Int {
        switch self {
        case .search(let value):
            return value.schemaVersion
        case .getThread(let value):
            return value.schemaVersion
        case .getMessages(let value):
            return value.schemaVersion
        case .thread(let value):
            return value.schemaVersion
        case .label(let value):
            return value.schemaVersion
        case .snooze(let value):
            return value.schemaVersion
        case .followUp(let value):
            return value.schemaVersion
        case .draft(let value):
            return value.schemaVersion
        case .deleteDraft(let value):
            return value.schemaVersion
        case .send(let value):
            return value.schemaVersion
        case .respondToInvite(let value):
            return value.schemaVersion
        case .undoSend(let value):
            return value.schemaVersion
        }
    }

    var threadID: String? {
        switch self {
        case .getThread(let value):
            return value.threadID
        case .getMessages(let value):
            return value.threadID
        case .thread(let value):
            return value.threadID
        case .label(let value):
            return value.threadID
        case .snooze(let value):
            return value.threadID
        case .followUp(let value):
            return value.threadID
        case .respondToInvite(let value):
            return value.threadID
        case .search, .draft, .deleteDraft, .send, .undoSend:
            return nil
        }
    }

    var draftID: String? {
        switch self {
        case .draft(let value):
            return value.draftID
        case .deleteDraft(let value):
            return value.draftID
        case .send(let value):
            return value.email.draftID
        case .search, .getThread, .getMessages, .thread, .label, .snooze, .followUp, .respondToInvite, .undoSend:
            return nil
        }
    }

    func canonicalData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        switch self {
        case .search(let value):
            return try encoder.encode(value)
        case .getThread(let value):
            return try encoder.encode(value)
        case .getMessages(let value):
            return try encoder.encode(value)
        case .thread(let value):
            return try encoder.encode(value)
        case .label(let value):
            return try encoder.encode(value)
        case .snooze(let value):
            return try encoder.encode(value)
        case .followUp(let value):
            return try encoder.encode(value)
        case .draft(let value):
            return try encoder.encode(value)
        case .deleteDraft(let value):
            return try encoder.encode(value)
        case .send(let value):
            return try encoder.encode(value)
        case .respondToInvite(let value):
            return try encoder.encode(value)
        case .undoSend(let value):
            return try encoder.encode(value)
        }
    }
}

/// Operations whose execution has no crash-recovery-specific dispatch path.
/// Create and delete are intentionally unrepresentable here so generic code
/// cannot accidentally duplicate their safety-sensitive state machines.
enum StandardEngineInput {
    case search(SearchMailInput)
    case getThread(GetThreadInput)
    case getMessages(GetThreadMessagesInput)
    case thread(ThreadOperationInput)
    case label(LabelThreadInput)
    case snooze(SnoozeThreadInput)
    case followUp(SetFollowUpReminderInput)
    case updateDraft(DraftOperationInput)

    var decodedInput: DecodedInput {
        switch self {
        case .search(let value): return .search(value)
        case .getThread(let value): return .getThread(value)
        case .getMessages(let value): return .getMessages(value)
        case .thread(let value): return .thread(value)
        case .label(let value): return .label(value)
        case .snooze(let value): return .snooze(value)
        case .followUp(let value): return .followUp(value)
        case .updateDraft(let value): return .draft(value)
        }
    }
}

enum InputDecodeError: Error {
    case unsupportedOperation
}
