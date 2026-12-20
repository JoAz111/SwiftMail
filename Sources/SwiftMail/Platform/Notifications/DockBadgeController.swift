// SPDX-License-Identifier: MIT
//
// This file translates unread counts into macOS Dock badge labels. The controller owns
// formatting policy while the injected boundary owns the AppKit side effect.

import AppKit
import Foundation

protocol DockBadging: Sendable {
    func setBadgeLabel(_ label: String?)
}

struct AppDockBadge: DockBadging {
    func setBadgeLabel(_ label: String?) {
        NSApp.dockTile.badgeLabel = label
    }
}

struct DockBadgeController: Sendable {
    let badge: any DockBadging

    func update(unreadCount: Int) {
        badge.setBadgeLabel(unreadCount > 0 ? "\(unreadCount)" : nil)
    }
}
