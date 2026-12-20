// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Gmail Settings Service Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite(.serialized)
struct GmailSettingsServiceTests {
    @Test func vacationSettingsUsesSettingsVacationEndpoint() async throws {
        let harness = try GmailSettingsHarness(
            tokenTag: "vacation-get",
            fixtures: [
                "vacation-get": #"{"enableAutoReply":true,"responseSubject":"Away","responseBodyHtml":"<p>Back soon</p>","restrictToContacts":true,"restrictToDomain":false,"startTime":1893456000000,"endTime":1893542400000}"#
            ]
        ) { request in
            try RequestMatch(request: request, method: "GET", path: "/gmail/v1/users/me/settings/vacation").validate()
            return "vacation-get"
        }

        let settings = try await harness.service.fetchVacationSettings()

        #expect(settings.enabled)
        #expect(settings.subject == "Away")
        #expect(settings.bodyHTML == "<p>Back soon</p>")
        #expect(settings.contactsOnly)
        #expect(settings.domainOnly == false)
        #expect(settings.startDate == Date(timeIntervalSince1970: 1_893_456_000))
        #expect(settings.endDate == Date(timeIntervalSince1970: 1_893_542_400))
    }

    @Test func updateVacationSettingsPutsGmailShape() async throws {
        let harness = try GmailSettingsHarness(tokenTag: "vacation-put", fixtures: ["vacation-put": "{}"]) { request in
            try RequestMatch(request: request, method: "PUT", path: "/gmail/v1/users/me/settings/vacation").validate()
            let body = try #require(request.body)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["enableAutoReply"] as? Bool == true)
            #expect(json["responseSubject"] as? String == "Away")
            #expect(json["responseBodyHtml"] as? String == "<p>Back soon</p>")
            #expect(json["restrictToContacts"] as? Bool == false)
            #expect(json["restrictToDomain"] as? Bool == true)
            #expect(json["startTime"] as? Int == 1_893_456_000_000)
            #expect(json["endTime"] as? Int == 1_893_542_400_000)
            return "vacation-put"
        }
        let settings = VacationSettings(
            enabled: true,
            subject: "Away",
            bodyHTML: "<p>Back soon</p>",
            contactsOnly: false,
            domainOnly: true,
            startDate: Date(timeIntervalSince1970: 1_893_456_000),
            endDate: Date(timeIntervalSince1970: 1_893_542_400)
        )

        try await harness.service.updateVacationSettings(settings)
    }

