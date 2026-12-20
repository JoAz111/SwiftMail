# SwiftMail codebase guide

SwiftMail’s primary client lives in `macos/`. The mobile apps share a separate Swift package in `shared/`.

## Runtime shape

```text
SwiftUI/AppKit views
        |
        v
Observable stores and view state
        |
        v
ZenMailEngine (the app-facing contract)
        |
        +--> NativeZenMailEngine
        |       +--> GmailService / OAuth / Keychain
        |       +--> MailPersistenceController (Core Data + SQLite)
        |       +--> NativeMailSyncEngine
        |       +--> NativeActionQueue
        |       +--> NativeSendService / draft autosave
        |       +--> diagnostics, notifications and on-device intelligence
        |
        +--> PreviewZenMailEngine (debug-only sample data)
```

Views and stores reach local storage and Gmail through `ZenMailEngine`. The native runtime keeps account selection, persistence and authentication together.

## Native macOS application

### App and presentation

- `macos/Sources/ZenMailNative/App` constructs the process-wide dependency graph, owns the scene,
  and provides deterministic UI-test seams.
- AppKit owns the mailbox table, split view and mailbox buttons. SwiftUI hosts them in
  `ContentView` alongside the reader, settings, onboarding and editor surfaces.
- `State` contains view-owned state such as sidebar/category/overlay selection and appearance.
- `Stores` are `@Observable` state coordinators. `MailStore` owns mailbox caches, opened messages,
  optimistic actions, tutorial fixtures, search, Zen Mode, and draft-facing UI state. Other stores
  own settings, intelligence and Mail Shield state.
- `Support` contains deterministic policies and rendering helpers: keyboard routing, recipient
  parsing, thread grouping, palette/type primitives, notification planning, mailto parsing, and
  WebKit document preparation.

The app is intentionally optimistic. A user action updates the local projection immediately, then
the engine persists or queues the remote mutation. A failed operation rolls back through the
store/queue contract; a loading spinner is not a substitute for a warm cache.

### Engine and persistence

- `Services/ZenMailEngine.swift` defines the stable app-facing contract and the preview/test
  implementation. Its methods describe user capabilities, not transport details.
- `Services/NativeZenMailEngine.swift` composes the production graph and keeps account lifecycle,
  service construction, event fan-out, and explicit operation errors in one native implementation.
- `Persistence/MailPersistenceController.swift` owns the programmatic Core Data model, SQLite
  store loading, schema recovery, account-scoped queries, mutations, projections, drafts, actions,
  and operation records. The local cache is rebuildable from Gmail, but unsynced drafts and pending
  actions are not; recovery therefore preserves those records before resetting incompatible cache
  state.
- `Engine/Sync` maps Gmail responses into local snapshots and applies either full or history-based
  synchronization. `NativeMailSyncEngine` is account-scoped; `NativeSyncScheduler` decides when
  to run work and keeps scheduling outside the mapper/persistence code.
- `Engine/Actions` implements durable optimistic mailbox mutations. `NativeActionQueue` owns
  deduplication, retry/drain behavior, and terminal failure recording; `MailStore` owns the visible
  optimistic projection.
- `Engine/Drafts` serializes autosave sessions and recovery. The session key is account plus local
  draft ID, so two accounts cannot overwrite one another's editor state.
- `Engine/Send` stages outgoing attachments and builds MIME from the reviewed local copy.
  The client sends that payload directly, then reconciles Sent and cleans up known draft versions.
  Gmail [changes the underlying message ID on a draft replacement](https://developers.google.com/workspace/gmail/api/guides/drafts).
  ZenMail checks this ID before updating or deleting. Another client can still edit between the
  check and the write. Missing or conflicting revisions stay separate for manual review.
- Message → Outbox reads the existing Core Data action queue. A failed or interrupted send stays
  available for review until a matching Sent message is found or the user restores it for editing.

### Untrusted mail content

The mail pipeline treats Gmail HTML as hostile input:

1. Gmail MIME is decoded by `GmailMessageParser` into typed message/content/attachment values.
2. `MailHTMLSanitizer` applies the allowlist and remote-image policy.
3. rendering helpers rewrite CID images, trim quoted content, adapt dark mode, and format a bounded
   WebKit document.
4. `EmailBodyWebView` loads the sanitized document and owns navigation/remote-image controls.

Do not bypass this pipeline by rendering raw message HTML in SwiftUI or by adding a new WebKit
loader in a view.

### Authentication and integrations

- `NativeOAuthClient` handles Google OAuth. `OAuthTokenStore` stores the Gmail access and refresh tokens in Keychain.
- `GmailService` is the Gmail API adapter. `GmailHTTPTransport` and `GmailRequestClassifier` keep
  HTTP request behavior and retry classification deterministic.
- `Services/Operations` validates account and resource scope, enforces user approvals and records operations.
- `Services/Diagnostics` exports redacted diagnostic payloads and MetricKit information. It must not
  become a general-purpose mail export path.
- `Services/Intelligence` coordinates optional on-device analysis and persistence. Intelligence is
  advisory. The renderer and operation executor keep their own validation rules.
- `SettingsStore.finishOnboarding` saves preferences and the completion flag in a single local transaction before opening the mailbox.
## Data and event flow

```text
Gmail API
   | raw pages/history
   v
NativeMailSyncEngine -> MailSyncMapper -> MailPersistenceController
                                              |
                                              +--> bounded mailbox projections
                                              +--> message/document caches
                                              +--> EngineEvent stream
                                                         |
                                                         v
                                               NativeZenMailEngine observer
                                                         |
                                                         v
                                                     MailStore
                                                         |
                                                         v
                                                     SwiftUI views
```

For a mutation, the direction is deliberately reversed at the UI boundary:

```text
user intent -> MailStore optimistic projection -> NativeActionQueue
             -> persistence record -> Gmail mutation -> reconciliation/event -> MailStore refresh
```

Every account-scoped read or write must carry the account identity through this path. A thread ID
alone is not sufficient when multiple Gmail accounts are signed in.

## Documentation and testing conventions

Keep comments focused on constraints, side effects and recovery. Build the package in `macos/` and use the app bundle to verify keyboard focus, scrolling and signing.

## Change checklist

Before changing a feature, identify its boundary in this document and read the immediate callers
and tests. Keep user-visible transitions synchronous from cache, preserve account scoping, route
mail HTML through sanitization, keep retries deterministic, and update the nearest type/function
comment when behavior changes. If a new subsystem cannot be described without crossing an existing
boundary, stop and document the design decision before adding code.
