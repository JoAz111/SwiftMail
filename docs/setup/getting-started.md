# SwiftMail on your Mac

SwiftMail is free and open source. You build your own copy on a Mac with **Apple silicon and macOS 26 or later**. You can explore a sample inbox before connecting an account.

## Get the source

Install Xcode with Swift 6.2 or later and the Metal toolchain. Open Xcode once to finish setup. In Terminal, choose a local folder outside iCloud Drive, then run the following commands. Cloud storage can add [metadata that prevents code signing](https://developer.apple.com/library/archive/qa/qa1940/_index.html).

```sh
git clone https://github.com/JoAz111/SwiftMail.git
cd SwiftMail
```

Run the rest of the commands from this folder. If you have more than one Xcode installation, set `DEVELOPER_DIR` to the one with Metal installed.

## Moving from a previous app identity

**Check Drafts and Outbox in the old app before switching.** Keep that copy and its data until you have saved any local drafts, resolved queued sends and reviewed pending calendar edits. Check Sent before resending anything with an uncertain status.

This build uses `app.swiftmail.mac`. If your previous build used a different bundle ID, sign in again with the [Google](google-setup.md) or [Microsoft](microsoft-setup.md) registration for this ID. SwiftMail creates its own Keychain entries, settings and local database. Mail and events already on the server will sync again. The new app leaves the old store alone. Local-only changes stay there.

## Try the sample inbox

Quit any running copy of SwiftMail first. Explore a fictional inbox with [sample portraits and icons](../../Tests/PreviewAvatars/). You don’t need a Google account.

```sh
CONFIGURATION=debug ./scripts/package-app.sh
SWIFTMAIL_ENGINE=preview .build/SwiftMail.app/Contents/MacOS/SwiftMail
```

Press **J** to move down the list, **Return** to open a conversation and **Esc** to come back. Press **C** to try the centered editor or **Z** to enter Zen Mode. Quit the preview before building your personal copy.

## Build your personal copy

SwiftMail uses a consistent signing identity so macOS can recognize the app after you update it. Review [the setup script](../../scripts/setup-local-signing.sh) before running it. It creates a local certificate and imports its private key into your login keychain. Run it once.

```sh
./scripts/setup-local-signing.sh
```

For an optimized build, quit SwiftMail and run the following commands. They use the default local identity. The build replaces the app in `.build`.

```sh
CONFIGURATION=release \
SIGN_IDENTITY="SwiftMail Local Development" \
SIGN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db" \
./scripts/package-app.sh
open .build/SwiftMail.app
```

This build is for your Mac. Keep your signing keys and account credentials private. For interactive development, `./scripts/build_and_run.sh` builds a debug copy and stops any running process named `SwiftMail` before launch.

## Connect your accounts

For Outlook.com or Microsoft 365, follow [Connect Outlook](microsoft-setup.md). For Gmail, use the steps below.

1. Follow the [Google setup guide](google-setup.md) to create your own Google Cloud project and OAuth client. A Personal project lets only its creator sign in.
2. Enable the [Google Calendar API](google-setup.md#connect-calendar) in the same project if you want events.
3. Paste the client ID at setup or in **Settings → Accounts**. Leave **Include Google Calendar** on to connect both services in one sign-in. Turn it off for mail only.
4. For faster mail alerts while SwiftMail is running, you can enable **Listen for new mail with IMAP IDLE**. Google requires full mail permission for this option. SwiftMail uses a read-only connection to check for changes. Leave it off for periodic checks with narrower permissions.

The [offscreen checks](../engineering/benchmarks.md) use sample data. Live provider sign-in and real delivery timing still need verification on this build.

## Protect your mail

- **Remote images** load by default in the reader and Zen Mode. This can tell senders your IP address and when you opened a message. Turn off **Settings → General → Load remote images** to choose per message.
- **Local data** includes cached mail, calendars, attachments, drafts and queued changes. Sign-in tokens live in Keychain. Optional summaries and classification use Apple’s on-device models. **Check sender domain age** is off by default. Enabling it sends domains to a registration lookup service.
- **Outbox** shows queued mail, delivery problems and the last 20 confirmed sends. Open **Message → Outbox** to cancel a pending message for editing. If delivery is uncertain, check the account’s Sent folder first. Restoring a message stops automatic checks and resending can create a duplicate.
- **Drafts** in Outlook stay on this Mac while you compose. For Gmail, review the local and remote copies if they differ. SwiftMail sends the copy you reviewed locally.
- **Account removal** waits for pending work. It clears private previews and keeps files you saved to Downloads. Review any diagnostics archive before sharing it.

## Update SwiftMail

**GitHub releases** include **SwiftMail → Check for Updates…**. Automatic checks contact GitHub and can be turned off in the same menu. SwiftMail asks before installing an update. See [how releases are signed](../engineering/releases.md).

**Personal builds** stay under your control. Quit the app, run `git pull --ff-only` in the source folder and repeat the [optimized build](#build-your-personal-copy). Keep the same signing identity. Builds that use `app.swiftmail.mac` share the same local store. Run one copy at a time.

Keep the local store intact if an upgrade fails or work is still pending. It may contain your only copy of an unsent draft.
