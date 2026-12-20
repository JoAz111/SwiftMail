// SPDX-License-Identifier: MIT

import AppKit
import WebKit

final class HeightInvalidationHandler: NSObject, WKScriptMessageHandler {
    weak var warmer: WebKitWarmer?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == WebKitWarmer.heightInvalidationMessageName,
              let payload = message.body as? [String: Any],
              let location = payload["location"] as? String,
              let number = payload["height"] as? NSNumber
        else { return }
        let inlineReplyAnchor: WebKitWarmer.InlineReplyAnchor?
        if let reply = payload["inlineReply"] as? [String: Any],
           let messageID = reply["messageID"] as? String,
           !messageID.isEmpty,
           let x = reply["x"] as? NSNumber,
           let y = reply["y"] as? NSNumber,
           let width = reply["width"] as? NSNumber,
           let height = reply["height"] as? NSNumber {
            inlineReplyAnchor = WebKitWarmer.InlineReplyAnchor(
                messageID: messageID,
                x: CGFloat(x.doubleValue),
                y: CGFloat(y.doubleValue),
                width: CGFloat(width.doubleValue),
                height: CGFloat(height.doubleValue)
            )
        } else {
            inlineReplyAnchor = nil
        }
        let latestFrameReady = payload["latestFrameReady"] as? Bool == true
        let webView = message.webView
        Task { @MainActor [weak warmer, weak webView] in
            warmer?.publishHeight(
                from: webView,
                location: location,
                height: CGFloat(number.doubleValue),
                inlineReplyAnchor: inlineReplyAnchor,
                latestFrameReady: latestFrameReady
            )
        }
    }
}

final class MessageActionHandler: NSObject, WKScriptMessageHandler {
    weak var warmer: WebKitWarmer?

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == WebKitWarmer.messageActionMessageName,
              message.frameInfo.isMainFrame,
              let payload = message.body as? [String: Any],
              let actionName = payload["action"] as? String,
              let kind = WebKitWarmer.MessageAction.Kind(rawValue: actionName),
              let messageID = payload["messageID"] as? String,
              !messageID.isEmpty
        else { return }
        let attachmentID = payload["attachmentID"] as? String
        let webView = message.webView
        Task { @MainActor [weak warmer, weak webView] in
            warmer?.publishMessageAction(
                from: webView,
                kind: kind,
                messageID: messageID,
                attachmentID: attachmentID
            )
        }
    }
}

final class ExternalLinkHandler: NSObject, WKScriptMessageHandler {
    let openURL: (URL) -> Void

    init(openURL: @escaping (URL) -> Void) {
        self.openURL = openURL
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == WebKitWarmer.externalLinkMessageName,
              message.frameInfo.request.url?.scheme == EmailHTMLDocument.renderingScheme,
              let value = message.body as? String,
              let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              ["https", "http", "mailto"].contains(scheme)
        else { return }
        openURL(url)
    }
}
