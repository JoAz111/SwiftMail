// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Reply Builder Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

private let me = "jordan@swiftmail.example"

private struct ReplyEnvelopeTestRNG {
    private var state: UInt64 = 0x5A17_CCF0_91E2_4D3B

    mutating func next(_ upperBound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 32) % UInt64(upperBound))
    }

    mutating func bool() -> Bool {
        next(2) == 0
    }
}

private func thread(
    subject: String = "Quarterly numbers",
    bodyHTML: String = "<p>preview html</p>"
) -> MailThread {
    MailThread(
        id: "t1", sender: "Ada Lovelace", senderEmail: "ada@example.com",
        subject: subject, snippet: "", dateLabel: "", categories: [],
        avatarText: "A", isUnread: false, bodyPreview: "preview text",
        bodyHTML: bodyHTML
    )
}

private func message(
    id: String = "m9",
    senderEmail: String = "ada@example.com",
    senderName: String? = "Ada Lovelace",
    recipients: [MessageRecipient] = [
        MessageRecipient(name: nil, email: me, kind: "to"),
        MessageRecipient(name: "Carl", email: "carl@example.com", kind: "to"),
        MessageRecipient(name: nil, email: "dora@example.com", kind: "cc"),
    ],
    bodyHTML: String = "<p>original body</p>",
    timestamp: Int64 = 1_780_000_000,
    rfcMessageID: String? = nil,
    isDraft: Bool = false
) -> MailMessage {
    MailMessage(
        id: id, threadID: "t1", senderName: senderName, senderEmail: senderEmail,
        subject: "", timestamp: timestamp, bodyHTML: bodyHTML, bodyText: nil,
        rfcMessageID: rfcMessageID,
        recipients: recipients,
        isDraft: isDraft
    )
}

// MARK: - Reply

@Test func replyTargetsTheLastMessageSender() {
    let ctx = ReplyBuilder.make(mode: .reply, thread: thread(), messages: [message()], ownEmail: me)

    #expect(ctx.to == ["ada@example.com"])
    #expect(ctx.cc.isEmpty)
    #expect(ctx.subject == "Re: Quarterly numbers")
    #expect(ctx.replyToRFCMessageID == "m9")
    #expect(ctx.threadID == "t1")
}

@Test func autosavedDraftDoesNotReplaceTheReplyTarget() {
    let received = message(
        id: "received",
        senderEmail: "ada@example.com",
        rfcMessageID: "<received@example.com>"
    )
    let autosavedDraft = message(
        id: "draft",
        senderEmail: me,
        senderName: "Jordan",
        recipients: [
            MessageRecipient(name: "Ada", email: "ada@example.com", kind: "to"),
        ],
        bodyHTML: "<p>Still writing</p>",
        timestamp: received.timestamp + 1,
        isDraft: true
    )

    let before = ReplyBuilder.make(
        mode: .reply,
        thread: thread(),
        messages: [received],
        ownEmail: me
    )
    let after = ReplyBuilder.make(
        mode: .reply,
        thread: thread(),
        messages: [received, autosavedDraft],
        ownEmail: me
    )

    #expect(after.targetMessageID == before.targetMessageID)
    #expect(after.replyToRFCMessageID == before.replyToRFCMessageID)
    #expect(after.to == before.to)
}

@Test func replySubjectDoesNotStackRePrefixes() {
    let ctx = ReplyBuilder.make(mode: .reply, thread: thread(subject: "Re: Quarterly numbers"), messages: [message()], ownEmail: me)
    #expect(ctx.subject == "Re: Quarterly numbers")
}

@Test func replyToYourOwnMessageTargetsItsRecipients() {
    // Replying from the Sent view: the last message is mine, so "reply" must
    // go to the people I wrote to — not bounce back to myself.
    let mine = message(senderEmail: me, senderName: "Jordan")
    let ctx = ReplyBuilder.make(mode: .reply, thread: thread(), messages: [mine], ownEmail: me)

    #expect(ctx.to == ["carl@example.com"])
    #expect(!ctx.to.contains(me))
}

@Test func replyFallsBackToThreadSenderWhenMessagesHaveNotLoaded() {
    let ctx = ReplyBuilder.make(mode: .reply, thread: thread(), messages: [], ownEmail: me)
    #expect(ctx.to == ["ada@example.com"])
    #expect(ctx.replyToRFCMessageID == nil)
    #expect(ctx.threadID == "t1")
}

