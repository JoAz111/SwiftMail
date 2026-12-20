import AppIntents

enum ZenMailSectionIntentValue: String, AppEnum {
    case inbox
    case later
    case zen
    case brief
    case compose
    case search

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "ZenMail section"

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .inbox: "Inbox",
        .later: "Later",
        .zen: "Zen Mode",
        .brief: "Priority Brief",
        .compose: "Compose",
        .search: "Search",
    ]
}

struct OpenZenMailSectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Open ZenMail"
    static let description = IntentDescription("Open a section of ZenMail.")
    static let openAppWhenRun = true

    @Parameter(title: "Section")
    var section: ZenMailSectionIntentValue

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$section) in ZenMail")
    }

    func perform() async throws -> some IntentResult {
        await AppIntentRouter.shared.route(to: .section(section.rawValue))
        return .result()
    }
}

struct PrepareZenMailReplyIntent: AppIntent {
    static let title: LocalizedStringResource = "Prepare an email reply"
    static let description = IntentDescription(
        "Prepare a reply in ZenMail and open a confirmation before anything sends."
    )
    static let openAppWhenRun = true

    @Parameter(title: "Recipient")
    var recipient: String

    @Parameter(
        title: "Reply",
        inputConnectionBehavior: .connectToPreviousIntentResult
    )
    var message: String

    static var parameterSummary: some ParameterSummary {
        Summary("Reply to \(\.$recipient) saying \(\.$message)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let request = AppIntentRouter.DraftReplyRequest(
            recipient: recipient,
            message: message
        )
        await AppIntentRouter.shared.route(to: .draftReply(request))
        return .result(dialog: "I prepared the reply. Review it in ZenMail before sending.")
    }
}

struct ZenMailAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PrepareZenMailReplyIntent(),
            phrases: [
                "Prepare a reply with \(.applicationName)",
                "Reply to an email with \(.applicationName)",
            ],
            shortTitle: "Prepare reply",
            systemImageName: "arrowshape.turn.up.left.fill"
        )

        AppShortcut(
            intent: OpenZenMailSectionIntent(),
            phrases: [
                "Open \(.applicationName)",
                "Open my inbox in \(.applicationName)",
            ],
            shortTitle: "Open ZenMail",
            systemImageName: "tray.full"
        )
    }
}
