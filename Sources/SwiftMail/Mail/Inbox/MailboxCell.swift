// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

final class ConversationTableView: NSTableView {
    var makeContextMenu: ((Int) -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? {
        makeContextMenu?(row(at: convert(event.locationInWindow, from: nil)))
    }
}

final class MailboxMenuItem: NSMenuItem {
    let invoke: () -> Void
    init(_ name: String, invoke: @escaping () -> Void) {
        self.invoke = invoke
        super.init(title: name, action: #selector(performItem), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("Programmatic menu item") }
    @objc private func performItem() { invoke() }
}

final class MailboxHeading: NSTableCellView {
    let title = NSTextField(labelWithString: "")
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        title.font = .systemFont(ofSize: 12.5, weight: .semibold)
        title.textColor = AppPalette.textMutedNS
        addSubview(title)
    }
    func configure(_ text: String, date: Date?) {
        let line = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
            .foregroundColor: text == "Today" ? AppPalette.calendarTimeNS : AppPalette.textMutedNS
        ])
        if let date, text == "Today" || text == "Yesterday" {
            let day = date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            line.append(NSAttributedString(string: "   " + day, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: AppPalette.textMutedNS
            ]))
        }
        title.attributedStringValue = line
    }
    required init?(coder: NSCoder) { fatalError("Programmatic heading") }
    override func layout() {
        super.layout()
        title.frame = NSRect(x: 23, y: 10, width: max(0, bounds.width - 46), height: 18)
    }
}

final class MailboxRow: NSTableRowView {
    var canAct = false { didSet {
        if canAct != oldValue && hovered { (view(atColumn: 0) as? MailboxCell)?.setQuickActions(hovered) }
    } }
    private var hovered = false {
        didSet {
            needsDisplay = true
            (view(atColumn: 0) as? MailboxCell)?.setQuickActions(hovered)
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError("Programmatic mailbox row") }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
    }

    private var shape: NSBezierPath {
        NSBezierPath(roundedRect: bounds.insetBy(dx: 9, dy: 0.5), xRadius: 6, yRadius: 6)
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard !hovered || isSelected else {
            NSColor(AppPalette.bgHover).setFill()
            shape.fill()
            return
        }
        guard !isSelected else { return }
        NSColor.separatorColor.withAlphaComponent(0.10).setFill()
        NSRect(x: 24, y: bounds.height - 0.5, width: max(0, bounds.width - 48), height: 0.5).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let shape = self.shape
        NSColor(isEmphasized ? AppPalette.bgActive : AppPalette.bgHover).setFill()
        shape.fill()
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            shape.stroke()
        }
    }
}

enum RowAction: Int, CaseIterable {
    case archive, snooze, read, trash
}

final class MailboxCell: NSTableCellView {
    var performQuickAction: ((RowAction) -> Void)?
    private var buttons: [NSButton] = []
    var isUnread = false
    private var labelColor: ThreadListRowPresentation.UserLabel?
    var canAct: Bool { (superview as? MailboxRow)?.canAct == true }