@Test func replyTargetsTheExplicitMessageInsteadOfTheNewestConversationMessage() {
    let earlier = message(
        id: "m1",
        senderEmail: "first@example.com",
        senderName: "First Sender",
        bodyHTML: "<p>the selected request</p>",
        timestamp: 1_770_000_000,
        rfcMessageID: "<first-rfc@example.com>"
    )
    let newest = message(
        id: "m2",
        senderEmail: "latest@example.com",
        senderName: "Latest Sender",
        bodyHTML: "<p>the newest reply</p>",
        timestamp: 1_780_000_000,
        rfcMessageID: "<latest-rfc@example.com>"
    )

    let ctx = ReplyBuilder.make(
        mode: .reply,
        thread: thread(),
        messages: [earlier, newest],
        targetMessage: earlier,
        ownEmails: [me]
    )

    #expect(ctx.to == ["first@example.com"])
    #expect(ctx.replyToRFCMessageID == "<first-rfc@example.com>")
    #expect(ctx.targetMessageID == "m1")
    #expect(ctx.targetSenderName == "First Sender")
    #expect(ctx.targetTimestamp == 1_770_000_000)
    #expect(ctx.quotedHTML.contains("the selected request"))
    #expect(!ctx.quotedHTML.contains("the newest reply"))
}

@Test func replyHonorsTheSelectedMessagesReplyToHeader() {
    let msg = message(recipients: [
        MessageRecipient(name: "Replies", email: "case-replies@example.com", kind: "reply-to"),
        MessageRecipient(name: nil, email: me, kind: "to"),
    ])

    let ctx = ReplyBuilder.make(
        mode: .reply,
        thread: thread(),
        messages: [msg],
        targetMessage: msg,
        ownEmails: [me]
    )

    #expect(ctx.to == ["case-replies@example.com"])
    #expect(!ctx.to.contains("ada@example.com"))
}

// MARK: - Reply all

@Test func replyAllPutsSenderInToAndOthersInCcWithoutSelf() {
    let ctx = ReplyBuilder.make(mode: .replyAll, thread: thread(), messages: [message()], ownEmail: me)

    #expect(ctx.to == ["ada@example.com"])
    #expect(ctx.cc == ["carl@example.com", "dora@example.com"])
    #expect(!ctx.cc.contains(me))
}

@Test func replyAllDedupesTheSenderOutOfCc() {
    // Sender also appears as an explicit recipient — must not be CC'd twice.
    let msg = message(recipients: [
        MessageRecipient(name: nil, email: "ada@example.com", kind: "to"),
        MessageRecipient(name: nil, email: me, kind: "cc"),
    ])
    let ctx = ReplyBuilder.make(mode: .replyAll, thread: thread(), messages: [msg], ownEmail: me)

    #expect(ctx.to == ["ada@example.com"])
    #expect(ctx.cc.isEmpty)
}

@Test func replyContextRetainsOriginalToAndCcForIdentitySelection() {
    let msg = message(recipients: [
        MessageRecipient(name: nil, email: "billing@example.com", kind: "to"),
        MessageRecipient(name: nil, email: "team@example.com", kind: "cc"),
        MessageRecipient(name: nil, email: "hidden@example.com", kind: "bcc"),
    ])

    let context = ReplyBuilder.make(mode: .reply, thread: thread(), messages: [msg], ownEmail: me)

    #expect(context.addressedRecipients == ["billing@example.com", "team@example.com"])
}

@Test func replyAllExcludesEveryOwnAliasAndNeverLeaksBccRecipients() {
    let msg = message(recipients: [
        MessageRecipient(name: nil, email: me, kind: "to"),
        MessageRecipient(name: nil, email: "alias@swiftmail.example", kind: "cc"),
        MessageRecipient(name: nil, email: "team@example.com", kind: "to"),
        MessageRecipient(name: nil, email: "TEAM@example.com", kind: "cc"),
        MessageRecipient(name: nil, email: "blind@example.com", kind: "bcc"),
    ])

    let ctx = ReplyBuilder.make(
        mode: .replyAll,
        thread: thread(),
        messages: [msg],
        targetMessage: msg,
        ownEmails: [me, "alias@swiftmail.example"]
    )

    #expect(ctx.to == ["ada@example.com"])
    #expect(ctx.cc == ["team@example.com"])
    #expect(!ctx.cc.contains(me))
    #expect(!ctx.cc.contains("alias@swiftmail.example"))
    #expect(!ctx.cc.contains("blind@example.com"))
    #expect(ctx.addressedRecipients == [me, "alias@swiftmail.example", "team@example.com", "TEAM@example.com"])
}

