// SPDX-License-Identifier: MIT

// Translates Gmail labels and optional AI classifications into SwiftMail's display
// categories, counts, tabs, and visible-thread filters. The helper is deterministic;
// it does not fetch labels or mutate mailbox state.

import Foundation

enum CategoryMapper {
    static let priorityCategory = "Priority"
    static let otherCategory = "Other"
    static let gmailCategories = ["Priority", "Social", "Promotions", "Updates", "Forums"]

    private static let gmailCategoryLabels = [
        ("Social", "CATEGORY_SOCIAL"),
        ("Promotions", "CATEGORY_PROMOTIONS"),
        ("Updates", "CATEGORY_UPDATES"),
        ("Forums", "CATEGORY_FORUMS"),
    ]

    static func displayCategories(
        labels: [String],
        aiCategory: String?
    ) -> [String] {
        displayCategories(
            labels: labels,
            existingCategories: [],
            aiCategory: aiCategory,
            splitInbox: SplitInboxSettings()
        )
    }

    static func displayCategories(
        labels: [String],
        existingCategories: [String],
        aiCategory: String?,
        splitInbox: SplitInboxSettings
    ) -> [String] {
        switch splitInbox.mode {
        case .off:
            return []
        case .gmail:
            if labels.contains("IMPORTANT")
                || labels.contains("CATEGORY_PERSONAL")
                || existingCategories.contains(priorityCategory) {
                return [priorityCategory]
            }
            for (category, label) in gmailCategoryLabels {
                if labels.contains(label) || existingCategories.contains(category) {
                    return [category]
                }
            }
            return [otherCategory]
        case .ai:
            if splitInbox.aiCategories.contains(.priority),
               labels.contains("IMPORTANT") || existingCategories.contains(priorityCategory) {
                return [priorityCategory]
            }
            guard let aiCategory,
                  let category = MailIntelligenceCategory(rawValue: aiCategory),
                  category != .other,
                  splitInbox.aiCategories.contains(category)
            else {
                return [otherCategory]
            }
            return [category.displayName]
        }
    }

    static func counts(for threads: [MailThread]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for thread in threads {
            if let category = thread.categories.first {
                counts[category, default: 0] += 1
            }
        }
        return counts
    }

    static func tabs(for splitInbox: SplitInboxSettings) -> [String] {
        switch splitInbox.mode {
        case .gmail:
            return gmailCategories + [otherCategory]
        case .ai:
            let enabled: [String] = MailIntelligenceCategory.allCases.compactMap { category in
                guard category != .other, splitInbox.aiCategories.contains(category) else {
                    return nil
                }
                return category.displayName
            }
            return enabled + [otherCategory]
        case .off:
            return []
        }
    }

    static func visibleThreads(_ threads: [MailThread], activeCategory: String) -> [MailThread] {
        threads.filter { $0.categories.first == activeCategory }
    }
}
