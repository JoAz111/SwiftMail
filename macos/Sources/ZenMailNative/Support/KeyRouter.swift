// SPDX-License-Identifier: MIT

// Normalizes AppKit keyboard events and maps them to semantic ZenMail actions for the
// currently focused surface. It does not execute actions or consume events; `ContentView`
// decides whether a returned action should stop event propagation.

import AppKit

/// A normalized keypress, built from an NSEvent (or directly, for tests).
struct KeyPress: Equatable {
    var chars: String
    var isReturn = false
    var isEscape = false
    var isTab = false
    var isUp = false
    var isDown = false
    var shift = false
    var command = false
    var option = false
    var control = false
    var isRepeat = false

    init(chars: String, isReturn: Bool = false, isEscape: Bool = false, isTab: Bool = false,
         isUp: Bool = false, isDown: Bool = false, shift: Bool = false, command: Bool = false,
         option: Bool = false, control: Bool = false, isRepeat: Bool = false) {
        self.chars = chars; self.isReturn = isReturn; self.isEscape = isEscape; self.isTab = isTab
        self.isUp = isUp; self.isDown = isDown; self.shift = shift; self.command = command
        self.option = option; self.control = control; self.isRepeat = isRepeat
    }

    init(event: NSEvent) {
        self.chars = (event.charactersIgnoringModifiers ?? "").lowercased()
        let m = event.modifierFlags
        self.shift = m.contains(.shift)
        self.command = m.contains(.command)
        self.option = m.contains(.option)
        self.control = m.contains(.control)
        self.isRepeat = event.isARepeat
        switch event.keyCode {
        case 36, 76: self.isReturn = true
        case 53: self.isEscape = true
        case 48: self.isTab = true
        case 126: self.isUp = true
        case 125: self.isDown = true
        default: break
        }
    }
}

enum KeyAction: Equatable {
    case selectNext, selectPrevious, openSelected, back
    case scrollReadingPane(ReadingScrollDirection)
    case archive, snooze, markUnread, toggleStarred, trash, spam
    case labels
    case reply, replyAll, forward, compose
    case undoSend
    case commandPalette, zen, toggleSidebar, toggleSettings
    case selectAccount(Int)
    case beginMailboxShortcut, selectMailbox(Mailbox)
    case cycleCategory(Int)
    case closeOverlay
    case closeReplyCard
}

enum ReadingScrollDirection: Int, Equatable, Sendable {
    case up = -1
    case down = 1
}

enum KeyContext { case list, reading, commandPalette, textOverlay, replyCard, zen, settings }

enum KeyRouter {
    enum CalendarAction {
        case settings, sidebar, refresh, search, today, create, mode(ScheduleMode), step(Int)
    }

    static func calendarAction(_ p: KeyPress, keyCode: UInt16, editing: Bool) -> CalendarAction? {
        guard !p.control, !p.option, !p.shift else { return nil }
        if p.command {
            switch p.chars {
            case ",": return .settings
            case "s": return .sidebar
            case "r": return .refresh
            case "f": return .search
            default: return nil
            }
        }
        guard !editing else { return nil }
        switch p.chars {
        case "t": return .today
        case "d": return .mode(.day)
        case "w": return .mode(.week)
        case "m": return .mode(.month)
        case "a": return .mode(.agenda)
        case "n", "c": return .create
        default:
            if keyCode == 123 { return .step(-1) }
            if keyCode == 124 { return .step(1) }
            return nil
        }
    }

    static let mailboxShortcutInterval: TimeInterval = 2

    static func supportsMailboxShortcuts(in context: KeyContext) -> Bool {
        switch context {
        case .list, .reading, .zen:
            true
        case .commandPalette, .textOverlay, .replyCard, .settings:
            false
        }
    }

    /// Whether a real text responder should receive this key instead of the
    /// app shortcut router. Hidden, prewarmed editors can remain first
    /// responder after their overlay closes, so mailbox contexts must never
    /// defer solely because AppKit still reports an NSTextView.
    static func defersToTextEditor(_ p: KeyPress, context: KeyContext) -> Bool {
        if p.isEscape { return false }
        switch context {
        case .list, .reading, .zen:
            return false
        case .settings:
            return !(p.command && p.chars == ",")
        case .replyCard, .commandPalette, .textOverlay:
            return true
        }
    }