@Test func replyRecipientMatrixPreservesTheSelectedMessagesExactEnvelope() {
    struct Scenario {
        let name: String
        let mode: ReplyMode
        let sender: String
        let recipients: [MessageRecipient]
        let ownEmails: [String]
        let expectedTo: [String]
        let expectedCc: [String]
    }

    let scenarios: [Scenario] = [
        Scenario(
            name: "inbound with legal team copied",
            mode: .replyAll,
            sender: "lead@law.example",
            recipients: [
                MessageRecipient(name: nil, email: me, kind: "to"),
                MessageRecipient(name: nil, email: "partner@law.example", kind: "cc"),
                MessageRecipient(name: nil, email: "associate@law.example", kind: "cc"),
            ],
            ownEmails: [me],
            expectedTo: ["lead@law.example"],
            expectedCc: ["partner@law.example", "associate@law.example"]
        ),
        Scenario(
            name: "inbound with another direct recipient",
            mode: .replyAll,
            sender: "lead@law.example",
            recipients: [
                MessageRecipient(name: nil, email: me, kind: "to"),
                MessageRecipient(name: nil, email: "client@example.com", kind: "to"),
                MessageRecipient(name: nil, email: "partner@law.example", kind: "cc"),
            ],
            ownEmails: [me],
            expectedTo: ["lead@law.example"],
            expectedCc: ["client@example.com", "partner@law.example"]
        ),
        Scenario(
            name: "sent message preserves original To and Cc roles",
            mode: .replyAll,
            sender: me,
            recipients: [
                MessageRecipient(name: nil, email: "lead@law.example", kind: "to"),
                MessageRecipient(name: nil, email: "client@example.com", kind: "to"),
                MessageRecipient(name: nil, email: "partner@law.example", kind: "cc"),
            ],
            ownEmails: [me],
            expectedTo: ["lead@law.example", "client@example.com"],
            expectedCc: ["partner@law.example"]
        ),
        Scenario(
            name: "sent message from an authenticated alias",
            mode: .replyAll,
            sender: "alias@swiftmail.example",
            recipients: [
                MessageRecipient(name: nil, email: "lead@law.example", kind: "to"),
                MessageRecipient(name: nil, email: me, kind: "cc"),
                MessageRecipient(name: nil, email: "partner@law.example", kind: "cc"),
            ],
            ownEmails: [me, "alias@swiftmail.example"],
            expectedTo: ["lead@law.example"],
            expectedCc: ["partner@law.example"]
        ),
        Scenario(
            name: "reply-to replaces author without duplicating either",
            mode: .replyAll,
            sender: "mailer@example.com",
            recipients: [
                MessageRecipient(name: nil, email: "case@example.com", kind: "reply-to"),
                MessageRecipient(name: nil, email: me, kind: "to"),
                MessageRecipient(name: nil, email: "case@example.com", kind: "cc"),
            ],
            ownEmails: [me],
            expectedTo: ["case@example.com"],
            expectedCc: []
        ),
        Scenario(
            name: "bcc is never inherited",
            mode: .replyAll,
            sender: "lead@law.example",
            recipients: [
                MessageRecipient(name: nil, email: me, kind: "to"),
                MessageRecipient(name: nil, email: "authorized@example.com", kind: "cc"),
                MessageRecipient(name: nil, email: "secret@example.com", kind: "bcc"),
            ],
            ownEmails: [me],
            expectedTo: ["lead@law.example"],
            expectedCc: ["authorized@example.com"]
        ),
        Scenario(
            name: "case variants dedupe without changing the first visible address",
            mode: .replyAll,
            sender: "lead@law.example",
            recipients: [
                MessageRecipient(name: nil, email: me.uppercased(), kind: "to"),
                MessageRecipient(name: nil, email: "Partner@law.example", kind: "cc"),
                MessageRecipient(name: nil, email: "partner@LAW.example", kind: "cc"),
            ],
            ownEmails: [me],
            expectedTo: ["lead@law.example"],
            expectedCc: ["Partner@law.example"]
        ),
        Scenario(
            name: "self-only message remains a self reply without inventing cc",
            mode: .replyAll,
            sender: me,
            recipients: [
                MessageRecipient(name: nil, email: me, kind: "to"),
            ],
            ownEmails: [me],
            expectedTo: [me],
            expectedCc: []
        ),
        Scenario(
            name: "ordinary reply never silently carries cc",
            mode: .reply,
            sender: "lead@law.example",
            recipients: [
                MessageRecipient(name: nil, email: me, kind: "to"),
                MessageRecipient(name: nil, email: "partner@law.example", kind: "cc"),
            ],
            ownEmails: [me],
            expectedTo: ["lead@law.example"],
            expectedCc: []
        ),
    ]

    for scenario in scenarios {
        let selected = message(
            id: "selected-\(scenario.name)",
            senderEmail: scenario.sender,
            recipients: scenario.recipients
        )
        let context = ReplyBuilder.make(
            mode: scenario.mode,
            thread: thread(),
            messages: [selected],
            targetMessage: selected,
            ownEmails: scenario.ownEmails
        )

        #expect(context.to == scenario.expectedTo, "\(scenario.name): To must match")
        #expect(context.cc == scenario.expectedCc, "\(scenario.name): Cc must match")
        #expect(
            Set(context.to.map { $0.lowercased() }).isDisjoint(
                with: Set(context.cc.map { $0.lowercased() })
            ),
            "\(scenario.name): an address cannot be both To and Cc"
        )
        #expect(
            context.cc.allSatisfy { candidate in
                !scenario.recipients.contains {
                    $0.kind == "bcc"
                        && $0.email.caseInsensitiveCompare(candidate) == .orderedSame
                }
            },
            "\(scenario.name): Bcc must never leak into a reply"
        )
    }
}

