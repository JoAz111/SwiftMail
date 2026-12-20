// SPDX-License-Identifier: MIT

#if SwiftMailUpdates
import Sparkle
import SwiftUI

/// One updater per app, started after the first mailbox read. Local builds
/// omit the entire feature so an update can't overwrite a personal build.
@MainActor
final class SwiftMailUpdater: ObservableObject {
    @Published private(set) var canCheck = false
    @Published private(set) var automatic = false
    private var controller: SPUStandardUpdaterController?

    func start() {
        guard controller == nil else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
        )
        self.controller = controller
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automatic)
    }

    func check() {
        controller?.checkForUpdates(nil)
    }

    func setAutomatic(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }
}

struct UpdateCommands: Commands {
    @ObservedObject var updates: SwiftMailUpdater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…", action: updates.check)
                .disabled(!updates.canCheck)
            Toggle("Automatically Check for Updates", isOn: Binding(
                get: { updates.automatic }, set: updates.setAutomatic
            ))
        }
    }
}
#endif
