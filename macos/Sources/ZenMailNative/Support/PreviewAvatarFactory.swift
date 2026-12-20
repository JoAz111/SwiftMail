#if DEBUG
// SPDX-License-Identifier: MIT

// Preview mail is offline. Keep the fixtures outside the shipping app bundle.

import Foundation

enum PreviewAvatarFactory {
    private static let portraits: [String: String] = [
        "maya@northstar.example": "maya-chen.png",
        "jonah@fieldwork.example": "jonah-williams.png",
        "priya@raman.example": "priya-raman.png",
        "sophie@atelier-lune.example": "sophie-laurent.png",
        "clara@silva.example": "clara-silva.png",
        "sarah@chen.example": "sarah-chen.png",
        "daniel@brooks.example": "daniel-brooks.png",
        PreviewMailState.accountEmail: "demo-user.png",
        "alex@studio.example": "alex-reed.png",
        "nora@field-notes.test": "nora-ellis.png",
        "mika@localization.test": "mika-tan.png",
        "alex@example.com": "alex-chen.png",
        "maya@designstudio.example": "maya-patel.png",
        "tyler@brooksconsulting.example": "tyler-brooks.png",
        "rowan@html-lab.test": "rowan-ellis.png",
    ]

    static func dataURI(email: String) -> String? {
        guard let filename = portraits[email.lowercased()] else { return nil }
        return load("People/\(filename)")
    }

    static func iconURI(email: String) -> String? {
        guard let domain = domain(of: email), !domain.contains("/") else { return nil }
        return load("Icons/\(domain).png")
    }

    private static func load(_ path: String) -> String? {
        guard let data = try? Data(contentsOf: assetRoot.appending(path: path)), !data.isEmpty else { return nil }
        return DomainAvatarService.avatarDataURI(data)
    }

    /// macos/PreviewAvatars. ZENMAIL_PREVIEW_ASSETS wins, for hosts built outside the repo (the
    /// UI-test host lives in DerivedData, where the relative candidates don't resolve).
    static let assetRoot: URL = {
        let fileManager = FileManager.default
        let workingDirectory = URL(
            fileURLWithPath: fileManager.currentDirectoryPath,
            isDirectory: true
        )
        let macOSRoot = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let override = ProcessInfo.processInfo.environment["ZENMAIL_PREVIEW_ASSETS"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
        let candidates = [override].compactMap { $0 } + [
            workingDirectory.appending(path: "PreviewAvatars", directoryHint: .isDirectory),
            workingDirectory.appending(path: "macos/PreviewAvatars", directoryHint: .isDirectory),
            macOSRoot.appending(path: "PreviewAvatars", directoryHint: .isDirectory),
        ]
        return candidates.first { fileManager.fileExists(atPath: $0.appending(path: "People").path) } ?? candidates[0]
    }()

    private static func domain(of email: String) -> String? {
        let parts = email.lowercased().split(separator: "@", maxSplits: 1)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        return String(parts[1])
    }
}
#endif