@Test func replyAllFailsClosedUntilTheSelectedMessageEnvelopeIsLoaded() {
    let cold = ReplyBuilder.make(
        mode: .replyAll,
        thread: thread(),
        messages: [],
        targetMessage: nil,
        ownEmails: [me]
    )
    let loadedMessage = message()
    let loaded = ReplyBuilder.make(
        mode: .replyAll,
        thread: thread(),
        messages: [loadedMessage],
        targetMessage: loadedMessage,
        ownEmails: [me]
    )

    #expect(cold.recipientEnvelopeAvailable == false)
    #expect(loaded.recipientEnvelopeAvailable == true)
}

@Test func replyAllTreatsTheOAuthPrimaryAsSelfBeforeTheSendAsCacheWarms() {
    let authenticated = SendAsIdentitySelection.authenticatedIdentities(
        gmailIdentities: [],
        accountEmail: me
    )
    let selected = message(
        senderEmail: "lead@law.example",
        recipients: [
            MessageRecipient(name: nil, email: me, kind: "to"),
            MessageRecipient(name: nil, email: "partner@law.example", kind: "cc"),
        ]
    )

    let context = ReplyBuilder.make(
        mode: .replyAll,
        thread: thread(),
        messages: [selected],
        targetMessage: selected,
        ownEmails: authenticated.map(\.email)
    )

    #expect(context.to == ["lead@law.example"])
    #expect(context.cc == ["partner@law.example"])
    #expect(!context.cc.contains { $0.caseInsensitiveCompare(me) == .orderedSame })
}

@Test func recipientSeedRecognizesOnlyTheUntouchedAutomaticEnvelope() {
    let selected = message(recipients: [
        MessageRecipient(name: nil, email: me, kind: "to"),
        MessageRecipient(name: nil, email: "Partner@law.example", kind: "cc"),
    ])
    let context = ReplyBuilder.make(
        mode: .replyAll,
        thread: thread(),
        messages: [selected],
        targetMessage: selected,
        ownEmails: [me]
    )
    let seed = ReplyRecipientSeed(context: context)

    #expect(seed.matchesCurrent(
        to: ["ADA@example.com"],
        cc: ["partner@LAW.example"],
        bcc: []
    ))
    #expect(!seed.matchesCurrent(
        to: ["ada@example.com"],
        cc: ["different@example.com"],
        bcc: []
    ))
    #expect(!seed.matchesCurrent(
        to: ["ada@example.com"],
        cc: ["partner@law.example"],
        bcc: ["hidden@example.com"]
    ))
}

