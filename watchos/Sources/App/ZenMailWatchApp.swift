import SwiftUI
import ZenMailCore

@main
struct ZenMailWatchApp: App {
    @State private var model = WatchAppModel()

    var body: some Scene {
        WindowGroup {
            Group {
                if let mailbox = model.mailbox {
                    UrgentInboxView(mailbox: mailbox)
                } else {
                    ContentUnavailableView(
                        "Open ZenMail",
                        systemImage: "iphone",
                        description: Text(
                            "Your urgent inbox arrives from your iPhone."
                        )
                    )
                }
            }
            .tint(WatchDesign.neutralTint)
            .task {
                await model.listen()
            }
        }
    }
}
