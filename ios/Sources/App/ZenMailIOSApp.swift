import SwiftUI
import ZenMailCore

@main
struct ZenMailIOSApp: App {
    @State private var model = MobileAppModel()
    @State private var intentRouter = AppIntentRouter.shared
    @State private var watchBridge = PhoneWatchBridge()

    var body: some Scene {
        WindowGroup {
            Group {
                if let mailbox = model.mailbox {
                    ZenMailRootView(
                        mailbox: mailbox,
                        intentRouter: intentRouter
                    )
                    .onChange(of: mailbox.hasRefreshed || mailbox.accountID == .preview, initial: true) { _, ready in
                        if ready { watchBridge.connect(to: mailbox) }
                    }
                    .task {
                        watchBridge.publish(mailbox)

                        while !Task.isCancelled {
                            do {
                                try await Task.sleep(for: .seconds(90))
                            } catch {
                                return
                            }
                            await mailbox.refresh()
                        }
                    }
                    .onChange(of: mailbox.inboxThreads) {
                        watchBridge.publish(mailbox)
                    }
                    .onChange(of: mailbox.inboxCount) {
                        watchBridge.publish(mailbox)
                    }
                    .onChange(of: mailbox.sentReplyThreadIDs) {
                        watchBridge.publish(mailbox)
                    }
                } else {
                    AccountConnectionView(model: model)
                }
            }
            .tint(ZenMobilePalette.interactiveInk)
            .task {
                await model.start()

                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains(
                    "-ZenMailPreviewSiriReply"
                ) {
                    intentRouter.route(
                        to: .draftReply(
                            .init(
                                recipient: "Priya Shah",
                                message: "Publish at 2 PM. The release notes look good."
                            )
                        )
                    )
                }
                #endif
            }
        }
    }
}