@Test func replyEnvelopeInvariantSweepCoversTwoThousandRoleAndCaseCombinations() {
    let ownEmails = [me, "alias@swiftmail.example"]
    let external = (0..<16).map { "person\($0)@example.com" }
    var rng = ReplyEnvelopeTestRNG()

    for iteration in 0..<2_000 {
        let sender = rng.next(5) == 0
            ? ownEmails[rng.next(ownEmails.count)]
            : external[rng.next(external.count)]
        var recipients: [MessageRecipient] = []
        for _ in 0..<rng.next(24) {
            let source = rng.next(6) == 0
                ? ownEmails[rng.next(ownEmails.count)]
                : external[rng.next(external.count)]
            let email = rng.bool() ? source.uppercased() : source
            let kind = ["to", "cc", "bcc"][rng.next(3)]
            recipients.append(MessageRecipient(name: nil, email: email, kind: kind))
            if rng.next(7) == 0 {
                recipients.append(MessageRecipient(name: nil, email: source, kind: kind))
            }
        }
        if rng.next(4) == 0 {
            recipients.append(MessageRecipient(
                name: nil,
                email: external[rng.next(external.count)],
                kind: "reply-to"
            ))
        }

        let selected = message(
            id: "sweep-\(iteration)",
            senderEmail: sender,
            recipients: recipients
        )
        let context = ReplyBuilder.make(
            mode: .replyAll,
            thread: thread(),
            messages: [selected],
            targetMessage: selected,
            ownEmails: ownEmails
        )
        let normalizedTo = context.to.map { $0.lowercased() }
        let normalizedCc = context.cc.map { $0.lowercased() }
        let toSet = Set(normalizedTo)
        let ccSet = Set(normalizedCc)
        let ownSet = Set(ownEmails.map { $0.lowercased() })
        let visibleSourceSet = Set(
            recipients
                .filter { $0.kind == "to" || $0.kind == "cc" }
                .map { $0.email.lowercased() }
        )

        #expect(normalizedTo.count == toSet.count, "iteration \(iteration): To must dedupe")
        #expect(normalizedCc.count == ccSet.count, "iteration \(iteration): Cc must dedupe")
        #expect(toSet.isDisjoint(with: ccSet), "iteration \(iteration): To and Cc must be disjoint")
        #expect(ccSet.isDisjoint(with: ownSet), "iteration \(iteration): Cc cannot contain an own identity")
        #expect(
            ccSet.isSubset(of: visibleSourceSet),
            "iteration \(iteration): Cc may only come from the selected message's To/Cc headers"
        )
        #expect(
            context.cc.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
            "iteration \(iteration): Cc cannot contain an empty address"
        )
    }
}

@Test func replyRecipientSummaryUsesFirstNamesAndNaturalPunctuation() {
    let summary = ReplyRecipientSummary.title(
        to: ["elisha@example.com"],
        cc: ["shauli@example.com", "laura@example.com"],
        displayNames: [
            "elisha@example.com": "Elisha Barron",
            "shauli@example.com": "Shauli Bar-On",
            "laura@example.com": "Laura Stone",
        ]
    )

    #expect(summary == "to Elisha, Shauli & Laura")
}

@Test func replyRecipientSummaryDeduplicatesAndKeepsUnknownAddressesExplicit() {
    let summary = ReplyRecipientSummary.title(
        to: ["editorial@html-lab.test"],
        cc: ["EDITORIAL@html-lab.test", "reviewer@example.com"]
    )

    #expect(summary == "to editorial@html-lab.test & reviewer@example.com")
}

@Test func replyContextCarriesSelectedEnvelopeDisplayNames() {
    let selected = message(
        senderEmail: "elisha@example.com",
        senderName: "Elisha Barron",
        recipients: [
            MessageRecipient(name: nil, email: me, kind: "to"),
            MessageRecipient(name: "Shauli Bar-On", email: "shauli@example.com", kind: "to"),
            MessageRecipient(name: "Laura Stone", email: "laura@example.com", kind: "cc"),
        ]
    )
    let context = ReplyBuilder.make(
        mode: .replyAll,
        thread: thread(),
        messages: [selected],
        targetMessage: selected,
        ownEmails: [me]
    )

    #expect(ReplyRecipientSummary.title(
        to: context.to,
        cc: context.cc,
        displayNames: context.recipientDisplayNames
    ) == "to Elisha, Shauli & Laura")
}

