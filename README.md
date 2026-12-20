<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/swiftmail-dark.png">
    <img alt="SwiftMail" src="docs/images/swiftmail-light.png" width="96" height="96">
  </picture>
</p>

<h1 align="center">SwiftMail</h1>

<p align="center">
  <strong>Your inbox at the speed of your keyboard.</strong><br>
  Mail and calendar for Google and Microsoft accounts, optimized for Apple silicon.
</p>

<p align="center">
  <a href="docs/setup/getting-started.md"><strong>Try SwiftMail</strong></a> ·
  <a href="docs/engineering/benchmarks.md">Speed tests</a> ·
  <a href="#keyboard-shortcuts">Keyboard shortcuts</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/inbox-dark.webp">
  <img src="docs/images/inbox-light.webp" width="100%" alt="SwiftMail’s single-line inbox with sender photos, service icons and color-coded labels">
</picture>

## How fast does it open?

Our goal is a usable inbox in **half a Dock bounce**. SwiftMail loads mail straight from your Mac and checks for changes in the background. Even if the Wi-Fi drops, you can search downloaded messages and keep writing.

With **10,000 conversations** saved on an Apple M1, SwiftMail drew the inbox and selected a message in **146.5 ms**. Reopening a cached message took **6.8 ms**.

<sub>Median times in offscreen tests with sample mail. These exclude the Dock animation and first visible frame. <a href="docs/engineering/benchmarks.md">How we measured</a></sub>

## Fly through your inbox

See the sender, subject and preview on a single line. Press <kbd>J</kbd> and <kbd>K</kbd> to move, <kbd>E</kbd> to archive and <kbd>H</kbd> to snooze. Press <kbd>C</kbd> and a new message opens front and center.

For a long thread, press <kbd>Return</kbd> to open a dedicated reader. The first message and the two newest replies stay in view. Expand the middle only when you need the backstory.

<details>
<summary>See a 36-message conversation</summary>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/thread-dark.webp">
  <img src="docs/images/thread-light.webp" width="100%" alt="A 36-message thread with 33 earlier replies tucked behind one control">
</picture>

</details>

## One message at a time

Press <kbd>Z</kbd> for **Zen Mode**. The inbox makes way for the latest message and a short row of actions. Reply, archive or press <kbd>Space</kbd> to skip ahead.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/zen-dark.webp">
  <img src="docs/images/zen-light.webp" width="100%" alt="Zen Mode with a single email, a progress indicator and keyboard actions along the bottom">
</picture>

## From “Are you free?” to a time that works

Press <kbd>⌘</kbd> <kbd>2</kbd> to see work and personal calendars together. Drag across an opening to plan a meeting, or choose **Message → Create Event from Message**. SwiftMail uses the subject as the event title. The email body and recipients stay in Mail.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/calendar-dark.webp">
  <img src="docs/images/calendar-light.webp" width="100%" alt="A color-coded week combining work and personal Google calendars from two accounts">
</picture>

## Try SwiftMail

You’ll need an **Apple silicon Mac running macOS 26 or later** and Xcode. SwiftMail is free and open source. You build it on your Mac.

1. [Build SwiftMail and try the sample inbox](docs/setup/getting-started.md). Explore the app before connecting an account.
2. [Connect Gmail](docs/setup/google-setup.md) with your own Google Cloud project. Add [Google Calendar](docs/setup/google-setup.md#connect-calendar) whenever you’re ready.
3. [Connect Outlook or Microsoft 365](docs/setup/microsoft-setup.md) with your Microsoft Entra application ID. Outlook support is experimental.

Remote images load by default. To choose which messages can load them, turn off **Settings → General → Load remote images**. [More about your mail and privacy](docs/setup/getting-started.md#protect-your-mail).

## Keyboard shortcuts

| In Mail | Keys |
| --- | --- |
| Move down or up | <kbd>J</kbd> / <kbd>K</kbd> |
| Open a conversation or go back | <kbd>Return</kbd> / <kbd>Esc</kbd> |
| Compose | <kbd>C</kbd> |
| Reply, reply all or forward in the reader | <kbd>R</kbd> / <kbd>Return</kbd> / <kbd>F</kbd> |
| Archive, snooze or mark unread | <kbd>E</kbd> / <kbd>H</kbd> / <kbd>U</kbd> |
| Search | <kbd>⌘</kbd> <kbd>K</kbd> |
| Show or hide the sidebar | <kbd>⌘</kbd> <kbd>S</kbd> |
| Enter or leave Zen Mode | <kbd>Z</kbd> |
| Switch to Mail or Calendar | <kbd>⌘</kbd> <kbd>1</kbd> / <kbd>⌘</kbd> <kbd>2</kbd> |

---

Created by [JoAz111](https://github.com/JoAz111) · [MIT license](LICENSE) · [Third-party notices](Sources/SwiftMail/Resources/ThirdPartyNotices/)

[Mac design](docs/engineering/mac-design.md) · [Architecture](docs/ARCHITECTURE.md) · [Background checks](docs/engineering/benchmarks.md#background-verification)
