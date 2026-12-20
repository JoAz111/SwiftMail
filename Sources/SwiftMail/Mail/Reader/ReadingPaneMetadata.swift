// SPDX-License-Identifier: MIT

import SwiftUI
import AppKit

struct ReadingPaneDocumentCacheKey: Equatable {
    let threadID: MailThread.ID?
    let documentRevision: UInt64
    let pendingSendStates: [PendingSendRenderState]
    let remoteImages: Bool
    let darkMode: Bool
}

enum InlineReplyViewportPlacement {
    static func scrollOffset(
        bodyOriginY: CGFloat,
        anchorY: CGFloat,
        replyHeight: CGFloat,
        viewportHeight: CGFloat
    ) -> CGFloat {
        guard viewportHeight > 0 else { return 0 }
        return max(0, bodyOriginY + anchorY + replyHeight - viewportHeight)
    }
}

struct ReadingPaneMetadataKey: Equatable {
    let threadID: MailThread.ID?
    let revision: UInt64
    let pendingSendStates: [PendingSendRenderState]
}

struct ReplyQuoteRenderInput: Equatable, Sendable {
    let targetMessageID: MailMessage.ID?
    let bodyHTML: String
    let inlineImageResources: [String: EmailInlineImageResource]
    let darkMode: Bool
}

enum ReplyQuoteRenderWorker {
    static func render(
        priority: TaskPriority = .userInitiated,
        operation: @escaping @Sendable () async -> EmailHTMLDocument.RenderedDocument
    ) async -> EmailHTMLDocument.RenderedDocument? {
        // A structured child is cancelled together with its parent. A detached
        // task only learned of cancellation once a handler was installed, so a
        // cancel landing before that let a stale quote through.
        await withTaskGroup(of: EmailHTMLDocument.RenderedDocument?.self) { group in
            group.addTask(priority: priority) {
                guard !Task.isCancelled else { return nil }
                let document = await operation()
                guard !Task.isCancelled else { return nil }
                return document
            }
            return await group.next() ?? nil
        }
    }
}