@Test func inlineReplyKeepsRecipientFieldsCollapsedUntilRequested() throws {
    let source = try String(
        contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/ZenMailNative/Views/ReadingPaneView.swift"),
        encoding: .utf8
    )

    #expect(source.contains("private var recipientsVisible: Bool {\n        showRecipients\n    }"))
    #expect(source.contains("showRecipients = false\n        showCcBcc = false"))
    #expect(source.contains("toggleRecipientDisclosure()"))
    #expect(source.contains("Show To, Cc, and Bcc fields"))
    #expect(!source.contains("ReplyRecipientDisclosure"))
}

@Test func inlineReplyAllUsesTheSelectedMessagesCcEnvelope() {
    let earlier = message(
        id: "earlier",
        senderEmail: "earlier@example.com",
        recipients: [
            MessageRecipient(name: nil, email: me, kind: "to"),
            MessageRecipient(name: nil, email: "earlier-cc@example.com", kind: "cc"),
        ]
    )
    let latest = message(
        id: "latest",
        senderEmail: "latest@example.com",
        recipients: [
            MessageRecipient(name: nil, email: me, kind: "to"),
            MessageRecipient(name: nil, email: "latest-cc@example.com", kind: "cc"),
        ]
    )

    let context = ReplyBuilder.make(
        mode: .replyAll,
        thread: thread(),
        messages: [earlier, latest],
        targetMessage: earlier,
        ownEmails: [me]
    )

    #expect(context.to == ["earlier@example.com"])
    #expect(context.cc == ["earlier-cc@example.com"])
}

// MARK: - Forward

@Test func forwardStartsACleanDraftWithFwdSubjectAndQuote() {
    let ctx = ReplyBuilder.make(mode: .forward, thread: thread(), messages: [message()], ownEmail: me)

    #expect(ctx.to.isEmpty)
    #expect(ctx.cc.isEmpty)
    #expect(ctx.subject == "Fwd: Quarterly numbers")
    // A forward starts a new conversation — no threading headers.
    #expect(ctx.replyToRFCMessageID == nil)
    #expect(ctx.threadID == nil)
    #expect(ctx.quotedHTML.contains("<p>original body</p>"))
}

@Test func forwardSubjectDoesNotStackFwdPrefixes() {
    let ctx = ReplyBuilder.make(mode: .forward, thread: thread(subject: "Fwd: Quarterly numbers"), messages: [message()], ownEmail: me)
    #expect(ctx.subject == "Fwd: Quarterly numbers")
}

@Test func forwardUsesOnlyTheExplicitMessagesBody() {
    let selected = message(id: "m1", bodyHTML: "<p>selected body</p>")
    let newest = message(id: "m2", bodyHTML: "<p>newest body</p>")

    let ctx = ReplyBuilder.makeUnpreparedForward(
        thread: thread(),
        messages: [selected, newest],
        targetMessage: selected,
        ownEmails: [me]
    )

    #expect(ctx.targetMessageID == "m1")
    #expect(ctx.quotedHTML.contains("selected body"))
    #expect(!ctx.quotedHTML.contains("newest body"))
}

@Test func forwardReplacesCIDImagesWithoutTouchingRemoteOrDataImages() {
    let body = #"<p>Before</p><img src="CID:%3Clogo%40example.test%3E" alt="Company &amp; logo"><img src="cid:missing@example.test"><img src="https://example.test/photo.png"><img src="data:image/png;base64,AA==">"#

    let ctx = ReplyBuilder.make(
        mode: .forward,
        thread: thread(),
        messages: [message(bodyHTML: body)],
        ownEmail: me
    )

    #expect(!ctx.quotedHTML.lowercased().contains("cid:"))
    #expect(ctx.quotedHTML.contains("Company &amp; logo"))
    #expect(ctx.quotedHTML.contains("Inline image omitted"))
    #expect(ctx.quotedHTML.contains(#"src="https://example.test/photo.png""#))
    #expect(ctx.quotedHTML.contains(#"src="data:image/png;base64,AA==""#))
}