    @Test func sendAsIdentitiesUseSettingsSendAsEndpoint() async throws {
        let harness = try GmailSettingsHarness(
            tokenTag: "sendas-get",
            fixtures: [
                "sendas-get": #"{"sendAs":[{"sendAsEmail":"person@example.com","displayName":"Person","signature":"<p>Best</p>","isPrimary":true},{"sendAsEmail":"alias@example.com","signature":"","isPrimary":false}]}"#
            ]
        ) { request in
            try RequestMatch(request: request, method: "GET", path: "/gmail/v1/users/me/settings/sendAs").validate()
            return "sendas-get"
        }

        let identities = try await harness.service.fetchSendAsIdentities()

        #expect(identities == [
            SendAsIdentity(email: "person@example.com", displayName: "Person", signatureHTML: "<p>Best</p>", isPrimary: true),
            SendAsIdentity(email: "alias@example.com", displayName: nil, signatureHTML: "", isPrimary: false),
        ])
    }

    @Test func sendAsIdentitiesExcludeAliasesAwaitingVerification() async throws {
        let harness = try GmailSettingsHarness(
            tokenTag: "sendas-verification",
            fixtures: [
                "sendas-verification": #"{"sendAs":[{"sendAsEmail":"person@example.com","isPrimary":true},{"sendAsEmail":"ready@example.com","verificationStatus":"accepted","isPrimary":false},{"sendAsEmail":"pending@example.com","verificationStatus":"pending","isPrimary":false}]}"#
            ]
        ) { request in
            try RequestMatch(request: request, method: "GET", path: "/gmail/v1/users/me/settings/sendAs").validate()
            return "sendas-verification"
        }

        let identities = try await harness.service.fetchSendAsIdentities()

        #expect(identities.map(\.email) == ["person@example.com", "ready@example.com"])
    }

    @Test func updateSignaturePercentEncodesSendAsEmailPathSegment() async throws {
        let harness = try GmailSettingsHarness(
            tokenTag: "signature-patch",
            fixtures: [
                "signature-patch": #"{"sendAsEmail":"alias+work@example.com","displayName":"Alias","signature":"<p>New</p>","isPrimary":false}"#
            ]
        ) { request in
            #expect(request.method == "PATCH")
            #expect(request.url.absoluteString == "https://gmail.googleapis.com/gmail/v1/users/me/settings/sendAs/alias%2Bwork%40example.com")
            let body = try #require(request.body)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["signature"] as? String == "<p>New</p>")
            return "signature-patch"
        }

        let identity = try await harness.service.updateSignature(email: "alias+work@example.com", signatureHTML: "<p>New</p>")

        #expect(identity.email == "alias+work@example.com")
        #expect(identity.signatureHTML == "<p>New</p>")
    }

    @Test func fetchAttachmentDecodesGmailBase64URLData() async throws {
        let harness = try GmailSettingsHarness(
            tokenTag: "attachment-get",
            fixtures: ["attachment-get": #"{"data":"aGVsbG8td29ybGQ"}"#]
        ) { request in
            try RequestMatch(
                request: request,
                method: "GET",
                path: "/gmail/v1/users/me/messages/msg-1/attachments/att-1"
            ).validate()
            return "attachment-get"
        }

        let data = try await harness.service.fetchAttachment(messageID: "msg-1", attachmentID: "att-1")

        #expect(data == Data("hello-world".utf8))
    }
}

private struct GmailSettingsHarness {
    let service: GmailService
    private let tokenStore: OAuthTokenStore
    private let fixturesDirectory: URL
    private let email = "person@example.com"

    init(
        tokenTag: String,
        fixtures: [String: String],
        fixtureName: @escaping @Sendable (GmailHTTPRequest) throws -> String
    ) throws {
        tokenStore = makeTokenStore(tokenTag)
        try tokenStore.store(
            OAuthTokenPair(accessToken: "access-secret-\(tokenTag)", refreshToken: "refresh-secret-\(tokenTag)"),
            email: email
        )
        fixturesDirectory = try makeTemporaryDirectory()
        for (name, body) in fixtures {
            try writeFixture(named: name, body: body, into: fixturesDirectory)
        }
        service = GmailService(
            account: Account(id: "acct-1", email: email, displayName: "Person", avatarColor: "#505058"),
            tokenStore: tokenStore,
            transport: ReplayGmailHTTPTransport(fixturesDirectory: fixturesDirectory, allowReplays: true, fixtureName: fixtureName)
        )
    }
}

private struct RequestMatch {
    let request: GmailHTTPRequest
    let method: String
    let path: String

    func validate() throws {
        #expect(request.method == method)
        #expect(request.url.path == path)
        #expect(request.headers["Authorization"]?.hasPrefix("Bearer ") == true)
    }
}

private func writeFixture(named name: String, body: String, into directory: URL) throws {
    let fixture = """
    {
      "statusCode": 200,
      "headers": {"Content-Type":"application/json"},
      "bodyBase64": "\(Data(body.utf8).base64EncodedString())"
    }
    """
    try fixture.write(to: directory.appending(path: "\(name).json"), atomically: true, encoding: .utf8)
}

private func makeTemporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

private func makeTokenStore(_ tag: String) -> OAuthTokenStore {
    let run = UUID().uuidString.prefix(8)
    return OAuthTokenStore(
        accessService: "zenmail-gmail-settings-access-\(tag)-\(run)",
        refreshService: "zenmail-gmail-settings-refresh-\(tag)-\(run)"
    )
}
