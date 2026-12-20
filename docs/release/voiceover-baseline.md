# Accessibility release gate

Run this script against the packaged release candidate before every public
release. Use user-visible behavior only; never expose unsanitized email HTML as
trusted accessibility text. Record the build, macOS version, assistive
technology, result, defects, and retest evidence below.

## Prerequisites

1. Test at the minimum supported macOS version and the current macOS release.
2. Test a light appearance and a dark appearance.
3. Enable VoiceOver with Command-F5. Also run one pass with Full Keyboard Access.
4. Use sample accounts that cover unread mail, a multi-message thread,
   attachments, custom labels, drafts, Spam, Trash and an expired Google sign-in. Use fictional data.

## Sign-in and onboarding

1. Launch signed out. Confirm the product story is not repeated as noisy image
   content and “Continue with Google” is named, enabled, and reachable by
   keyboard.
2. Force an authentication error. Confirm the error is announced once without
   moving focus or requiring pointer hover.
3. Complete every onboarding question. Confirm each option is a button with its
   title, description, and Selected or Not selected state. Confirm Back,
   Continue, and Skip tutorial are reachable in a logical order.
4. During the practice tutorial, confirm only the active underlying editor or
   picker is reachable. Confirm progress has a spoken percentage and the visual
   animation carries no unique information.
5. Complete or skip the tutorial. Confirm the inbox becomes reachable and a failed preferences save offers a retry.

## Mailbox, reading, and Zen Mode

1. Move into each mailbox. Confirm every thread row is announced once with
   sender, subject, read state, message and attachment counts when present, and
   date. Confirm custom labels and category tabs expose selected state.
2. Press `j`, then `k`. Confirm VoiceOver focus follows the selected row. Open
   the Actions menu and verify all actions match the current mailbox; Archive
   and Zen Mode must be available only in Inbox.
3. Open a row. Confirm the reading toolbar announces named actions, remote-image
   controls explain their effect, attachments expose names and actions, and the
   HTML message remains readable without exposing app chrome as document text.
4. Use trackpad magnification in the email body. Confirm the body enlarges and
   remains scrollable without losing the current thread.
5. Enter Zen Mode from Inbox. Confirm its counter, message, and action buttons
   are understandable without animation. Confirm it cannot be entered elsewhere.

## Compose, reply, labels, and snooze

1. Open Compose using both the sidebar and `c`. Confirm From, To, Cc, Bcc,
   Subject, Message body, formatting controls, attachments, Discard draft, and
   Send have meaningful names and states.
2. Type a recipient fragment. Confirm suggestions announce name, address, and
   keyboard selection. Confirm Return accepts the highlighted suggestion.
3. Toggle Bold, Italic, Underline, Link, and list controls. Confirm On or Off is
   announced. Confirm the Link URL field is named.
4. Trigger invalid-recipient, missing-recipient, attachment, send, and draft-save
   errors. Confirm each is announced once while the draft remains editable.
5. Dismiss Compose with the VoiceOver escape action. Reopen it and confirm the
   draft was preserved. Use Discard draft separately and confirm it deletes.
6. Repeat the editor checks for Reply and Reply All. Confirm closing returns to
   the reading surface.
7. Open Labels and Snooze. Confirm focus remains inside each modal, rows expose
   Applied or selected state, and the VoiceOver escape action closes it.
8. Schedule a message. Confirm “Message scheduled. Undo available.” is announced
   and Undo is reachable in the bottom-right card.

## Settings

1. Open Settings with Command-comma. Confirm focus does not reach the mailbox,
   every section is keyboard reachable, and the VoiceOver escape action returns
   to mail.
2. In Appearance, choose System, Light, and Dark without a pointer. Confirm each
   preview is a button with Selected or Not selected state.
3. Confirm Signature and auto-reply editors are named. Trigger save failures and
   confirm errors are announced. Check that exporting diagnostics reveals the archive in Finder.

## System accessibility preferences

1. Enable Reduce Motion. Repeat sidebar toggling, Archive, onboarding
   transitions, tutorial coaching, Zen Mode count changes, and Inbox Zero.
   Confirm navigation remains immediate while large movement, pulses, numeric
   rolling, and confetti are absent.
2. Enable Reduce Transparency. Confirm the sidebar, tutorial error, and
   pending-send card use opaque surfaces with readable boundaries.
3. Enable Increase Contrast and Differentiate Without Color. Confirm focus,
   selection, errors, connection state, plan choice, and label state remain
   understandable through text, shape, or symbols rather than color alone.
4. With Full Keyboard Access, traverse every control above without a pointer.
   Verify visible focus is never clipped and Escape behavior matches its label.
5. Use macOS Zoom and email-body trackpad magnification at 200%. Confirm no
   action becomes unavailable and horizontally clipped content can be reached.

## Do not ship

Do not ship if any primary task requires a pointer, an icon or color has no
spoken equivalent, focus reaches content behind a modal, an error/status is
silent, reduced-motion/transparency preferences are ignored, normal-size text
falls below 4.5:1 contrast, or this hands-on pass has no signed execution record.

## Execution records

### 2026-07-21 implementation record

- Automated accessibility contracts: added and run against the native target.
- Muted-text contrast: verified programmatically in Aqua and Dark Aqua.
- Full Swift package suite: passed on July 21, 2026 — 1,496 tests across 68 suites.
- XCUITest accessibility path: not executed in this coding session.
- Hands-on VoiceOver, Full Keyboard Access, Zoom, Reduce Motion, and Reduce
  Transparency passes: not executed in this coding session; release-blocking.

### 2026-07-12 historical record

- Automated accessibility source/behavior contracts: run locally.
- XCUITest keyboard triage/reading-action route: source and SwiftPM compilation
  verified; execution was deferred because the restricted environment could not
  connect to the macOS UI test service or write Xcode/SwiftPM user caches.
- Hands-on VoiceOver pass: deferred.