@Test func replyLeavesCIDImagesForTheReadingPaneRenderer() {
    let body = #"<p>Before</p><img src="cid:logo@example.test" alt="Company logo">"#

    let ctx = ReplyBuilder.make(
        mode: .reply,
        thread: thread(),
        messages: [message(bodyHTML: body)],
        ownEmail: me
    )

    #expect(ctx.quotedHTML.contains(#"src="cid:logo@example.test""#))
    #expect(!ctx.quotedHTML.contains("Inline image omitted"))
}

// MARK: - Quote block

@Test func quoteEscapesSenderNameAndContainsOriginalBody() {
    let sneaky = message(senderName: "Ada <script>alert(1)</script>")
    let ctx = ReplyBuilder.make(mode: .reply, thread: thread(), messages: [sneaky], ownEmail: me)

    #expect(!ctx.quotedHTML.contains("<script>"))
    #expect(ctx.quotedHTML.contains("&lt;script&gt;"))
    #expect(ctx.quotedHTML.contains("<p>original body</p>"))
    #expect(ctx.quotedHTML.contains("wrote:"))
}

@Test func replyQuotePreservesSanitizedHTMLWithoutBuildingAPlaintextPreview() {
    let safeBody = MailHTMLSanitizer.sanitize(
        "<p><strong>Rich</strong> <a href=\"https://example.com\">link</a></p>"
            + "<table><tr><td>Cell</td></tr></table>"
    )
    let context = ReplyBuilder.make(
        mode: .reply,
        thread: thread(bodyHTML: safeBody),
        messages: [message(bodyHTML: safeBody)],
        ownEmail: me
    )

    #expect(context.quotedHTML.contains("<strong>Rich</strong>"))
    #expect(context.quotedHTML.contains("<table>"))
    #expect(context.quotedHTML.contains("gmail_quote"))
    #expect(context.quotedHTML.contains("blockquote"))
}

@Test func outgoingReplyBodyAppendsOneMachineQuoteWithoutMutatingUserHTML() {
    let ctx = ReplyBuilder.make(
        mode: .reply,
        thread: thread(),
        messages: [message()],
        ownEmail: me
    )
    let userHTML = "<p>My answer</p>"

    let outgoing = ReplyBuilder.outgoingHTML(userHTML: userHTML, context: ctx)

    #expect(outgoing == userHTML + ctx.quotedHTML)
    #expect(outgoing.components(separatedBy: #"class="gmail_quote zen-quote""#).count == 2)
}

// MARK: - Plain text to HTML

@Test func plainTextBodyIsEscapedAndLineBroken() {
    let html = ReplyBuilder.plainTextToHTML("1 < 2 & 2 > 1\nsecond line")
    #expect(html.contains("1 &lt; 2 &amp; 2 &gt; 1"))
    #expect(html.contains("<br>"))
    #expect(html.contains("second line"))
}

// MARK: - Store reply state

@MainActor
@Test func showReplyCardRequiresAnOpenedThreadAndTracksMode() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()

    store.showReplyCard(mode: .replyAll)
    #expect(store.isReplyCardVisible == false) // nothing opened yet

    store.openSelectedThread()
    store.showReplyCard(mode: .replyAll)
    #expect(store.isReplyCardVisible)
    #expect(store.replyMode == .replyAll)

    store.hideReplyCard()
    #expect(store.replyMode == nil)
    #expect(store.isReplyCardVisible == false)
}

@MainActor
@Test func messageLevelReplyStateRejectsUnknownTargetsAndKeepsTheSelectedMessage() throws {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    store.startTutorial()
    let sarah = try #require(store.threads.first { $0.id == "tut-sarah" })
    store.open(sarah)
    store.tutorialSimulateSarahReply()
    #expect(store.openedMessages.map(\.id) == ["msg-sarah-1", "msg-sarah-2"])

    store.showReplyCard(mode: .reply, targetMessageID: "not-in-this-thread")
    #expect(!store.isReplyCardVisible)

    store.showReplyCard(mode: .replyAll, targetMessageID: "msg-sarah-1")

    #expect(store.isReplyCardVisible)
    #expect(store.replyTargetMessageID == "msg-sarah-1")
    #expect(store.replyContext?.targetMessageID == "msg-sarah-1")

    store.hideReplyCard()
    #expect(store.replyTargetMessageID == nil)
}

