# SwiftMail codebase guide

SwiftMail is a macOS app for Apple silicon. Its Swift package and offscreen runner live at the repository root.

## Repository map

Open [Package.swift](../Package.swift) in Xcode or run the scripts below from the checkout root. SwiftMail follows [Swift Package Manager’s target layout](https://docs.swift.org/package-manager/PackageDescription/PackageDescription.html) and [Apple’s resource scoping](https://developer.apple.com/documentation/xcode/bundling-resources-with-a-swift-package).

| Location | Responsibility |
| --- | --- |
| [Sources/SwiftMail](../Sources/SwiftMail) | Mac executable. Mail, Calendar, accounts and settings each keep their state and views together. |
| [Sources/MailFormats](../Sources/MailFormats) | Foundation-only target for message headers, content IDs, Base64URL, calendar invitations and RSVP. Declarations shared with the app use Swift’s [package access](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0386-package-access-modifier.md). |
| [Packaging](../Packaging) | App icon, Info.plist and entitlements. Runtime resources live with the app target. |
| [Tests](../Tests) | UI test project, reference images, sample avatars and the existing Swift test suites. The sample data stays out of the release bundle. |
| [scripts](../scripts) | Build, package and check the app. Measurement, release and evaluation tools have their own folders. |

Add a screen and its state beside the feature they serve. Keep provider requests in `Providers`, synchronization in `Engine/Sync` and Core Data access in `Storage`. Move code into a target when it can own a clear API and compile independently, following [Apple’s guidance on local packages](https://developer.apple.com/documentation/xcode/organizing-your-code-with-local-packages). Keep dependencies one-way. `MailFormats` never imports the app.

## Runtime shape

```text
SwiftUI/AppKit views
        |
        v
Observable stores and view state
        |
        v
SwiftMailEngine (the app-facing contract)
        |
        +--> NativeSwiftMailEngine
        |       +--> Google and Microsoft clients / OAuth / Keychain
        |       +--> MailPersistenceController (Core Data + SQLite)
        |       +--> NativeSyncScheduler (one scheduler for independent mail and calendar jobs)
        |       |       +--> NativeMailSyncEngine (Gmail history)
        |       |       +--> GraphMailJob (Outlook folder changes)
        |       |       +--> CalendarJob (Google Calendar and Graph)
        |       +--> NativeActionQueue
        |       +--> NativeSendService / draft autosave
        |       +--> diagnostics, notifications and on-device intelligence
        |
        +--> PreviewSwiftMailEngine (debug-only sample data)
```

Views and stores reach local storage and provider APIs through `SwiftMailEngine`. The native runtime keeps account selection, persistence and authentication together.

See the [sync architecture and implementation checkpoints](engineering/sync-plan.md). Mail, calendar, and their pending operations share one Core Data store. Provider credentials stay in Keychain.

## Native macOS application

### App and presentation

- `Sources/SwiftMail/App` constructs the process-wide dependency graph, owns the scene,
  and provides deterministic UI-test seams.
- AppKit owns the mailbox table, split view and mailbox buttons. SwiftUI hosts them in
  `ContentView` alongside the reader, settings, account setup and editor surfaces.
- `App` owns window state, keyboard routing and navigation. `Design` holds shared controls, avatars, typography and colors.
- `Mail` groups the [inbox and its bounded page cache](engineering/thread-list-paging.md), reader, editor, outbox and other mailbox features. The HTML and WebKit pipeline lives under `Mail/Reader/HTML`.
- `Calendar` owns its schedule, editing and timeline. `Accounts` owns sign-in and token storage.
- `Preview/Scenarios` runs synthetic journeys through the app’s internal interfaces. Only the `SwiftMailGoldens` executable compiles these sources.

The UI applies mailbox actions to the cached rows immediately. The engine saves or queues each
change. If a provider rejects it, the store drops the pending change and reloads the affected rows.

### Engine and persistence

- `Engine/SwiftMailEngine.swift` defines the operations the UI can request. The debug-only
  sample implementation lives in `Preview/PreviewSwiftMailEngine.swift`.
- `Engine/NativeSwiftMailEngine.swift` owns the live dependencies. `LiveEngine.swift` wires
  them together. The feature extensions share those dependencies and the same account checks.
- `Storage/MailPersistenceController.swift` opens the SQLite store and creates the contexts.
  `MailModel.swift`, `MailEntities.swift`, `OperationEntities.swift` and `ScheduleModel.swift`
  define its schema. Never delete the database to recover a token.
- `NativeSyncScheduler` runs bounded account jobs. Mail and Calendar have independent progress
  and failure states. Calendar workers start at the app level and persist results with
  `CalendarStorage`. A calendar window reads immutable local values through `ScheduleStore`.
- Google mail history and Graph folder changes share the mapper, action queue and reader.
  The Graph job follows opaque per-folder continuations and refetches changed conversations
  in batches. A move out of one folder does not imply a conversation was deleted.
- `Engine/Actions` implements durable optimistic mailbox mutations. `NativeActionQueue` owns
  deduplication, retry/drain behavior, and terminal failure recording; `MailStore` owns the visible
  optimistic projection.
- `Engine/Drafts` serializes autosave sessions and recovery. The session key is account plus local
  draft ID, so two accounts cannot overwrite one another's editor state.
- `Engine/Send` stages outgoing attachments and builds MIME from the reviewed local copy.
  The client sends that payload directly, then reconciles Sent and cleans up known draft versions.
  Gmail [changes the underlying message ID on a draft replacement](https://developers.google.com/workspace/gmail/api/guides/drafts).
  SwiftMail checks this ID before updating or deleting. Another client can still edit between the
  check and the write. Missing or conflicting revisions stay separate for manual review.
- Message → Outbox reads the existing Core Data action queue. A failed or interrupted send stays
  available for review until a matching Sent message is found or the user restores it for editing.

### Untrusted mail content

The mail pipeline treats all message HTML as untrusted input.

1. Gmail MIME and normalized Graph messages pass through `GmailMessageParser` to produce message, content and attachment values.
2. `MailHTMLSanitizer` applies the allowlist and remote-image policy.
3. rendering helpers rewrite CID images, trim quoted content, adapt dark mode, and format a bounded
   WebKit document.
4. `EmailBodyWebView` loads the sanitized document and owns navigation/remote-image controls.

Do not bypass this pipeline by rendering raw message HTML in SwiftUI or by adding a new WebKit
loader in a view.

### Authentication and integrations

- `NativeOAuthClient` handles Google and Microsoft sign-in. `OAuthTokenStore` stores account access and refresh tokens in Keychain.
- `GmailService` is the Gmail API adapter. `GmailHTTPTransport` and `GmailRequestClassifier` keep
  HTTP request behavior and retry classification deterministic.
- `Engine/Operations` validates account and resource scope, enforces user approvals and records operations.
- `Platform/Diagnostics` exports redacted diagnostic payloads and MetricKit information. It must not
  become a general-purpose mail export path.
- `Engine/Intelligence` coordinates optional on-device analysis and persistence. Intelligence is
  advisory. The renderer and operation executor keep their own validation rules.
- If there are no accounts, SwiftMail opens account setup. Google and Microsoft request mail and calendar together by default. Existing accounts keep their saved permissions.

## Data and event flow

```text
                    NativeSyncScheduler
                      /      |       \
              Gmail        Outlook   Google and Outlook Calendar
                |             |                      |
    NativeMailSyncEngine  GraphMailJob           CalendarJob
                  \          /                       |
                 MailSyncMapper               CalendarStorage
                         |                           |
                         +-------------+-------------+
                                       |
                            MailPersistenceController
                           (one Core Data SQLite store)
                                       |
                         +-------------+-------------+
                         |                           |
                  MailStore projections       ScheduleStore snapshots
                         |                           |
                     Mail views                Calendar views
```

A mail mutation follows the optimistic path below.

```text
user intent -> MailStore optimistic projection -> NativeActionQueue
             -> persistence record -> provider mutation -> reconciliation/event -> MailStore refresh
```

Every account-scoped read or write must carry the account identity through this path. A thread ID
alone is not sufficient when multiple accounts are signed in.

## Where to make a change

Paths below start in [the Mac target](../Sources/SwiftMail). Start with the code that owns the behavior, then follow its callers.

| Change | Start here | Preserve |
| --- | --- | --- |
| Inbox paging | `Mail/Inbox/MailLoading.swift`, `Mail/Inbox/AdjacentPages.swift`, `Storage/Mail/MailboxPages.swift` | Keep the selected row visible during refresh. Discard results if the account, label or load token changed. |
| Keyboard navigation | `App/Window/KeyRouter.swift`, `App/Window/KeyHandling.swift`, `Mail/Inbox/MailboxTable.swift` | Keep typing in text fields separate from mailbox shortcuts. |
| Reading a thread | `Mail/Reader/ConversationLoading.swift`, `Mail/Reader/HTML/EmailHTMLDocument.swift`, `Mail/Reader/HTML/EmailDocumentSchemeHandler.swift` | Open the latest message first. Cancel stale requests and defer older frames. |
| Delivery | `Mail/Outbox/SendWithUndo.swift`, `Storage/Outbox/OutboxStorage.swift`, `Storage/Outbox/DispatchStorage.swift` | Record delivery before releasing the queue. Reconcile an interrupted send before retrying. |
| Drafts | `Mail/Drafts/DraftUpload.swift`, `Storage/Drafts/DraftReservation.swift`, `Storage/Drafts/DraftRecovery.swift` | Keep the local edit when another client changed the remote copy. |
| Sync | `Engine/Sync/MailJobs.swift`, `Engine/Sync/CalendarJobs.swift`, `Storage/Sync/SyncCheckpoints.swift` | Scope each cursor to its account and resource. Advance it only after storing the corresponding changes. |

## Working on the Mac app

Keep Swift files within 400 lines and functions within 70. Prefer explicit state transitions, bounded work and early returns. Keep the checks that guard account identity and cancellation close to each write. Explain recovery decisions and invariants in comments.

Run these commands from the repository root. The size check uses Xcode’s Swift parser. The offscreen runner uses fictional accounts, exercises the Mac UI without posting input to the desktop, and compares the mailbox, calendar and reader with the checked-in images.

```sh
bash scripts/check-source-limits.sh
bash scripts/offscreen-goldens.sh --reader
```

Inspect any image differences before replacing a reference. Use [the benchmark guide](engineering/benchmarks.md) for cached launch and reader measurements. Keep local account data, credentials, build output and personal screenshots out of commits.
