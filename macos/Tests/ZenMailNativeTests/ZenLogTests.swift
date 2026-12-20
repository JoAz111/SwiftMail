// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Zen Log Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Test func zenLogUsesStableSubsystemAndRequiredCategories() {
    #expect(ZenLog.subsystem == "app.zenmail")
    #expect(ZenLog.categoryNames == ["auth", "render", "send", "sync"])
}

@Test func diagnosticSanitizerRemovesAddressesAndTokenDenseValues() {
    let token = "ya29." + String(repeating: "test1234", count: 6)
    let value = ZenLogRedaction.sanitize("failed for person@example.com token=\(token)")
    #expect(!value.contains("person@example.com"))
    #expect(!value.contains(token))
    #expect(value.contains("[email]"))
    #expect(value.contains("[token]"))
}

@Test func diagnosticSanitizerPreservesURLsPathsAndNormalErrors() {
    let values = [
        "GET https://gmail.googleapis.com/gmail/v1/users/me/threads/abc invalid_grant",
        "POST /gmail/v1/users/me/drafts/send invalid_grant",
    ]

    for value in values {
        #expect(ZenLogRedaction.sanitize(value) == value)
        #expect(!ZenLogRedaction.containsSensitiveValue(value))
    }
}

@Test func diagnosticSanitizerPreservesPunctuationAndDetectsSensitiveValues() {
    let value = "failed for (person@example.com),"

    #expect(ZenLogRedaction.sanitize(value) == "failed for ([email]),")
    #expect(ZenLogRedaction.containsSensitiveValue(value))
}

