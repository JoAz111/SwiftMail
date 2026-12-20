import AuthenticationServices
import Observation
import UIKit
import ZenMailCore

@MainActor
@Observable
final class MobileAppModel {
    enum Phase: Equatable {
        case preview
        case starting
        case signedOut
        case signingIn
        case ready(account: String)
        case configurationRequired(String)
        case failed(String)
    }

    private(set) var mailbox: MailboxStore?
    private(set) var phase: Phase

    @ObservationIgnored
    private let tokenStore = KeychainGoogleOAuthTokenStore()

    @ObservationIgnored
    private var configuration: GoogleOAuthConfiguration?

    @ObservationIgnored
    private var oauthCoordinator: GoogleOAuthCoordinator?

    init() {
        #if DEBUG
        if !ProcessInfo.processInfo.arguments.contains("-ZenMailLiveGmail") {
            mailbox = MailboxStore()
            phase = .preview
            return
        }
        #endif

        mailbox = nil
        phase = .starting
    }

    func start() async {
        guard mailbox == nil, phase == .starting else {
            return
        }

        do {
            let configuration = try GoogleOAuthConfiguration.live()
            self.configuration = configuration

            if let account = try await tokenStore.accounts().first {
                await connect(account: account, configuration: configuration)
            } else {
                phase = .signedOut
            }
        } catch let error as GoogleOAuthConfigurationError {
            phase = .configurationRequired(
                error.localizedDescription
            )
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func signIn() async {
        guard phase != .signingIn else {
            return
        }

        do {
            let configuration = try configuration
                ?? GoogleOAuthConfiguration.live()
            self.configuration = configuration
            phase = .signingIn

            let coordinator = GoogleOAuthCoordinator(
                configuration: configuration,
                tokenStore: tokenStore,
                presentationAnchor: Self.presentationAnchor
            )
            oauthCoordinator = coordinator
            defer { oauthCoordinator = nil }

            let account = try await coordinator.signIn()
            await connect(
                account: account.email,
                configuration: configuration
            )
        } catch let error as GoogleOAuthConfigurationError {
            phase = .configurationRequired(
                error.localizedDescription
            )
        } catch let error as GoogleOAuthError where error == .signInCanceled {
            phase = .signedOut
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func connect(
        account: String,
        configuration: GoogleOAuthConfiguration
    ) async {
        let normalizedAccount = account
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let client = GmailRESTClient(
            account: normalizedAccount,
            configuration: configuration,
            tokenStore: tokenStore
        )
        let remoteService = GmailMailboxService(
            accountEmail: normalizedAccount,
            client: client
        )
        let accountID = MailAccountID(normalizedAccount)
        let cache = MobileMailboxSnapshotCache()
        let service = CachingMailboxService(
            remote: remoteService,
            cache: cache
        )
        let initialSnapshot = await cache.load(accountID: accountID)
            ?? MailboxSnapshot(
            accountID: MailAccountID(normalizedAccount),
            inboxThreads: []
        )
        let mailbox = MailboxStore(
            service: service,
            initialSnapshot: initialSnapshot
        )

        self.mailbox = mailbox
        phase = .ready(account: normalizedAccount)
        await mailbox.refresh()
    }

    private static func presentationAnchor() -> ASPresentationAnchor? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }
}
