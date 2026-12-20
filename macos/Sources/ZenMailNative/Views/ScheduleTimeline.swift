// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

extension ScheduleSource {
    var tint: NSColor {
        let rgb = UInt32(color.dropFirst(), radix: 16) ?? 0x638ec2
        return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
}

struct ScheduleTimeline: NSViewRepresentable {
    static let gutter: CGFloat = 68
    static let hour: CGFloat = 68
    let days: [Date]
    let events: [ScheduleEvent]
    let now: Date
    let revealToday: Int
    let store: ScheduleStore

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        let canvas = Canvas()
        canvas.frame.size = NSSize(width: scroll.contentSize.width, height: Self.hour * 24 + 14)
        canvas.autoresizingMask = [.width]
        scroll.documentView = canvas
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let canvas = scroll.documentView as? Canvas else { return }
        let initial = canvas.days.isEmpty
        let reveal = canvas.revealToday != revealToday
        canvas.apply(self)
        if initial || reveal {
            let current = Calendar.schedule.component(.hour, from: now)
            let today = days.contains { Calendar.schedule.isDate($0, inSameDayAs: now) }
            // Open on the working day even at night. Today explicitly reveals the current hour.
            let hour = today && reveal ? max(0, current - 2) : 7
            canvas.scroll(NSPoint(x: 0, y: max(0, Self.hour * CGFloat(hour) - 14)))
        }
    }

    final class Canvas: NSView {
        private(set) var days = [Date]()
        private(set) var revealToday = 0
        private var events = [ScheduleEvent]()
        private var now = Date.distantPast
        private weak var store: ScheduleStore?
        private var anchor: (column: Int, time: Int)?
        private var moving: (event: ScheduleEvent, point: NSPoint, offset: CGFloat)?
        private var proposed = NSRect.zero
        private var canCreate = false
        // One week needs 672 flags. Pointer motion never scans the event list.
        private var occupied = [Bool]()
        private var hint = NSRect.zero {
            didSet {
                if !oldValue.isEmpty { setNeedsDisplay(oldValue) }
                if !hint.isEmpty { setNeedsDisplay(hint) }
            }
        }
        private var cards = [EventButton]()
        private let marker = TimeMarker()
        private var todayColumn: Int?
        private var labels = [String]()
        private var columnWidth: CGFloat { max(1, (bounds.width - gutter) / CGFloat(max(1, days.count))) }

        override var isFlipped: Bool { true }
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
            for card in cards { card.needsDisplay = true }
        }

