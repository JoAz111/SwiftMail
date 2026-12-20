# SwiftMail on your Mac

SwiftMail is free and open source. You build your own copy on a Mac with **Apple silicon and macOS 26 or later**. You can explore a sample inbox before giving SwiftMail access to Gmail.

## Get the source

Install Xcode with Swift 6.2 or later and the Metal toolchain. Open Xcode once to finish setup. In Terminal, choose a local folder outside iCloud Drive, then run the following commands. Cloud storage can add [metadata that prevents code signing](https://developer.apple.com/library/archive/qa/qa1940/_index.html).

```sh
git clone https://github.com/JoAz111/SwiftMail.git
cd SwiftMail
```

Run the rest of the commands from this folder. If you have more than one Xcode installation, set `DEVELOPER_DIR` to the one with Metal installed.

## Try the sample inbox

Quit any running copy of SwiftMail first. Explore a fictional inbox with [sample portraits and icons](../macos/PreviewAvatars/). You don’t need a Google account.

```sh
CONFIGURATION=debug ./macos/scripts/package-app.sh
ZENMAIL_ENGINE=preview macos/.build/SwiftMail.app/Contents/MacOS/ZenMailNative
```

Press **J** to move down the list, **Return** to open a conversation and **Esc** to come back. Press **C** to try the centered editor or **Z** to enter Zen Mode. Quit the preview before building your personal copy.

## Build your personal copy

SwiftMail uses a consistent signing identity so macOS can recognize the app after you update it. Review [the setup script](../macos/scripts/setup-local-signing.sh) before running it. It creates a local certificate and imports its private key into your login keychain. Run it once.

```sh
./macos/scripts/setup-local-signing.sh
```

For an optimized build, quit SwiftMail and run the following commands. They use the default local identity. The build replaces the app in `macos/.build`.

```sh
CONFIGURATION=release \
SIGN_IDENTITY="ZenMail Local Development" \
SIGN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db" \
./macos/scripts/package-app.sh
open macos/.build/SwiftMail.app
```

This build is for your Mac. Keep your signing keys and Google credentials private. For interactive development, `./script/build_and_run.sh` builds a debug copy and stops any running process named `ZenMailNative` before launch.

## Connect your accounts

1. Follow the [Google setup guide](google-setup.md) to create your own Google Cloud project and OAuth client. A Personal project lets only its creator sign in.
2. Paste the client ID into SwiftMail at sign-in or in **Settings → Accounts**. Sign in with Google in the system window. SwiftMail needs neither your password nor a client secret.
3. To see your schedule alongside mail, [connect Google Calendar](google-setup.md#connect-calendar). Choose which calendars to show in the sidebar.
4. For faster mail alerts while SwiftMail is running, you can enable **Listen for new mail with IMAP IDLE**. Google requires full mail permission for this option. SwiftMail uses a read-only connection to check for changes. Leave it off for periodic checks with narrower permissions.

The [offscreen checks](benchmarks.md) use sample data. A live Google sign-in and real delivery timing still need verification on this build.

## Protect your mail

- **Remote images** load by default in the reader and Zen Mode. This can tell senders your IP address and when you opened a message. Turn off **Settings → General → Load remote images** to choose per message.
- **Local data** includes cached mail, attachments, drafts and queued actions. Sign-in tokens live in Keychain. Optional summaries and classification use Apple’s on-device models. **Check sender domain age** is off by default. Enabling it sends domains to a registration lookup service.
- **Outbox** shows queued mail, delivery problems and the last 20 confirmed sends. Open **Message → Outbox** to cancel a pending message for editing. If delivery is uncertain, check Gmail’s Sent folder first. Restoring a message stops automatic checks and resending can create a duplicate.
- **Drafts** saved only on this Mac may differ from the copy in Gmail. Review both before deleting either. SwiftMail sends the copy you reviewed locally.
- **Account removal** waits for pending work. It clears private previews and keeps files you saved to Downloads. Review any diagnostics archive before sharing it.

## Update SwiftMail

Quit the app, run `git pull --ff-only` in the source folder and repeat the [optimized build](#build-your-personal-copy). Keep the same signing identity. Earlier ZenMail builds share the `app.zenmail.native` identifier, Keychain service and mail store. Run one copy at a time.

Keep the local store intact if an upgrade fails or work is still pending. It may contain your only copy of an unsent draft.