    func setQuickActions(_ visible: Bool) {
        let show = visible && canAct && bounds.width >= 530
        if show && buttons.isEmpty {
            for action in RowAction.allCases {
                let button = NSButton(title: "", target: self, action: #selector(quickAction(_:)))
                button.isBordered = false
                button.tag = action.rawValue
                button.imagePosition = .imageOnly
                button.contentTintColor = NSColor(AppPalette.textSecondary)
                addSubview(button)
                buttons.append(button)
            }
        }
        for button in buttons { button.isHidden = !show }
        if show { updateButtons() }
        date.isHidden = show
        needsLayout = true
    }

    private func updateButtons() {
        for button in buttons {
            let title: String, symbol: String
            switch RowAction(rawValue: button.tag) {
            case .archive: (title, symbol) = ("Archive", "checkmark")
            case .snooze: (title, symbol) = ("Snooze", "clock")
            case .read: (title, symbol) = isUnread ? ("Mark read", "envelope.open") : ("Mark unread", "envelope")
            case .trash: (title, symbol) = ("Move to Trash", "trash")
            case nil: continue
            }
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
            button.toolTip = title
            button.setAccessibilityLabel(title)
        }
    }

    @objc private func quickAction(_ button: NSButton) {
        guard canAct, let action = RowAction(rawValue: button.tag) else { return }
        performQuickAction?(action)
    }
    private let initials = NSTextField(labelWithString: "")
    private let photo = NSImageView()
    let sender = NSTextField(labelWithString: "")
    private let unread = NSView()
    private let summary = NSTextField(labelWithString: "")
    let labels = NSTextField(labelWithString: "")
    private var labelWidth: CGFloat = 0
    private let attachment = NSImageView()
    let date = NSTextField(labelWithString: "")
    private var dateWidth: CGFloat = 54
    private let star = NSButton()
    private var lookup: Task<Void, Never>?
    var onStar: (() -> Void)?
    var onOpen: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        guard let onOpen else { return false }
        onOpen()
        return true
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        for label in [initials, sender, summary, labels, date] {
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            label.cell?.truncatesLastVisibleLine = true
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        initials.alignment = .center
        initials.font = .systemFont(ofSize: 11, weight: .semibold)
        initials.textColor = .white
        summary.allowsExpansionToolTips = true
        labels.font = .systemFont(ofSize: 11, weight: .medium)
        labels.textColor = NSColor(AppPalette.textSecondary)
        labels.lineBreakMode = .byTruncatingMiddle
        labels.alignment = .center
        labels.wantsLayer = true
        labels.layer?.cornerRadius = 4
        date.alignment = .right
        date.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        date.textColor = AppPalette.rowMetadataNS
        for icon in [photo, unread, attachment] {
            icon.setAccessibilityElement(false)
            addSubview(icon)
        }
        addSubview(initials, positioned: .above, relativeTo: photo)
        photo.wantsLayer = true
        photo.layer?.cornerRadius = 11
        photo.layer?.masksToBounds = true
        unread.wantsLayer = true
        unread.layer?.cornerRadius = 3
        attachment.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: nil)
        attachment.contentTintColor = AppPalette.textMutedNS
        star.isBordered = false
        star.title = ""
        star.imagePosition = .imageOnly
        star.target = self
        star.action = #selector(toggleStar)
        addSubview(star)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic conversation") }

    override func prepareForReuse() {
        super.prepareForReuse()
        lookup?.cancel()
        lookup = nil
        star.layer?.removeAnimation(forKey: "star")
        setQuickActions(false)
        performQuickAction = nil
        onStar = nil
        onOpen = nil
        photo.image = nil
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let mid = bounds.midY
        if width < 530, date.isHidden { setQuickActions(false) }
        // Align subjects across rows and give them priority over optional labels.
        let senderX: CGFloat = 62
        let senderWidth = LayoutMetrics.senderWidth(for: width)
        let subjectX = senderX + senderWidth + 12
        let dateX = width - 45 - (date.isHidden ? 132 : dateWidth)
        for (i, button) in buttons.enumerated() {
            button.frame = NSRect(x: dateX + CGFloat(i) * 32, y: mid - 14, width: 30, height: 28)
        }
        let labelEnd = dateX - 29
        let available = labelEnd - subjectX
        let labeledWidth = available - labelWidth - 10
        labels.isHidden = labelWidth == 0 || labeledWidth < LayoutMetrics.minimumSubjectWidthWithLabel
        let subjectWidth = labels.isHidden ? available : labeledWidth
        unread.frame = NSRect(x: 15, y: mid - 3, width: 6, height: 6)
        photo.frame = NSRect(x: 29, y: mid - 11, width: 22, height: 22)
        initials.frame = NSRect(x: 27, y: mid - 8, width: 26, height: 16)
        sender.frame = NSRect(x: senderX, y: mid - 9, width: senderWidth, height: 18)
        summary.frame = NSRect(x: subjectX, y: mid - 9, width: max(0, subjectWidth), height: 18)
        labels.frame = NSRect(x: labelEnd - labelWidth, y: mid - 8, width: labelWidth, height: 16)
        attachment.frame = NSRect(x: dateX - 22, y: mid - 7, width: 14, height: 14)
        date.frame = NSRect(x: dateX, y: mid - 8, width: dateWidth, height: 16)
        star.frame = NSRect(x: width - 38, y: mid - 13, width: 26, height: 26)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        unread.layer?.backgroundColor = AppPalette.unreadIndicatorNS.cgColor
        guard let labelColor else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let color = LabelColorPresentation.colors(for: labelColor.colorHex, seed: labelColor.name,
                                                   colorScheme: dark ? .dark : .light)
        let tone = NSColor(color.background)
        labels.layer?.backgroundColor = tone.withAlphaComponent(dark ? 0.17 : 0.13).cgColor
        labels.textColor = tone.blended(withFraction: dark ? 0.43 : 0.42, of: dark ? .white : .black)
    }

    private func configureLabels(_ value: ThreadListRowPresentation) {
        if let first = value.userLabelPills.first {
            let extra = value.userLabelPills.count - 1 + value.additionalUserLabelCount
            labels.stringValue = first.name + (extra > 0 ? "  +\(extra)" : "")
            labels.toolTip = value.accessibilityValue
            labelWidth = min(144, labels.intrinsicContentSize.width.rounded(.up) + 12)
        } else {
            labelWidth = 0
        }
    }

    func configure(_ value: ThreadListRowPresentation, draft: Bool, avatars: AvatarStore) {
        let thread = value.thread
        setAccessibilityIdentifier("thread-row." + value.id)
        setAccessibilityLabel(value.accessibilityLabel)
        setAccessibilityValue(value.accessibilityValue)
        let weight: NSFont.Weight = thread.isUnread ? .semibold : .regular
        isUnread = thread.isUnread
        if date.isHidden { updateButtons() }
        labelColor = value.userLabelPills.first
        let isDraft = draft || thread.isDraft
        let count = thread.messageCount > 1 ? "  \(thread.messageCount)" : ""
        let nameLine = NSMutableAttributedString(string: isDraft ? "Draft" : value.senderSummary, attributes: [
            .font: NSFont.systemFont(ofSize: 13.5, weight: isDraft ? .semibold : weight),
            .foregroundColor: NSColor(isDraft ? AppPalette.statusDraft :
                (thread.isUnread ? AppPalette.textPrimary : AppPalette.textSecondary))
        ])
        nameLine.append(NSAttributedString(string: count, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: AppPalette.textMutedNS
        ]))
        sender.attributedStringValue = nameLine
        sender.lineBreakMode = thread.messageCount > 1 ? .byTruncatingMiddle : .byTruncatingTail
        sender.toolTip = thread.messageCount > 1 ? thread.senderSummary : thread.senderEmail
        updateColors()
        unread.isHidden = !thread.isUnread
        attachment.isHidden = !value.hasAttachments
        date.stringValue = value.dateLabel
        dateWidth = min(104, max(54, date.intrinsicContentSize.width.rounded(.up) + 8))
        configureLabels(value)
        let subject = thread.subject.isEmpty ? "(No subject)" : thread.subject
        let line = NSMutableAttributedString(string: subject, attributes: [
            .font: NSFont.systemFont(ofSize: 13.5, weight: weight), .foregroundColor: NSColor(AppPalette.textPrimary)
        ])
        if !thread.snippet.isEmpty {
            line.append(NSAttributedString(string: " — " + thread.snippet, attributes: [
                .font: NSFont.systemFont(ofSize: 13.5), .foregroundColor: AppPalette.rowMetadataNS
            ]))
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        line.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: line.length))
        summary.attributedStringValue = line
        if !thread.isStarred { star.layer?.removeAnimation(forKey: "star") }
        let action = thread.isStarred ? "Unstar" : "Star"
        star.image = NSImage(systemSymbolName: thread.isStarred ? "star.fill" : "star",
                             accessibilityDescription: action)
        star.contentTintColor = thread.isStarred ? AppPalette.starredNS : .tertiaryLabelColor
        star.setAccessibilityLabel(action)
        star.toolTip = action + " (S)"
        initials.stringValue = thread.avatarText
        let email = thread.senderEmail
        let name = thread.sender
        lookup?.cancel()
        applyImage(nil, seed: email.isEmpty ? name : email)
        if let known = avatars.cachedPreparedAvatar(email: email) {
            if let known { applyImage(known, seed: email) }
        } else {
            lookup = Task { [weak self] in
                let image = await avatars.preparedAvatar(email: email, senderName: name)
                guard !Task.isCancelled, let image else { return }
                self?.applyImage(image, seed: email)
            }
        }
        needsLayout = true
    }

    private func applyImage(_ image: NSImage?, seed: String) {
        photo.image = image
        photo.layer?.backgroundColor = image == nil ? NSColor(AvatarColor.fill(for: seed)).cgColor : nil
        initials.isHidden = image != nil
    }

    func confirmStar() {
        star.wantsLayer = true
        let lift = CAKeyframeAnimation(keyPath: "transform.translation.y")
        lift.values = [0, isFlipped ? -2 : 2, 0]
        lift.duration = 0.16
        lift.calculationMode = .cubic
        star.layer?.add(lift, forKey: "star")
    }

    @objc private func toggleStar() { onStar?() }
}