@Test func loggingPrivacyPolicyAcceptsSafeMultilineCall() {
    let source = #"""
    let unrelated = true
    ZenLog.auth.error(
        "token refresh failed for \(account.email, privacy: .private(mask: .hash)): \(String(describing: type(of: error)), privacy: .public)"
    )
    """#

    let calls = zenLogCalls(in: source)
    #expect(calls.count == 1)
    #expect(logInterpolations(in: calls[0]).count == 2)
    #expect(privacyViolations(in: calls[0]).isEmpty)
}

@Test func loggingPrivacyPolicyRejectsUnmaskedEmailBesideHashedEmail() {
    let source = #"""
    ZenLog.auth.error(
        "refresh failed for \(account.email, privacy: .private(mask: .hash)); fallback \(fallback.email)"
    )
    """#

    let calls = zenLogCalls(in: source)
    #expect(calls.count == 1)
    #expect(privacyViolations(in: calls[0]) == ["email"])
}

@Test func loggingPrivacyPolicyRejectsEveryForbiddenValueSpelling() {
    let cases: [(label: String, expression: String)] = [
        ("localizedDescription", "error.localizedDescription"),
        ("html/body", "html"),
        ("html/body", "message.bodyHTML"),
        ("html/body", "message.bodyText"),
        ("html/body", "body"),
        ("filename", "filename"),
        ("filename", "filenames"),
        ("filesystem path", "url.path"),
        ("filesystem path", "filePath"),
        ("callback URL", "callbackURL"),
        ("license key", "licenseKey"),
        ("license key", "key"),
        ("thread ID", "threadID"),
        ("thread ID", "thread.id"),
        ("message ID", "messageID"),
        ("message ID", "message.id"),
        ("attachment ID", "attachmentID"),
        ("attachment ID", "attachment.id"),
        ("content ID", "contentID"),
        ("content ID", "cid"),
        ("domain", "domain"),
        ("domain", "candidate.domain"),
        ("subject", "subject"),
        ("token", "token"),
        ("token", "tokens"),
        ("address", "address"),
        ("address", "addresses"),
    ]

    for item in cases {
        let source = #"ZenLog.render.error("unsafe \("# + item.expression + #")")"#
        let calls = zenLogCalls(in: source)
        #expect(calls.count == 1, "Expected one complete call for \(item.expression)")
        #expect(
            privacyViolations(in: calls[0]).contains(item.label),
            "Expected \(item.expression) to violate \(item.label) policy"
        )
    }
}

@Test func productionFallbacksUseStructuredLoggingWithoutPrintCalls() throws {
    let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let sourcesRoot = packageRoot.appendingPathComponent("Sources/ZenMailNative")
    let swiftFiles = FileManager.default.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil)?
        .compactMap { $0 as? URL }
        .filter { $0.pathExtension == "swift" } ?? []

    for file in swiftFiles {
        let contents = try String(contentsOf: file, encoding: .utf8)
        let hasPrintCall = contents.range(of: #"\bprint\s*\("#, options: .regularExpression) != nil
        #expect(!hasPrintCall, "Production source must use ZenLog instead of print in \(file.lastPathComponent)")

        for call in zenLogCalls(in: contents) {
            let violations = privacyViolations(in: call)
            #expect(
                violations.isEmpty,
                "ZenLog call violates \(violations.joined(separator: ", ")) policy in \(file.lastPathComponent)"
            )
        }
    }

    let loggingPolicyByRelativePath: [String: (category: String, eventFragments: [String])] = [
        "Engine/Actions/NativeActionQueue.swift": ("sync", [
            "action queue drain failed:",
        ]),
        "Engine/Sync/NativeSyncScheduler.swift": ("sync", [
            "initial sync pass failed:",
            "account sync failed for",
            "scheduled sync pass failed:",
        ]),
        "Engine/Sync/NativeMailSyncEngine.swift": ("sync", [
            "incremental sync unavailable; starting full sync",
        ]),
        "Engine/Send/NativeSendService.swift": ("send", [
            "sent thread refresh failed:",
            "synced draft update failed; sending composed content directly:",
        ]),
        "Services/NativeZenMailEngine.swift": ("sync", [
            "expired snooze sweep failed for",
            "identity refresh failed; using cached identities:",
            "draft sync failed; keeping local draft:",
            "attachment repair started status=",
            "attachment repair selection failed type=",
            "attachment repair raw fetch failed type=",
            "attachment repair retry failed type=",
            "attachment repair persistence failed type=",
            "attachment repair completed",
        ]),
        "Services/GmailService.swift": ("auth", [
            "token refresh failed for",
        ]),
        "Services/DomainAvatarService.swift": ("render", [
            "domain avatar fetch failed; using fallback",
        ]),
        "Engine/Mail/MailHTMLSanitizer.swift": ("render", [
            "mail sanitization failed; returning safe fallback",
        ]),
        "Engine/Mail/Rendering/MailCIDImageRewriter.swift": ("render", [
            "inline image rewrite failed; returning original body",
        ]),
        "State/AuthState.swift": ("auth", [
            "startup account read failed:",
            "startup active account read failed:",
            "startup engine start failed:",
        ]),
    ]

    let expectedEventFragments = loggingPolicyByRelativePath.values.flatMap(\.eventFragments)
    #expect(expectedEventFragments.count == 25)
    #expect(Set(expectedEventFragments).count == 25)

    for (relativePath, policy) in loggingPolicyByRelativePath {
        let file = sourcesRoot.appendingPathComponent(relativePath)
        let contents = try String(contentsOf: file, encoding: .utf8)
        let calls = zenLogCalls(in: contents).filter { $0.contains("ZenLog.\(policy.category).") }
        for eventFragment in policy.eventFragments {
            #expect(
                calls.contains(where: { $0.contains(eventFragment) }),
                "\(relativePath) must log operational fallback event: \(eventFragment)"
            )
        }
    }
}

@Test func attachmentRepairLoggingNeedsNoProductionReporterAndCancellationPrecedesSelection() throws {
    let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let file = packageRoot.appendingPathComponent("Sources/ZenMailNative/Services/NativeZenMailEngine.swift")
    let source = try String(contentsOf: file, encoding: .utf8)

    #expect(!source.contains("AttachmentRepairEvent"))
    #expect(!source.contains("attachmentRepairReporter"))

    let rawFetch = try #require(source.range(of: "rawMessage = try await service.fetchRawMessage"))
    let parser = try #require(source.range(of: "GmailMessageParser().parse", range: rawFetch.upperBound..<source.endIndex))
    let cancellation = source.range(of: "try Task.checkCancellation()", range: rawFetch.upperBound..<parser.lowerBound)
    #expect(cancellation != nil, "Cancellation must win immediately after a noncooperative raw fetch returns")

    #expect(source.components(separatedBy: "catch let error as CancellationError").count - 1 >= 3)
}

private func zenLogCalls(in source: String) -> [String] {
    let headerPattern = #"ZenLog\.(?:auth|render|send|sync)\.[A-Za-z]+\s*\("#
    var calls: [String] = []
    var cursor = source.startIndex

    while cursor < source.endIndex,
          let header = source.range(
              of: headerPattern,
              options: .regularExpression,
              range: cursor..<source.endIndex
          ) {
        var index = header.upperBound
        var depth = 1
        var isInsideString = false
        var isEscaped = false

        while index < source.endIndex, depth > 0 {
            let character = source[index]
            if isInsideString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    isInsideString = false
                }
            } else if character == "\"" {
                isInsideString = true
            } else if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
            }
            source.formIndex(after: &index)
        }

        guard depth == 0 else { break }
        calls.append(String(source[header.lowerBound..<index]))
        cursor = index
    }

    return calls
}

private func privacyViolations(in call: String) -> [String] {
    let forbiddenPolicies: [(label: String, patterns: [String])] = [
        ("localizedDescription", [#"\blocalizedDescription\b"#]),
        ("html/body", [#"\bhtml\b"#, #"\bbodyHTML\b"#, #"\bbodyText\b"#, #"\bbody\b"#]),
        ("filename", [#"\bfilename\b"#, #"\bfilenames\b"#]),
        ("filesystem path", [#"\bpath\b"#, #"\bfilePath\b"#]),
        ("callback URL", [#"\bcallbackURL\b"#]),
        ("license key", [#"\blicenseKey\b"#, #"\bkey\b"#]),
        ("thread ID", [#"\bthreadID\b"#, #"\bthread\s*\.\s*id\b"#]),
        ("message ID", [#"\bmessageID\b"#, #"\bmessage\s*\.\s*id\b"#]),
        ("attachment ID", [#"\battachmentID\b"#, #"\battachment\s*\.\s*id\b"#]),
        ("content ID", [#"\bcontentID\b"#, #"\bcid\b"#]),
        ("domain", [#"\bdomain\b"#, #"\bcandidate\s*\.\s*domain\b"#]),
        ("subject", [#"\bsubject\b"#]),
        ("token", [#"\btoken\b"#, #"\btokens\b"#]),
        ("address", [#"\baddress\b"#, #"\baddresses\b"#]),
    ]
    var violations: [String] = []

    for interpolation in logInterpolations(in: call) {
        for policy in forbiddenPolicies where policy.patterns.contains(where: {
            interpolation.range(of: "(?i)\($0)", options: .regularExpression) != nil
        }) {
            if !violations.contains(policy.label) {
                violations.append(policy.label)
            }
        }
        if interpolation.range(of: "(?i)email", options: .regularExpression) != nil,
           !interpolation.contains("privacy: .private(mask: .hash)") {
            violations.append("email")
        }
    }

    return violations
}

private func logInterpolations(in call: String) -> [String] {
    var interpolations: [String] = []
    var cursor = call.startIndex

    while let start = call[cursor...].range(of: #"\("#) {
        var index = start.upperBound
        var depth = 1
        while index < call.endIndex, depth > 0 {
            if call[index] == "(" {
                depth += 1
            } else if call[index] == ")" {
                depth -= 1
            }
            call.formIndex(after: &index)
        }
        guard depth == 0 else { break }
        interpolations.append(String(call[start.upperBound..<call.index(before: index)]))
        cursor = index
    }

    return interpolations
}
