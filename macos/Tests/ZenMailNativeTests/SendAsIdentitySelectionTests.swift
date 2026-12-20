// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Send As Identity Selection Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Testing
@testable import ZenMailNative

@Test func replyIdentityUsesAddressedAliasCaseInsensitivelyBeforePrimary() {
    let primary = SendAsIdentity(
        email: "primary@example.com", displayName: "Primary", signatureHTML: "<p>Primary</p>", isPrimary: true
    )
    let alias = SendAsIdentity(
        email: "billing@example.com", displayName: "Billing", signatureHTML: "<p>Billing</p>", isPrimary: false
    )

    let selected = SendAsIdentitySelection.defaultIdentity(
        in: [primary, alias],
        addressedRecipients: ["BILLING@example.com", "other@example.com"]
    )

    #expect(selected == alias)
}

@Test func newMessageIdentityFallsBackToPrimaryThenFirstAvailableAlias() {
    let first = SendAsIdentity(email: "first@example.com", displayName: nil, signatureHTML: "", isPrimary: false)
    let primary = SendAsIdentity(email: "primary@example.com", displayName: nil, signatureHTML: "", isPrimary: true)

    #expect(SendAsIdentitySelection.defaultIdentity(in: [first, primary]) == primary)
    #expect(SendAsIdentitySelection.defaultIdentity(in: [first]) == first)
}

@Test func authenticatedIdentityListAlwaysContainsTheOAuthAccountAndNeverAddsParticipants() {
    let alias = SendAsIdentity(
        email: "billing@example.com",
        displayName: "Billing",
        signatureHTML: "<p>Billing</p>",
        isPrimary: false
    )

    let available = SendAsIdentitySelection.authenticatedIdentities(
        gmailIdentities: [alias],
        accountEmail: "owner@example.com"
    )

    #expect(available.map(\.email) == ["owner@example.com", "billing@example.com"])
    #expect(available.first?.isPrimary == true)
    #expect(!available.contains { $0.email == "thread-participant@example.com" })
}

@Test func authenticatedIdentityListDedupesTheOAuthAccountCaseInsensitively() {
    let primary = SendAsIdentity(
        email: "OWNER@example.com",
        displayName: "Owner",
        signatureHTML: "<p>Owner</p>",
        isPrimary: true
    )

    let available = SendAsIdentitySelection.authenticatedIdentities(
        gmailIdentities: [primary],
        accountEmail: "owner@example.com"
    )

    #expect(available == [primary])
}

@Test func restoredOrStaleFromSelectionMustResolveInsideTheAuthenticatedList() {
    let primary = SendAsIdentity(
        email: "owner@example.com",
        displayName: "Owner",
        signatureHTML: "",
        isPrimary: true
    )
    let participant = SendAsIdentity(
        email: "lawyer@example.com",
        displayName: "Lawyer",
        signatureHTML: "",
        isPrimary: false
    )

    #expect(
        SendAsIdentitySelection.canonicalSelection(
            primary,
            in: [primary]
        ) == primary
    )
    #expect(
        SendAsIdentitySelection.canonicalSelection(
            participant,
            in: [primary]
        ) == nil
    )
}
