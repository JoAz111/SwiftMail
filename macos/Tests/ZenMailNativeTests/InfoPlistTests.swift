// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Info Plist Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing

@Test func infoPlistAllowsOnlyScopedWebContentTransport() throws {
    let plist = try loadAppInfoPlist()
    let ats = try #require(plist["NSAppTransportSecurity"] as? [String: Any])

    #expect(ats["NSAllowsArbitraryLoadsInWebContent"] as? Bool == true)
    #expect(ats["NSAllowsArbitraryLoads"] as? Bool != true)
}

@Test func sourcePlistLeavesTheGoogleCallbackToLocalPackaging() throws {
    let plist = try loadAppInfoPlist()
    let urlTypes = try #require(plist["CFBundleURLTypes"] as? [[String: Any]])
    let schemes = urlTypes.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    let callbackSchemes = schemes.filter { $0.hasPrefix("com.googleusercontent.apps.") }

    #expect(callbackSchemes.isEmpty)
}

@Test func infoPlistDeclaresMailtoAsAnEditorRoleURLType() throws {
    let plist = try loadAppInfoPlist()
    let urlTypes = try #require(plist["CFBundleURLTypes"] as? [[String: Any]])
    let mailtoType = try #require(urlTypes.first {
        ($0["CFBundleURLSchemes"] as? [String])?.contains("mailto") == true
    })

    #expect(mailtoType["CFBundleURLName"] as? String == "public.url.mailto")
    #expect(mailtoType["CFBundleTypeRole"] as? String == "Editor")
}

@Test func communicationNotificationsDeclareTheMessageIntentAndCapability() throws {
    let plist = try loadAppInfoPlist()
    let entitlements = try loadAppEntitlements()

    #expect(
        plist["NSUserActivityTypes"] as? [String] == ["INSendMessageIntent"],
        "macOS only decorates message notifications when the app declares its donated intent type"
    )
    #expect(
        entitlements["com.apple.developer.usernotifications.communication"] as? Bool == true,
        "the signed app must carry Apple's Communication Notifications capability"
    )
}

private func loadAppInfoPlist() throws -> [String: Any] {
    try loadPropertyList(named: "Info.plist")
}

private func loadAppEntitlements() throws -> [String: Any] {
    try loadPropertyList(named: "ZenMailNative.entitlements")
}

private func loadPropertyList(named name: String) throws -> [String: Any] {
    let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let plistURL = packageRoot.appendingPathComponent(name)
    let data = try Data(contentsOf: plistURL)
    let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
    return try #require(plist as? [String: Any])
}
