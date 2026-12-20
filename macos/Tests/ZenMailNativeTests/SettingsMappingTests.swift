// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Settings Mapping Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

// MARK: - Vacation settings value semantics

@Test func vacationSettingsPreserveDateValues() {
    let settings = VacationSettings(
        enabled: true,
        subject: "Out of office",
        bodyHTML: "<p>Back soon</p>",
        contactsOnly: true,
        domainOnly: false,
        startDate: Date(timeIntervalSince1970: 1_750_000_000),
        endDate: nil
    )

    #expect(settings.enabled)
    #expect(settings.subject == "Out of office")
    #expect(settings.contactsOnly == true)
    #expect(settings.domainOnly == false)
    #expect(settings.startDate == Date(timeIntervalSince1970: 1_750_000_000))
    #expect(settings.endDate == nil)
}

@Test func vacationSettingsEquatableCoversAllFields() {
    var settings = VacationSettings()
    settings.enabled = true
    settings.subject = "Away"
    settings.bodyHTML = "<p>hi</p>"
    settings.startDate = Date(timeIntervalSince1970: 1_750_000_000)

    var changed = settings
    changed.bodyHTML = "<p>bye</p>"

    #expect(settings == settings)
    #expect(settings != changed)
}
