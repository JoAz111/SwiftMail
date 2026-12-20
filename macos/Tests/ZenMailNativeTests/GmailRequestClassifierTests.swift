// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Gmail Request Classifier Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Test func classifiesSuccessfulResponses() {
    let response = GmailHTTPResponse(statusCode: 200, headers: [:], body: Data())

    #expect(GmailRequestClassifier.classify(response) == .success)
}

@Test func classifiesAuthFailuresFromUnauthorizedResponses() {
    let response = GmailHTTPResponse(
        statusCode: 401,
        headers: [:],
        body: Data(#"{"error":"invalid_token","error_description":"Invalid Credentials"}"#.utf8)
    )

    #expect(GmailRequestClassifier.classify(response) == .authFailed)
}

@Test func doesNotClassifyHTMLForbiddenPageWithIncidentalAuthPhraseAsAuthFailure() {
    let response = GmailHTTPResponse(
        statusCode: 403,
        headers: ["Content-Type": "text/html"],
        body: Data(#"<html><body>Login required for the admin console. Unauthorized visitors should contact support.</body></html>"#.utf8)
    )

    #expect(GmailRequestClassifier.classify(response) == .permanentFailure)
}

@Test func classifiesClockMismatchFromClockSkewSignals() {
    let response = GmailHTTPResponse(
        statusCode: 403,
        headers: ["Date": "Mon, 06 Jul 2026 12:00:00 GMT"],
        body: Data(#"{"error":"invalid_grant","error_description":"Token used too early, clock skew detected"}"#.utf8)
    )

    #expect(GmailRequestClassifier.classify(response) == .clockMismatch)
}

@Test func doesNotTreatGenericInvalidGrantAsClockMismatch() {
    let response = GmailHTTPResponse(
        statusCode: 401,
        headers: [:],
        body: Data(#"{"error":"invalid_grant","error_description":"Bad Request"}"#.utf8)
    )

    #expect(GmailRequestClassifier.classify(response) == .authFailed)
}

@Test func doesNotTreatGenericInvalidJWTAsClockMismatch() {
    let response = GmailHTTPResponse(
        statusCode: 401,
        headers: [:],
        body: Data(#"{"error":"invalid_token","error_description":"invalid jwt"}"#.utf8)
    )

    #expect(GmailRequestClassifier.classify(response) == .authFailed)
}

@Test func classifiesClockMismatchFromAuthenticateHeaderSignal() {
    let response = GmailHTTPResponse(
        statusCode: 401,
        headers: ["WWW-Authenticate": #"Bearer error="invalid_token", error_description="Token used too early""#],
        body: Data()
    )

    #expect(GmailRequestClassifier.classify(response) == .clockMismatch)
}

@Test func classifiesRateLimitsWithRetryAfterSeconds() throws {
    let now = try #require(ISO8601DateFormatter().date(from: "2026-07-06T12:00:00Z"))
    let response = GmailHTTPResponse(
        statusCode: 429,
        headers: ["Retry-After": "120"],
        body: Data()
    )

    #expect(GmailRequestClassifier.classify(response, now: now) == .retryAfter(now.addingTimeInterval(120)))
}

@Test func classifiesServerFailuresWithRetryAfterHTTPDate() throws {
    let response = GmailHTTPResponse(
        statusCode: 503,
        headers: ["Retry-After": "Mon, 06 Jul 2026 12:05:00 GMT"],
        body: Data()
    )
    let expected = try #require(GmailRequestClassifier.httpDateFormatter.date(from: "Mon, 06 Jul 2026 12:05:00 GMT"))

    #expect(GmailRequestClassifier.classify(response) == .retryAfter(expected))
}

@Test func classifiesOtherClientFailuresAsPermanent() {
    let response = GmailHTTPResponse(
        statusCode: 404,
        headers: [:],
        body: Data(#"{"error":"notFound"}"#.utf8)
    )

    #expect(GmailRequestClassifier.classify(response) == .permanentFailure)
}

@Test func redactsBearerTokensAndBodiesInDiagnosticSummary() {
    let rawBody = #"{"error":"invalid_token","access_token":"Bearer secret-token","details":"very sensitive raw body"}"#
    let response = GmailHTTPResponse(
        statusCode: 401,
        headers: [
            "Authorization": "Bearer secret-token",
            "Content-Type": "application/json",
        ],
        body: Data(rawBody.utf8)
    )

    let summary = GmailRequestClassifier.sanitizedSummary(for: response)

    #expect(summary.contains("401"))
    #expect(summary.contains("Content-Type"))
    #expect(!summary.localizedCaseInsensitiveContains("secret-token"))
    #expect(!summary.localizedCaseInsensitiveContains("very sensitive raw body"))
    #expect(!summary.localizedCaseInsensitiveContains(rawBody))
}

@Test func redactsBearerTokensInNonSensitiveHeaders() {
    let response = GmailHTTPResponse(
        statusCode: 400,
        headers: [
            "X-Debug-Auth": "Bearer secret-token",
            "Content-Type": "application/json",
        ],
        body: Data()
    )

    let summary = GmailRequestClassifier.sanitizedSummary(for: response)

    #expect(summary.contains("X-Debug-Auth"))
    #expect(!summary.localizedCaseInsensitiveContains("secret-token"))
    #expect(!summary.localizedCaseInsensitiveContains("Bearer secret-token"))
}

@Test func redactsTokenDenseValuesInNonSensitiveHeaders() {
    let token = "access_token=ya29." + String(repeating: "test1234", count: 6)
    let response = GmailHTTPResponse(
        statusCode: 400,
        headers: [
            "X-Debug-Token": token,
            "X-Raw-Token": String(repeating: "0123456789abcdef", count: 4),
        ],
        body: Data()
    )

    let summary = GmailRequestClassifier.sanitizedSummary(for: response)

    #expect(summary.contains("X-Debug-Token=[token]"))
    #expect(summary.contains("X-Raw-Token=[token]"))
    #expect(!summary.localizedCaseInsensitiveContains("ya29"))
    #expect(!summary.localizedCaseInsensitiveContains("0123456789abcdef"))
}