    /// Pure mapping from a keypress + context to an action. Returns nil when unhandled
    /// (the event is then allowed to propagate normally).
    static func action(_ p: KeyPress, context: KeyContext) -> KeyAction? {
        if p.control, !p.command, !p.option, !p.shift,
           context != .replyCard, context != .textOverlay, context != .commandPalette,
           let digit = Int(p.chars), (1...9).contains(digit) {
            return .selectAccount(digit - 1)
        }
        switch context {
        case .replyCard:
            if p.isEscape { return .closeReplyCard }
            if p.command {
                switch p.chars {
                case "s": return .toggleSidebar
                case ",": return .toggleSettings
                default: return nil
                }
            }
            return nil
        case .commandPalette:
            if p.isEscape || (p.command && p.chars == "k") { return .closeOverlay }
            if p.isReturn { return .openSelected }
            if p.isDown || (p.isTab && !p.shift) { return .selectNext }
            if p.isUp || (p.isTab && p.shift) { return .selectPrevious }
            return nil
        case .textOverlay:
            return p.isEscape ? .closeOverlay : nil
        case .zen:
            if p.isEscape { return .closeOverlay }
            if p.command { return p.chars == "z" && !p.isRepeat ? .undoSend : nil }
            if p.isReturn { return .replyAll }
            switch p.chars {
            case "g" where isBareMailboxPrefix(p): return .beginMailboxShortcut
            case "z": return .closeOverlay
            case "e": return .archive
            case "h": return .snooze
            case "l": return .labels
            case "u": return .markUnread
            case "s": return .toggleStarred
            case "r": return .reply
            case "f": return .forward
            case "j", " ": return .selectNext
            case "k": return .selectPrevious
            default: return nil
            }
        case .settings:
            if p.isEscape { return .toggleSettings }
            if p.command, p.chars == "," { return .toggleSettings }
            return nil
        case .list, .reading:
            if p.command {
                switch p.chars {
                case "k": return .commandPalette
                case "s": return .toggleSidebar
                case ",": return .toggleSettings
                case "z" where !p.isRepeat: return .undoSend
                default: return nil
                }
            }
            if p.isEscape { return context == .reading ? .back : nil }
            if p.isReturn { return context == .reading ? .replyAll : .openSelected }
            if p.isTab, !p.option, !p.control {
                return .cycleCategory(p.shift ? -1 : 1)
            }
            if p.isDown {
                return context == .reading ? .scrollReadingPane(.down) : .selectNext
            }
            if p.isUp {
                return context == .reading ? .scrollReadingPane(.up) : .selectPrevious
            }
            switch p.chars {
            case "g" where isBareMailboxPrefix(p): return .beginMailboxShortcut
            case "j": return .selectNext
            case "k": return .selectPrevious
            case "e": return .archive
            case "h": return .snooze
            case "l": return .labels
            case "u": return .markUnread
            case "s": return .toggleStarred
            case "r": return .reply
            case "f": return .forward
            case "c": return .compose
            case "z": return .zen
            case "#" where !p.command && !p.option && !p.control && !p.isRepeat: return .trash
            case "!" where !p.command && !p.option && !p.control && !p.isRepeat: return .spam
            default: return nil
            }
        }
    }

    static func mailboxAction(afterPrefix p: KeyPress) -> KeyAction? {
        guard !p.command, !p.option, !p.control, !p.isRepeat else { return nil }
        switch p.chars {
        case "i" where !p.shift: return .selectMailbox(.inbox)
        case "s" where !p.shift: return .selectMailbox(.starred)
        case "d" where !p.shift: return .selectMailbox(.drafts)
        case "t" where !p.shift: return .selectMailbox(.sent)
        case "h" where !p.shift: return .selectMailbox(.snoozed)
        case "a" where !p.shift: return .selectMailbox(.allMail)
        case "!" where p.shift: return .selectMailbox(.spam)
        default: return nil
        }
    }

    static func consumesUnmappedMailboxKey(_ p: KeyPress) -> Bool {
        !p.command && !p.option && !p.control
    }

    private static func isBareMailboxPrefix(_ p: KeyPress) -> Bool {
        !p.shift && !p.command && !p.option && !p.control && !p.isRepeat
    }
}
