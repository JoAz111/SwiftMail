// SPDX-License-Identifier: MIT
//
// This file bridges planned new-mail events to UserNotifications. Notification eligibility
// and copy remain in `NotificationPlanner`; this boundary performs authorization and delivery.

import Intents
import UserNotifications

/// Thin UserNotifications adapter. Policy, payload validation, and mailbox
/// mutations live in pure/tested collaborators rather than delegate callbacks.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    typealias NewMailMetadataProvider = @MainActor @Sendable (
        Account.ID,
        MailThread.ID
    ) async -> NewMailNotificationMetadata?

    static let newMailCategoryID = "NEW_MAIL"
    static let archiveActionID = "ARCHIVE"
    static let markReadActionID = "MARK_READ"
    static let sendMessageIntentIdentifier = "INSendMessageIntent"

    private let executor: any MailOperationExecuting
    private var router: NotificationResponseRouter?
    private var knownAccountIDs: (@MainActor @Sendable () -> Set<Account.ID>)?
    private var preference: (@MainActor @Sendable (Account.ID) -> (enabled: Bool, sound: Bool))?
    private var newMailMetadata: NewMailMetadataProvider?
    private var started = false

    init(executor: any MailOperationExecuting) {
        self.executor = executor
        super.init()
    }

    func configureResponses(
        knownAccountIDs: @escaping @MainActor @Sendable () -> Set<Account.ID>,
        preference: @escaping @MainActor @Sendable (Account.ID) -> (enabled: Bool, sound: Bool),
        newMailMetadata: @escaping NewMailMetadataProvider,
        openThread: @escaping NotificationResponseRouter.OpenThread
    ) {
        self.knownAccountIDs = knownAccountIDs
        self.preference = preference
        self.newMailMetadata = newMailMetadata
        router = NotificationResponseRouter(executor: executor, openThread: openThread)
    }

    /// Registers the delegate before categories or notification work, as
    /// required by `UNUserNotificationCenter`'s documented lifecycle.
    func start() {
        guard !started, Bundle.main.bundleIdentifier != nil else { return }
        started = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let actions = [
            UNNotificationAction(identifier: Self.archiveActionID, title: "Archive"),
            UNNotificationAction(identifier: Self.markReadActionID, title: "Mark Read"),
        ]
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.newMailCategoryID,
                actions: actions,
                intentIdentifiers: [Self.sendMessageIntentIdentifier],
                options: []
            ),
        ])
    }

    /// Called from the onboarding/returning-user startup flow (after the
    /// inbox is interactive), never lazily from new-mail delivery.
    func primeAuthorization() async -> Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }
        start()
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await Self.resolveAuthorization(
                status: { await center.notificationSettings().authorizationStatus },
                request: { try await center.requestAuthorization(options: [.alert, .badge, .sound]) }
            )
            if !granted {
                ZenLog.sync.error("notification authorization denied")
            }
            return granted
        } catch {
            ZenLog.sync.error(
                "notification authorization request failed: \(String(describing: type(of: error)), privacy: .public)"
            )
            return false
        }
    }

    /// Only an undetermined status can show the system prompt. A recorded
    /// answer is read from the local settings instead of round-tripping
    /// `requestAuthorization` on every launch.
    static func resolveAuthorization(
        status: () async -> UNAuthorizationStatus,
        request: () async throws -> Bool
    ) async throws -> Bool {
        switch await status() {
        case .authorized, .provisional:
            return true
        case .denied:
            return false
        case .notDetermined:
            return try await request()
        @unknown default:
            return try await request()
        }
    }

    /// Acknowledge intentional suppression as well as accepted requests.
    @discardableResult
    func handle(_ event: EngineEvent) async -> Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }
        let accountPreference = event.accountID.map {
            preference?($0) ?? (enabled: true, sound: true)
        } ?? (enabled: true, sound: true)
        guard accountPreference.enabled else { return true }

        let metadata: NewMailNotificationMetadata?
        if event.kind == .newMail,
           let accountID = event.accountID,
           let threadID = event.threadID {
            metadata = await newMailMetadata?(accountID, threadID)
        } else {
            metadata = nil
        }
        guard let plan = NotificationPlanner.plan(for: event, newMail: metadata) else { return true }

        let content = UNMutableNotificationContent()
        content.title = plan.title
        content.body = plan.body
        content.sound = accountPreference.sound ? .default : nil

        let requestID = UUID()
        var notificationRequestIdentifier = requestID.uuidString
        var contentForDelivery: UNNotificationContent = content
        if event.kind == .newMail,
           let accountID = event.accountID,
           let threadID = event.threadID {
            let conversationIdentifier = Self.conversationIdentifier(
                accountID: accountID,
                threadID: threadID
            )
            notificationRequestIdentifier = Self.newMailRequestIdentifier(
                accountID: accountID,
                threadID: threadID
            )
            content.categoryIdentifier = Self.newMailCategoryID
            content.threadIdentifier = conversationIdentifier
            content.targetContentIdentifier = conversationIdentifier
            content.userInfo = NotificationPayload(
                accountID: accountID,
                threadID: threadID,
                requestID: requestID
            ).userInfo
            if let metadata {
                contentForDelivery = await communicationContent(
                    from: content,
                    metadata: metadata,
                    conversationIdentifier: conversationIdentifier,
                    interactionIdentifier: requestID.uuidString
                )
            }
        }

        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(
                identifier: notificationRequestIdentifier,
                content: contentForDelivery,
                trigger: nil
            ))
            return true
        } catch let error as UNError where error.code == .notificationsNotAllowed {
            return true
        } catch {
            ZenLog.sync.error(
                "local notification delivery failed: \(String(describing: type(of: error)), privacy: .public)"
            )
            return false
        }
    }

    static func conversationIdentifier(
        accountID: Account.ID,
        threadID: MailThread.ID
    ) -> String {
        "zenmail:\(accountID):\(threadID)"
    }

    static func newMailRequestIdentifier(
        accountID: Account.ID,
        threadID: MailThread.ID
    ) -> String {
        "new-mail:\(conversationIdentifier(accountID: accountID, threadID: threadID))"
    }

    static func communicationIntent(
        metadata: NewMailNotificationMetadata,
        conversationIdentifier: String
    ) -> INSendMessageIntent? {
        guard let senderEmail = metadata.normalizedSenderEmail else { return nil }
        let sender = INPerson(
            personHandle: INPersonHandle(value: senderEmail, type: .emailAddress),
            nameComponents: nil,
            displayName: metadata.displayName,
            image: metadata.avatarData.map(INImage.init(imageData:)),
            contactIdentifier: nil,
            customIdentifier: senderEmail,
            isMe: false,
            suggestionType: .none
        )
        return INSendMessageIntent(
            recipients: nil,
            outgoingMessageType: .outgoingMessageText,
            content: metadata.subjectLine,
            speakableGroupName: nil,
            conversationIdentifier: conversationIdentifier,
            serviceName: "SwiftMail",
            sender: sender,
            attachments: nil
        )
    }

    private func communicationContent(
        from content: UNMutableNotificationContent,
        metadata: NewMailNotificationMetadata,
        conversationIdentifier: String,
        interactionIdentifier: String
    ) async -> UNNotificationContent {
        guard let intent = Self.communicationIntent(
            metadata: metadata,
            conversationIdentifier: conversationIdentifier
        ) else {
            return content
        }
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.identifier = interactionIdentifier
        interaction.groupIdentifier = conversationIdentifier
        do {
            try await interaction.donate()
        } catch {
            ZenLog.sync.error(
                "communication notification donation failed; using plain notification: \(String(describing: type(of: error)), privacy: .public)"
            )
            return content
        }
        do {
            // Apple requires the enriched result to be passed directly to the
            // notification center without further mutation.
            return try content.updating(from: intent)
        } catch {
            ZenLog.sync.error(
                "communication notification enrichment failed; using plain notification: \(String(describing: type(of: error)), privacy: .public)"
            )
            return content
        }
    }

    nonisolated static func presentationOptions(
        for content: UNNotificationContent
    ) -> UNNotificationPresentationOptions {
        var options: UNNotificationPresentationOptions = [.banner, .list]
        if content.sound != nil {
            options.insert(.sound)
        }
        return options
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (
            UNNotificationPresentationOptions
        ) -> Void
    ) {
        completionHandler(Self.presentationOptions(for: notification.request.content))
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let action: NotificationResponseAction
        switch response.actionIdentifier {
        case UNNotificationDefaultActionIdentifier: action = .open
        case UNNotificationDismissActionIdentifier: action = .dismiss
        case Self.archiveActionID: action = .archive
        case Self.markReadActionID: action = .markRead
        default: action = .unknown
        }
        let userInfo = response.notification.request.content.userInfo
        Task { @MainActor [weak self] in
            defer { completionHandler() }
            guard let self,
                  let knownAccountIDs = self.knownAccountIDs?(),
                  let router = self.router else { return }
            _ = await router.handle(
                action,
                userInfo: userInfo,
                knownAccountIDs: knownAccountIDs
            )
        }
    }
}
