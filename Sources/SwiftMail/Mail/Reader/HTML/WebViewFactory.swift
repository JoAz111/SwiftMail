// SPDX-License-Identifier: MIT

import AppKit
import WebKit

extension WebKitWarmer {
    static func makeWebView(
        heightHandler: WKScriptMessageHandler,
        messageActionHandler: WKScriptMessageHandler,
        schemeHandler: WKURLSchemeHandler,
        externalURLOpener: @escaping (URL) -> Void,
        trackerRules: WKContentRuleList? = nil
    ) -> ScrollForwardingWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = sharedWebsiteDataStore
        // The reading and Zen surfaces are deliberately reused and may be
        // detached briefly while SwiftUI swaps presentations. Keep detached
        // views responsive without letting them run at full background speed;
        // the default suspend policy can pause JavaScript and layout before
        // the replacement view is mounted.
        configuration.preferences.inactiveSchedulingPolicy = .throttle
        let preferences = WKWebpagePreferences()
        // Email documents carry a CSP and no inline scripts/handlers. JavaScript
        // stays enabled for app-owned measurement/user scripts only.
        preferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences = preferences
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: EmailHTMLDocument.renderingScheme)
        configuration.userContentController.add(
            ExternalLinkHandler(openURL: externalURLOpener),
            contentWorld: externalLinkContentWorld,
            name: externalLinkMessageName
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: externalLinkScript, injectionTime: .atDocumentStart, forMainFrameOnly: false,
                in: externalLinkContentWorld
            )
        )
        addAppearanceScripts(to: configuration.userContentController)
        configuration.userContentController.add(heightHandler, name: heightInvalidationMessageName)
        configuration.userContentController.addUserScript(
            WKUserScript(source: heightInvalidationScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        )
        configuration.userContentController.add(
            messageActionHandler,
            contentWorld: messageActionContentWorld,
            name: messageActionMessageName
        )
        configuration.userContentController.addUserScript(
            WKUserScript(
                source: messageActionScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true,
                in: messageActionContentWorld
            )
        )
        if let trackerRules {
            configuration.userContentController.add(trackerRules)
        }

        let webView = ScrollForwardingWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = false
        // Native pinch/trackpad magnification is the macOS text-resizing path
        // for arbitrary HTML mail; SwiftUI Dynamic Type does not resize it.
        webView.allowsMagnification = true
        webView.setValue(false, forKey: "drawsBackground")
        // A reusable web view can still contain the prior email while a new
        // app-owned document is navigating. Cover its pixels without changing
        // WebKit's visibility: hidden or transparent web views can defer the
        // navigation whose commit callback is responsible for revealing them.
        mask(webView)
        return webView
    }

    #if DEBUG
    static func makeTestWarmer(
        trackerRulesLoader: @escaping () async -> WKContentRuleList?
    ) -> WebKitWarmer {
        WebKitWarmer(trackerRulesLoader: trackerRulesLoader)
    }

    static func makeTestWarmer(
        trackerRulesLoader: @escaping () async -> WKContentRuleList?,
        externalURLOpener: @escaping (URL) -> Void
    ) -> WebKitWarmer {
        WebKitWarmer(
            trackerRulesLoader: trackerRulesLoader,
            externalURLOpener: externalURLOpener
        )
    }

    static func makeTestWarmer(
        trackerRulesLoader: @escaping () async -> WKContentRuleList?,
        inlineImageResourceLoader: @escaping EmailInlineImageResourceLoader
    ) -> WebKitWarmer {
        let warmer = WebKitWarmer(trackerRulesLoader: trackerRulesLoader)
        warmer.setInlineImageResourceLoader(inlineImageResourceLoader)
        return warmer
    }

    static func makeTestWarmer(
        trackerRulesLoader: @escaping () async -> WKContentRuleList?,
        idleScheduler _: @escaping IdleScheduler
    ) -> WebKitWarmer {
        WebKitWarmer(
            trackerRulesLoader: trackerRulesLoader,
            externalURLOpener: Self.openExternalURL
        )
    }

    static func makeTestWebView(trackerRules: WKContentRuleList? = nil) -> ScrollForwardingWebView {
        makeWebView(
            heightHandler: HeightInvalidationHandler(),
            messageActionHandler: MessageActionHandler(),
            schemeHandler: EmailDocumentSchemeHandler(),
            externalURLOpener: { _ in },
            trackerRules: trackerRules
        )
    }
    #endif

    private static func addAppearanceScripts(to controller: WKUserContentController) {
        let appearanceResources = [
            "MailAuthorStylePolicy",
            "MailDarkAppearancePolicy",
            "MailClipboardRevert",
        ]
        if let appearanceScripts = try? appearanceResources.map({ resource in
            try MailRenderingResources.script(named: resource)
        }) {
            for source in appearanceScripts {
                controller.addUserScript(
                    WKUserScript(
                        source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false,
                        in: .world(name: "SwiftMailAuthorStylePolicy")
                    )
                )
            }
        }
        controller.addUserScript(
            WKUserScript(
                source: Self.appearanceReadyScript, injectionTime: .atDocumentEnd,
                forMainFrameOnly: false,
                in: .world(name: "SwiftMailAuthorStylePolicy")
            )
        )
    }
}
