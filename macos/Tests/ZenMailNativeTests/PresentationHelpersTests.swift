// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Presentation Helpers Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Testing
import SwiftUI
@testable import ZenMailNative

@Test func threadGroupingByDateLabelPreservesOrder() {
    let groups = ThreadGrouping.groups(PreviewData.threads)
    #expect(!groups.isEmpty)
    // flattening the groups reproduces the original thread order
    #expect(groups.flatMap { $0.threads }.map(\.id) == PreviewData.threads.map(\.id))
    // each bucket label appears once (same dateLabel collapses)
    #expect(Set(groups.map { $0.bucket }).count == groups.count)
}

@Test func avatarHueIsDeterministic() {
    #expect(AvatarColor.hueIndex(for: "GitHub") == AvatarColor.hueIndex(for: "GitHub"))
    #expect(AvatarColor.hueIndex(for: "GitHub") != AvatarColor.hueIndex(for: "Stripe"))
}
