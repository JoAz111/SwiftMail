# ZenMail Mobile

ZenMail Mobile is a native iPhone and Apple Watch companion suite. The iPhone
app handles the full inbox, voice reply review, Priority Brief, App Intents,
Google authentication, Gmail transport, and the latest Watch projection. The
Watch app is deliberately bounded to urgent triage, Done, and reviewed
dictation replies.

The macOS application remains the flagship and is not a dependency of either
mobile target.

## Layout

```text
ios/
  Sources/
    App/                    app lifecycle and release-safe account boot
    Inbox/                  stack, grouped low-attention, and voice reply
    Brief/                  Priority Brief components
    Intents/                Siri and Shortcuts entry points
    IntentsPreview/         explicit Siri reply confirmation
    Connectivity/           iPhone side of WatchConnectivity
    Infrastructure/         OAuth, Keychain, Gmail REST, and snapshot cache
  Resources/                palette, sharp Z mark, and app icon
  project.yml               XcodeGen source of truth
watchos/
  Sources/                  urgent pager, reply review, and phone bridge
shared/
  Sources/ZenMailCore/      account-scoped models and versioned operations
  Tests/ZenMailCoreTests/   store, fixture, and wire-contract tests
```

Both apps live in one generated Xcode project so Xcode embeds and signs the
single-target Watch app correctly. Source folders remain separate.

## Build and run

```bash
xcodegen generate --spec ios/project.yml --project ios

xcodebuild \
  -project ios/ZenMailMobile.xcodeproj \
  -scheme ZenMailIOS \
  -destination 'platform=iOS Simulator,name=iPhone Air' \
  build

xcodebuild \
  -project ios/ZenMailMobile.xcodeproj \
  -scheme ZenMailWatch \
  -destination 'platform=watchOS Simulator,name=Apple Watch Series 11 (46mm)' \
  build
```

The generated project is committed beside `project.yml`. Regenerate it whenever
files or target settings change.

## Preview and live Gmail modes

Debug builds use synthetic mail by default. This keeps design
review and simulator captures reproducible. Pass `-ZenMailLiveGmail` as a launch
argument to exercise the production account boot path in Debug. Release builds
never silently fall back to preview mail.

Live builds require these Xcode build settings:

```text
ZENMAIL_GOOGLE_CLIENT_ID
ZENMAIL_GOOGLE_REDIRECT_SCHEME
```

The redirect scheme must match the reversed-client-ID URL scheme configured for
the iOS OAuth client in your Google Cloud project. XcodeGen writes both
values into the generated Info.plist and registers the callback scheme.

The mobile Gmail foundation currently provides:

- OAuth authorization-code flow with PKCE and state validation
- refresh-token storage in the device-only iPhone Keychain
- single-flight access-token refresh and one authenticated 401 retry
- Gmail inbox thread listing and full-thread retrieval
- Inbox label removal/restoration for Done and Undo
- RFC 822 replies sent into the existing Gmail thread
- RFC 822 new-message sending from Compose
- Gmail Important/Starred projection into Priority Brief and Watch urgent mail
- an account-scoped, file-protected snapshot cache for instant cold launch

No client ID, secret, account, or token is checked into the repository.

## Phone and Watch contract

The iPhone publishes a versioned urgent snapshot with `updateApplicationContext`.
The Watch uses [transferUserInfo](https://developer.apple.com/documentation/watchconnectivity/wcsession/transferuserinfo(_:))
with an active session. Queueing sends a request to the phone. Only Gmail can confirm delivery.
Both apps need the version 2 mail operation format. Replies carry the account, thread and exact
message reviewed. A changed conversation requires a fresh review.

The Watch never receives OAuth credentials or a general Gmail client.

## Current production boundaries

- Real Google sign-in and Gmail calls still require project credentials and
  have not been runtime-verified in this checkout.
- Active-app refresh runs every 90 seconds. iOS background execution remains
  opportunistic; WatchConnectivity does not create an always-on phone process.
- The phone keeps up to 64 pending Watch operations in a protected file and waits for a
  successful inbox refresh. It records the last 512 send IDs before calling Gmail.
  This catches repeated operations across launches. A full or unavailable phone queue can
  still lose a transfer. The Watch has no end-to-end acknowledgement. Check Sent before
  creating a second request with a new ID.
- Gmail has no public snooze API. Later intentionally rolls back in the live
  adapter until a durable local scheduler and Gmail label convention are added.
- Low-attention classification and safe List-Unsubscribe execution are wired at
  the shared action boundary but remain preview-only until their production
  classifier and verified unsubscribe parser land.
- The current live adapter prefers `text/plain` Gmail MIME parts. Production
  HTML mail rendering still needs the full sanitizer/renderer port.
