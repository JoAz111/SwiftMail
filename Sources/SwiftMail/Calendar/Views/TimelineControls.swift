// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

extension ScheduleTimeline {
    /// The marker stays above a meeting in progress without intercepting its clicks.
    final class TimeMarker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ rect: NSRect) {
            NSColor.systemRed.setFill()
            NSRect(x: 4, y: 3.5, width: bounds.width - 4, height: 1.25).fill()
            NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: 8, height: 8)).fill()
        }
    }

    final class EventButton: NSButton {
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
            AppPalette.bgPrimaryNS.setFill()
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
