// SPDX-License-Identifier: MIT

// Resolves and renders sender identity imagery in thread rows. Avatar discovery and
// caching remain in `AvatarStore`; this file owns only per-view loading state and the
// deterministic initials fallback.

import SwiftUI

/// Sender avatar: a backend-provided company favicon when one exists,
/// otherwise the same monogram as the AppKit conversation list.
///
/// The favicon comes from the native engine, which owns the person-vs-company
/// heuristics, root-domain rollup, and persistent domain cache — so personal
/// senders always get letters.
struct SenderAvatar: View {
    let sender: String
    let email: String
    let avatarText: String
    let size: CGFloat

    /// A favicon lookup finished for `email` (nil image = letter fallback).
    struct LoadedFavicon {
        let email: String
        let image: NSImage?
    }

    @Environment(AvatarStore.self) private var avatars
    @State private var loaded: LoadedFavicon?

    init(sender: String, email: String, avatarText: String, size: CGFloat = 28) {
        self.sender = sender
        self.email = email
        self.avatarText = avatarText
        self.size = size
    }

    var body: some View {
        let faviconImage = Self.displayedImage(
            cached: avatars.cachedPreparedAvatar(email: email),
            loaded: loaded,
            currentEmail: email
        )
        Group {
            if let faviconImage {
                Image(nsImage: faviconImage)
                    .resizable()
                    .scaledToFill()
                    .background(Circle().fill(AppPalette.bgSurface))
                    .clipShape(Circle())
            } else {
                fallbackView
            }
        }
        .frame(width: size, height: size)
        .task(id: email) {
            let requestedEmail = email
            // A cached answer already painted in the first frame.
            guard avatars.cachedPreparedAvatar(email: requestedEmail) == nil else { return }
            guard let image = await avatars.preparedAvatar(email: requestedEmail, senderName: sender),
                  Self.acceptsResult(
                      requestedEmail: requestedEmail,
                      currentEmail: email,
                      isCancelled: Task.isCancelled
            )
            else { return }
            loaded = LoadedFavicon(email: requestedEmail, image: image)
        }
    }

    /// The favicon to paint now. A cached answer (image or known letter
    /// fallback) wins so re-mounted rows never flash letters; otherwise only
    /// a lookup finished for the current email may show.
    static func displayedImage(
        cached: NSImage??,
        loaded: LoadedFavicon?,
        currentEmail: String
    ) -> NSImage? {
        if let cached { return cached }
        guard let loaded, loaded.email == currentEmail else { return nil }
        return loaded.image
    }

    static func acceptsResult(
        requestedEmail: String,
        currentEmail: String,
        isCancelled: Bool
    ) -> Bool {
        !isCancelled && requestedEmail == currentEmail
    }

    private var fallbackView: some View {
        let seed = email.isEmpty ? sender : email
        return Circle()
            .fill(AvatarColor.fill(for: seed))
            .overlay {
                Text(avatarText)
                    .mailTypography(size * 13 / 28, .semibold)
                    .foregroundStyle(AvatarColor.tint(for: seed))
            }
    }
}
