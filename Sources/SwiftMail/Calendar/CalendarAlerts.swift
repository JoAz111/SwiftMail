// SPDX-License-Identifier: MIT

import CryptoKit
import UserNotifications

enum CalendarAlerts {
    struct Alert: Equatable {
        let id: String
        let title: String
        let time: Date
    }

    static func planned(_ events: [ScheduleEvent], account: String, now: Date) -> [Alert] {
        let prefix = namespace(account)
        var alerts = [Alert]()
        for event in events where event.source.accountID == account && event.response != "declined" {
            for minutes in Set(event.alerts ?? []) where (0...40320).contains(minutes) {
                let date = event.start.addingTimeInterval(-60 * Double(minutes))
                guard date > now.addingTimeInterval(1) else { continue }
                let key = event.id + "/" + String(minutes)
                alerts.append(Alert(id: prefix + digest(key), title: event.displayTitle, time: date))
            }
        }
        return Array(alerts.sorted { $0.time < $1.time }.prefix(24))
    }

    static func reconcile(_ account: String, storage: CalendarStorage?) async throws {
        #if !SWIFTMAIL_GOLDENS && !SWIFTMAIL_WINDOW_SAMPLE
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        let prefix = namespace(account)
        let existing = await center.pendingNotificationRequests().filter { $0.identifier.hasPrefix(prefix) }
        let now = Date()
        var wanted = [Alert]()
        var sound = false
        if let storage, try storage.db.metaValue(accountID: "", key: "notifications_enabled:" + account) != "0",
           await center.notificationSettings().authorizationStatus == .authorized {
            let range = DateInterval(start: now, duration: 35 * 86400)
            let cached = try await storage.snapshot([account], during: range)
            let visibility = UserDefaults.standard.dictionary(forKey: ScheduleStore.visibilityKey) as? [String: Bool]
            let visible = cached.events.filter { visibility?[ScheduleStore.key($0.source)] ?? $0.source.selected }
            wanted = planned(visible, account: account, now: now)
            sound = try storage.db.metaValue(accountID: "", key: "notification_sound_enabled:" + account) != "0"
        }
        try Task.checkCancellation()
        let keep = Set(wanted.map(\.id))
        center.removePendingNotificationRequests(withIdentifiers: existing.map(\.identifier).filter { !keep.contains($0) })
        for alert in wanted {
            try Task.checkCancellation()
            if let old = existing.first(where: { $0.identifier == alert.id }),
               old.content.title == alert.title, (old.content.sound != nil) == sound,
               let trigger = old.trigger as? UNCalendarNotificationTrigger, let date = trigger.nextTriggerDate(),
               abs(date.timeIntervalSince(alert.time)) < 1 { continue }
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.sound = sound ? .default : nil
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            let date = utc.dateComponents([.timeZone, .year, .month, .day, .hour, .minute, .second], from: alert.time)
            let trigger = UNCalendarNotificationTrigger(dateMatching: date, repeats: false)
            try await center.add(UNNotificationRequest(identifier: alert.id, content: content, trigger: trigger))
        }
        #endif
    }

    private static func namespace(_ id: String) -> String { "calendar." + digest(id) + "." }

    private static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }
}
