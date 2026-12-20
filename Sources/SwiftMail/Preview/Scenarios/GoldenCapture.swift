// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import AppKit
import Foundation
import SwiftUI

extension OffscreenGoldens {
    static func cells(_ table: NSTableView, count: Int) throws -> [String] {
        var ids: [String] = []
        var bottom: CGFloat = 0
        for index in 0..<table.numberOfRows {
            guard let view = table.view(atColumn: 0, row: index, makeIfNecessary: true) else { continue }
            let id = view.accessibilityIdentifier()
            guard id.hasPrefix("thread-row.") else { continue }
            let bounds = table.rect(ofRow: index)
            guard bounds.minY >= bottom, bounds.height == 38, bounds.width > 300 else {
                throw Failure("Invalid conversation geometry \(bounds)")
            }
            view.layoutSubtreeIfNeeded()
            let fields = view.subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }
            guard fields.count >= 3, fields.allSatisfy({
                $0.maximumNumberOfLines == 1 && $0.frame.width > 0 && abs($0.frame.midY - view.bounds.midY) <= 1
            }) else {
                throw Failure("Conversation \(id) did not fit on one line at \(bounds.width) pt")
            }
            bottom = bounds.maxY
            ids.append(String(id.dropFirst("thread-row.".count)))
            if ids.count == count { break }
        }
        return ids
    }

    final class SideBackground: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor(AppPalette.bgSecondary).setFill()
            bounds.fill()
        }
    }

    static func capture(_ view: NSView, into file: URL, dark: Bool, content: (NSImage, NSRect)? = nil) throws {
        let bounds = view.bounds
        // Choose the drawing space before AppKit paints. Otherwise a window
        // inherits the attached display's ICC profile, even while offscreen.
        let space: NSColorSpace = view.window == nil ? .genericRGB : .displayP3
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds)?.retagging(with: space) else {
            throw Failure("No bitmap")
        }
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            if let scroll = view as? NSScrollView {
                scroll.drawsBackground = true
                scroll.backgroundColor = AppPalette.bgPrimaryNS
            }
            view.cacheDisplay(in: bounds, to: rep)
            if let (image, rect) = content, let context = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                image.draw(in: rect)
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        guard let data = rep.representation(using: .png, properties: [:]) else {
            throw Failure("No PNG data")
        }
        try data.write(to: file, options: .atomic)
    }
}
#endif