@MainActor
@Test func collapsedReplyDraftAcknowledgesOneDraftPerTargetUntilSendOrDiscard() async throws {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()
    let accountID = try #require(store.visibleAccountID)
    let replySlot = DraftEditorSlot.reply(
        threadID: "thread-1",
        mode: .reply,
        targetMessageID: "message-1"
    )
    let replyAllSlot = DraftEditorSlot.reply(
        threadID: "thread-1",
        mode: .replyAll,
        targetMessageID: "message-1"
    )
    store.retainCollapsedReplyDraft(
        CollapsedReplyDraft(
            accountID: accountID,
            draftID: "draft-reply",
            slot: replySlot,
            threadID: "thread-1",
            targetMessageID: "message-1",
            mode: .reply,
            recipientSummary: "ada@example.com",
            preview: "First version"
        )
    )
    store.retainCollapsedReplyDraft(
        CollapsedReplyDraft(
            accountID: accountID,
            draftID: "draft-reply-all",
            slot: replyAllSlot,
            threadID: "thread-1",
            targetMessageID: "message-1",
            mode: .replyAll,
            recipientSummary: "ada@example.com",
            preview: "Replacement version"
        )
    )

    let visible = store.collapsedReplyDrafts(threadID: "thread-1")
    #expect(visible.count == 1)
    #expect(visible.first?.draftID == "draft-reply-all")
    #expect(visible.first?.replyMode == .replyAll)

    store.removeCollapsedReplyDraft(slot: replyAllSlot)
    #expect(store.collapsedReplyDrafts(threadID: "thread-1").isEmpty)
}

@MainActor
@Test func persistedReplyDraftReturnsToItsOriginalMessageContinuation() async throws {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()
    let accountID = try #require(store.visibleAccountID)
    let target = message(
        id: "message-local",
        senderEmail: "sophia@example.com",
        senderName: "Sophia",
        rfcMessageID: "<message-rfc@example.com>"
    )
    let persisted = DraftRecord(
        draftID: "reply:persisted",
        mode: .replyAll,
        threadID: "t1",
        replyToRFCMessageID: "<message-rfc@example.com>",
        gmailDraftID: "gmail-draft",
        to: ["sophia@example.com"],
        cc: ["jordan@example.com"],
        bcc: [],
        subject: "Re: Test",
        bodyHTML: "<p>Still working on this reply</p>",
        syncState: .synced,
        updatedAt: Date()
    )

    #expect(store.retainPersistedCollapsedReplyDraft(
        persisted,
        accountID: accountID,
        messages: [target]
    ))
    let marker = try #require(store.collapsedReplyDraft(
        threadID: "t1",
        targetMessageID: "message-local"
    ))
    #expect(marker.draftID == "reply:persisted")
    #expect(marker.mode == .replyAll)
    #expect(marker.preview == "Still working on this reply")
}

@MainActor
@Test func archivingDismissesTheReplyCard() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()
    store.openSelectedThread()
    store.showReplyCard(mode: .reply)

    store.archiveSelected()

    #expect(store.replyMode == nil)
    #expect(store.isReplyCardVisible == false)
}

@MainActor
@Test func beginForwardPrefillsComposeFromOpenedThread() async {
    let store = makeTestMailStore(engine: PreviewZenMailEngine())
    await store.load()
    store.openSelectedThread()

    let began = store.beginForward()

    #expect(began)
    #expect(store.composePrefill?.subject.hasPrefix("Fwd: ") == true)
    #expect(store.composePrefill?.bodyHTML.contains("wrote:") == true)
}

@Test func previewListForwardResolvesNoAttachmentsWithoutSurfacingAnUnsupportedError() async throws {
    let engine = PreviewZenMailEngine()
    let store = MailStore(
        engine: engine,
        operations: TestMailOperationUIOperations(engine: engine),
        visibleAccountID: "preview"
    )
    await store.load()

    #expect(store.beginForward())
    let prefill = try #require(store.composePrefill)
    let attachments = try await store.consumePreparedAttachments(
        accountID: prefill.accountID!,
        draftID: prefill.draftID
    )

    #expect(attachments.isEmpty)
}