        func apply(_ model: ScheduleTimeline) {
            store = model.store
            revealToday = model.revealToday
            now = model.now
            canCreate = !model.store.writable.isEmpty
            if !canCreate { hint = .zero }
            if marker.superview == nil {
                addSubview(marker)
                addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
                    .mouseMoved, .mouseEnteredAndExited], owner: self, userInfo: nil))
            }
            todayColumn = model.days.firstIndex { Calendar.schedule.isDate($0, inSameDayAs: now) }
            needsLayout = true
            needsDisplay = true
            guard days != model.days || events != model.events else { return }
            if days.first != model.days.first, let day = model.days.first {
                let cal = Calendar.schedule
                labels = (0..<24).map { h in
                    let date = cal.date(bySettingHour: h, minute: 0, second: 0, of: day) ?? day
                    return date.formatted(.dateTime.hour().minute())
                }
            }
            days = model.days
            events = model.events
            hint = .zero
            anchor = nil
            moving = nil
            proposed = .zero
            layoutCards()
        }

        override func layout() {
            super.layout()
            if !hint.isEmpty { hint = .zero }
            marker.isHidden = todayColumn == nil
            if let column = todayColumn {
                marker.frame = NSRect(x: gutter + CGFloat(column) * columnWidth - 4, y: y(now) - 4,
                                      width: columnWidth + 4, height: 8)
            } else {
                marker.frame = .zero
            }
            for button in cards {
                var rect = button.relative
                rect.origin.x = gutter + rect.minX * columnWidth + 2
                rect.size.width = max(1, rect.width * columnWidth - 4)
                button.frame = rect.integral
            }
        }

        private func y(_ date: Date) -> CGFloat {
            let time = Calendar.schedule.dateComponents([.hour, .minute], from: date)
            return CGFloat((time.hour ?? 0) * 60 + (time.minute ?? 0)) * hour / 60
        }

        // Assign the minimum free lane, delimited by gaps between clusters.
        // Fractional column geometry survives resizing without sorting events.
        private func layoutCards() {
            var used = 0
            occupied = Array(repeating: false, count: days.count * 96)
            let calendar = Calendar.schedule
            for (column, day) in days.enumerated() {
                let tomorrow = calendar.date(byAdding: .day, value: 1, to: day)!
                var lanes = [CGFloat]()
                var clusterStart = used
                func finishCluster() {
                    for i in clusterStart..<used {
                        let count = CGFloat(lanes.count)
                        cards[i].relative.origin.x = CGFloat(column) + cards[i].relative.minX / count
                        cards[i].relative.size.width = 1 / count
                    }
                    lanes.removeAll(keepingCapacity: true)
                    clusterStart = used
                }
                for event in events where !event.allDay && event.start < tomorrow && event.end > day {
                    let top = min(y(max(day, event.start)), 24 * hour - 18)
                    let bottom = min(24 * hour, max(top + 18, event.end >= tomorrow ? 24 * hour : y(event.end)))
                    let from = max(0, Int(top * 4 / hour))
                    let to = min(96, Int(ceil(bottom * 4 / hour)))
                    for slot in from..<to { occupied[column * 96 + slot] = true }
                    if lanes.allSatisfy({ $0 <= top }) { finishCluster() }
                    let lane = lanes.firstIndex { $0 <= top } ?? lanes.count
                    if lane == lanes.count { lanes.append(bottom) } else { lanes[lane] = bottom }
                    if used == cards.count {
                        let button = EventButton()
                        button.isBordered = false
                        button.title = ""
                        button.target = self
                        button.action = #selector(open(_:))
                        addSubview(button, positioned: .below, relativeTo: marker)
                        cards.append(button)
                    }
                    let card = cards[used]
                    card.relative = NSRect(x: CGFloat(lane), y: top + 1, width: 1, height: bottom - top - 2)
                    card.apply(event)
                    used += 1
                }
                finishCluster()
            }
            while cards.count > used { cards.removeLast().removeFromSuperview() }
            needsLayout = true
        }

        @objc private func open(_ button: EventButton) {
            if let event = button.event { store?.open(event) }
        }

        override func draw(_ dirtyRect: NSRect) {
            guard !days.isEmpty else { return }
            let calendar = Calendar.schedule
            let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let rule = contrast ? NSColor.separatorColor : NSColor(ZenPalette.border)
            let hairline: CGFloat = contrast ? 1 : 1 / (window?.backingScaleFactor ?? 1)
            let currentY = todayColumn == nil ? -100 : y(now)
            let width = columnWidth
            let ink = NSColor(ZenPalette.textMuted)
            let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            for (index, day) in days.enumerated() {
                let x = gutter + CGFloat(index) * width
                if index == todayColumn || calendar.isDateInWeekend(day) {
                    let tint = index == todayColumn ? NSColor.controlAccentColor : NSColor.labelColor
                    tint.withAlphaComponent(index == todayColumn ? 0.034 : 0.018).setFill()
                    NSRect(x: x, y: 0, width: width, height: bounds.height).fill()
                }
                rule.setFill()
                NSRect(x: x.rounded(), y: 0, width: hairline, height: bounds.height).fill()
            }
            for h in 0...24 {
                let lineY = CGFloat(h) * hour
                guard lineY + hour >= dirtyRect.minY, lineY - 10 < dirtyRect.maxY else { continue }
                rule.setFill()
                NSRect(x: gutter - 6, y: lineY, width: bounds.width - gutter + 6, height: hairline).fill()
                guard h > 0, h < 24, abs(currentY - lineY) > 17 else { continue }
                let label = labels[h] as NSString
                let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
                label.draw(at: NSPoint(x: gutter - label.size(withAttributes: attributes).width - 12, y: lineY - 7),
                           withAttributes: attributes)
            }
            if todayColumn != nil {
                let label = now.formatted(date: .omitted, time: .shortened) as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: ZenPalette.calendarTimeNS
                ]
                let size = label.size(withAttributes: attributes)
                label.draw(at: NSPoint(x: max(1, gutter - size.width - 12),
                                       y: max(0, currentY - size.height / 2)), withAttributes: attributes)
            }
            if !hint.isEmpty && hint.intersects(dirtyRect) {
                let index = Int(floor((hint.minX - gutter) / columnWidth))
                if days.indices.contains(index), let time = date(slot(hint.origin), on: days[index]) {
                    NSColor(ZenPalette.navActive).setFill()
                    NSBezierPath(roundedRect: hint, xRadius: 4, yRadius: 4).fill()
                    let text = "+ " + time.formatted(date: .omitted, time: .shortened)
                    (text as NSString).draw(at: NSPoint(x: hint.minX + 6, y: hint.minY + 1),
                                           withAttributes: [.font: font, .foregroundColor: ink])
                }
            }
            if !proposed.isEmpty {
                let tint = moving?.event.source.tint ?? NSColor.labelColor
                let shape = NSBezierPath(roundedRect: proposed, xRadius: 5, yRadius: 5)
                tint.withAlphaComponent(0.16).setFill()
                shape.fill()
                tint.withAlphaComponent(0.6).setStroke()
                shape.stroke()
                let index = Int(floor((proposed.minX - gutter) / columnWidth))
                if days.indices.contains(index), let start = date(slot(proposed.origin), on: days[index]) {
                    (start.formatted(date: .omitted, time: .shortened) as NSString)
                        .draw(at: NSPoint(x: proposed.minX + 5, y: proposed.minY + 2),
                              withAttributes: [.font: font, .foregroundColor: NSColor.labelColor])
                }
            }
        }

        private func slot(_ p: NSPoint) -> Int { min(95, max(0, Int(p.y / hour * 4))) }

        private func date(_ slot: Int, on day: Date) -> Date? {
            let cal = Calendar.schedule
            if slot >= 96 { return cal.date(byAdding: .day, value: 1, to: day) }
            return cal.date(bySettingHour: slot / 4, minute: (slot % 4) * 15, second: 0, of: day)
        }

        override func mouseExited(with event: NSEvent) { hint = .zero }

        override func mouseMoved(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            let column = floor((point.x - gutter) / columnWidth)
            guard canCreate, anchor == nil, moving == nil, column >= 0, Int(column) < days.count,
                  point.y >= 0, point.y < hour * 24 else { hint = .zero; return }
            let rect = NSRect(x: gutter + column * columnWidth + 2, y: CGFloat(slot(point)) * hour / 4,
                              width: columnWidth - 4, height: hour / 4)
            guard rect != hint else { return }
            hint = occupied[Int(column) * 96 + slot(point)] ? .zero : rect
        }

        func beginMove(_ item: ScheduleEvent, mouse: NSEvent, top: CGFloat) {
            hint = .zero
            let point = convert(mouse.locationInWindow, from: nil)
            moving = (item, point, point.y - top)
        }

        override func mouseDown(with event: NSEvent) {
            let p = convert(event.locationInWindow, from: nil)
            let col = Int(floor((p.x - gutter) / columnWidth))
            guard days.indices.contains(col), store?.writable.isEmpty == false else { return }
            hint = .zero
            anchor = (col, slot(p))
            mouseDragged(with: event)
        }

        override func mouseDragged(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if let moving {
                guard hypot(point.x - moving.point.x, point.y - moving.point.y) >= 4 else { return }
                let column = floor((point.x - gutter) / columnWidth)
                let top = min(95, max(0, ((point.y - moving.offset) * 4 / hour).rounded())) * hour / 4
                let height = CGFloat(moving.event.end.timeIntervalSince(moving.event.start)) * hour / 3600
                proposed = NSRect(x: gutter + column * columnWidth + 2, y: top, width: columnWidth - 4,
                                  height: min(24 * hour - top, max(17, height)))
                needsDisplay = true
                autoscroll(with: event)
                return
            }
            guard let anchor else { return }
            let stop = slot(point)
            proposed = NSRect(x: gutter + CGFloat(anchor.column) * columnWidth + 2,
                              y: CGFloat(min(anchor.time, stop)) * hour / 4, width: columnWidth - 4,
                              height: CGFloat(abs(stop - anchor.time) + 1) * hour / 4)
            needsDisplay = true
            autoscroll(with: event)
        }

        override func mouseUp(with event: NSEvent) {
            defer { anchor = nil; moving = nil; proposed = .zero; needsDisplay = true }
            if let moving {
                if proposed.isEmpty {
                    store?.open(moving.event)
                } else {
                    let column = Int(floor((proposed.minX - gutter) / columnWidth))
                    guard days.indices.contains(column), let start = date(slot(proposed.origin), on: days[column]) else { return }
                    store?.edit(moving.event, movingTo: start)
                }
                return
            }
            guard let anchor, days.indices.contains(anchor.column) else { return }
            let stop = slot(convert(event.locationInWindow, from: nil))
            let first = min(anchor.time, stop)
            let last = stop == anchor.time ? first + 4 : max(anchor.time, stop) + 1
            let day = days[anchor.column]
            guard let start = date(first, on: day), let end = date(last, on: day), start < end else { return }
            store?.create(at: start, until: end)
        }
    }

    /// The marker stays above a meeting in progress without intercepting its clicks.
    private final class TimeMarker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ rect: NSRect) {
            NSColor.systemRed.setFill()
            NSRect(x: 4, y: 3.5, width: bounds.width - 4, height: 1.25).fill()
            NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: 8, height: 8)).fill()
        }
    }

    private final class EventButton: NSButton {
        private static let titleFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        private static let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        private static let singleLine: NSParagraphStyle = {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            return style
        }()
        private var titleWidth: CGFloat = 0
        private var timeWidth: CGFloat = 0
        private var startLabel = ""
        private var symbol: NSImage?
        var event: ScheduleEvent?
        var relative = NSRect.zero
        private var time = ""
        private var hovered = false { didSet { needsDisplay = true } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                           owner: self, userInfo: nil))
        }
        required init?(coder: NSCoder) { fatalError("Programmatic calendar event") }
        override var isFlipped: Bool { true }
        override func mouseEntered(with event: NSEvent) { hovered = true }
        override func mouseExited(with event: NSEvent) { hovered = false }

        // Keyboard and accessibility activation use the button's normal action.
        // A pointer move only prepares an edit. The user still reviews and saves it.
        override func mouseDown(with mouse: NSEvent) {
            guard let event, event.editable, let canvas = superview as? Canvas else {
                super.mouseDown(with: mouse)
                return
            }
            canvas.beginMove(event, mouse: mouse, top: frame.minY)
        }

        override func mouseDragged(with mouse: NSEvent) { superview?.mouseDragged(with: mouse) }
        override func mouseUp(with mouse: NSEvent) { superview?.mouseUp(with: mouse) }

        func apply(_ event: ScheduleEvent) {
            self.event = event
            let icon = event.meeting != nil ? "video.fill" : event.recurring ? "repeat" : nil
            symbol = icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }?
                .withSymbolConfiguration(.init(paletteColors: [.labelColor]))
            startLabel = event.start.formatted(date: .omitted, time: .shortened)
            time = startLabel + " – " + event.end.formatted(date: .omitted, time: .shortened)
            timeWidth = (time as NSString).size(withAttributes: [.font: Self.timeFont]).width
            titleWidth = (event.displayTitle as NSString).size(withAttributes: [.font: Self.titleFont]).width
            toolTip = "\(event.displayTitle)\n\(time) · \(event.source.name)"
            setAccessibilityLabel(event.displayTitle + ", " + event.start.formatted(date: .complete, time: .omitted)
                                  + ", " + time + ", " + event.source.name)
            setAccessibilityIdentifier("calendar.event." + event.eventID)
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let event else { return }
            let color = event.source.tint
            let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let shape = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
            let declined = event.response == "declined"
            // Start from opaque canvas color so the time grid never strikes through text.
            ZenPalette.bgPrimaryNS.setFill()
            shape.fill()
            shape.addClip()
            let strength: CGFloat = isHighlighted ? 0.33 : hovered ? 0.26 : declined ? 0.06 : 0.17
            color.withAlphaComponent(strength).setFill()
            shape.fill()
            if hovered || contrast || event.response == "tentative" {
                color.withAlphaComponent(contrast ? 1 : 0.65).setStroke()
                if event.response == "tentative" { shape.setLineDash([4, 3], count: 2, phase: 0) }
                shape.lineWidth = 2
                shape.stroke()
            }
            color.setFill()
            NSRect(x: 0, y: 0, width: 3, height: bounds.height).fill()
            let titleInk = NSColor.labelColor
            let detailInk = contrast ? titleInk :
                titleInk.blended(withFraction: dark ? 0.52 : 0.38, of: color) ?? titleInk
            let inset: CGFloat = bounds.width > 94 ? 10 : 7
            let top: CGFloat = bounds.height >= 45 ? 6 : bounds.height > 24 ? 3 : 0
            let showSymbol = symbol != nil && bounds.width > 105 && bounds.height > 25
            let width = max(0, bounds.width - inset - 5)
            let title = NSRect(x: inset, y: top, width: max(0, width - (showSymbol ? 20 : 0)), height: 16)
            if let symbol, showSymbol {
                let rect = NSRect(x: bounds.maxX - 21, y: top + 2, width: 13, height: 12)
                symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.72, respectFlipped: true, hints: nil)
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: Self.titleFont,
                .foregroundColor: declined ? NSColor.secondaryLabelColor : titleInk,
                .paragraphStyle: Self.singleLine
            ]
            if declined { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            let wraps = bounds.height >= 61 && title.width >= 35 && title.width < titleWidth
            if wraps {
                attributes[.paragraphStyle] = nil
                let rect = NSRect(x: title.minX, y: top, width: title.width, height: 31)
                (event.displayTitle as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                                     attributes: attributes)
            } else {
                (event.displayTitle as NSString).draw(in: title, withAttributes: attributes)
            }
            let detailTop = top + (wraps ? 33 : 17)
            if bounds.height >= 39 {
                let rect = NSRect(x: inset, y: detailTop, width: width, height: 15)
                let label = width < timeWidth ? startLabel : time
                (label as NSString).draw(in: rect, withAttributes: [
                    .font: Self.timeFont, .foregroundColor: detailInk, .paragraphStyle: Self.singleLine
                ])
            }
            if bounds.height >= detailTop + 36, !event.location.isEmpty {
                let rect = NSRect(x: inset, y: detailTop + 17, width: width, height: 15)
                (event.location as NSString).draw(in: rect, withAttributes: [
                    .font: Self.timeFont, .foregroundColor: detailInk, .paragraphStyle: Self.singleLine
                ])
            }
        }
    }
}
