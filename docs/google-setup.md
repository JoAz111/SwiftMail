# Use your own Google Cloud project

SwiftMail is designed for a personal build. Each person creates and controls their own Google OAuth application. The source does not supply a shared OAuth registration. Keep the project, downloaded credentials and built app private. You can explore the sample inbox without a Google account.

## One account on one Mac

1. Sign in to Google with the account that owns the mailbox. Use Google's [Personal mode setup guide](https://support.google.com/cloud/answer/15544987?hl=en) and [Personal mode onboarding](https://console.cloud.google.com/auth/overview/personal). Create a new project for your own use. Only the creator can authorize a Personal project. You cannot switch an existing External or Internal project to Personal or convert a Personal project to another audience later.
2. Enable the [Gmail API](https://console.cloud.google.com/apis/library/gmail.googleapis.com) in that project. [Google Workspace Standard tier](https://developers.google.com/workspace/guides/quota-usage-tiers) includes Gmail API access within its published limits without linking Cloud Billing. Pub/Sub, a public web server and Apple push credentials are unnecessary for the current client.
3. Create an OAuth client for the Mac app. Google's [Apple platform configuration](https://developers.google.com/identity/sign-in/ios/start-integrating) uses the **iOS** client type for the reversed client ID URL scheme on macOS. Use the bundle identifier `app.zenmail.native` for this checkout. SwiftMail uses AppAuth and a system authentication session with an application URL callback. The current build does not listen for a loopback HTTP callback. A new Personal-mode account has not yet been exercised end to end in this build.
4. [Build the app](getting-started.md#build-your-personal-copy). In the sign-in panel paste the **client ID** ending in `.apps.googleusercontent.com`. Never enter a client secret, password, token or downloaded JSON. SwiftMail derives the reversed callback scheme for the current [system authentication session](https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession/callback/customscheme(_:)). The signed app and a real Google redirect still need validation on an isolated Mac.
5. Choose whether to **Listen for new mail with IMAP IDLE**. Leave it off for REST sync with Gmail modify, send, basic settings and identity permissions. Enabling it requests [full mail access](https://developers.google.com/workspace/gmail/imap/xoauth2-protocol) in place of modify and send. That includes permanent deletion. SwiftMail opens All Mail read-only and uses the signal to check Gmail history. The OAuth grant itself is much broader. Personal mode removes the verification step. Google's [scope guidance](https://support.google.com/cloud/answer/13807380?hl=en) and data policies still apply.
6. Choose **Continue with Google**, confirm the project, address and permissions, then allow macOS notifications if desired. SwiftMail requests offline access. The account's refresh credential, client ID and listening preference stay together in Keychain. Quitting SwiftMail stops both listening and polling.

## Choose the right Google audience

| Audience | Who can sign in | Daily use |
| --- | --- | --- |
| Personal | Only the creator's Google Account, even if there are other project owners | Best fit for one self-maintained mailbox. Google exempts this mode from OAuth app verification and the seven-day testing expiry. Workspace administrators can still restrict access. |
| External, Testing | Listed test users | Gmail authorizations and offline refresh tokens expire seven days after consent. The basic identity exception does not cover this app's Gmail scopes. |
| Internal | Accounts in the associated Google Cloud organization | Organization-only, subject to admin controls. The External Testing rule does not apply. Ordinary token revocation and expiry still apply. |
| External, In production | External users, subject to applicable review and access rules | Publishing ends the Testing-specific time limit. Google can still require verification, block access or show an unverified warning. The unverified-app cap is 100 new users over the project's lifetime where it applies. |

See [Google's audience rules](https://support.google.com/cloud/answer/15549945?hl=en), [refresh-token expiry](https://developers.google.com/identity/protocols/oauth2#expiration) and [restricted-scope verification](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification). OAuth verification and an independent security assessment are different requirements. Public source code alone does not grant an exemption. A shared service or developer-owned client for unrelated users needs its own review.

No audience guarantees permanent sign-in. Revoking access, changing a Google password with Gmail permissions, a long-unused refresh token and administrator rules can all require reconnection.

### More than one Google account

Repeat the setup with each account as creator of its own project. In **Settings → Accounts → Add Account**, enter that project's ID. For an existing mailbox, use **Account settings → Reconnect with Google**. A project change or toggling IDLE requires fresh consent. Signing in with a different Google identity during reconnect leaves the existing grant in place. If Google reports `client_user_mismatch`, check which account created the Personal application. To withdraw an earlier wider grant, revoke the app in your Google Account and reconnect with listening off.

Older builds used `ZENMAIL_CLIENT_ID` or the ignored `macos/.google-client-id` file at packaging time. Keep the original ID available for legacy grants until the first successful refresh or reconnect. Only debug packages accept these defaults. Release packaging ignores both sources and checks the app for a bundled Google callback scheme. Enter each ID in the app. For a legacy account, refresh it in your private debug build first or reconnect with the original ID.

## Connect Calendar

Calendar is optional for each account. Mail keeps its existing access until you choose to reconnect.

1. In the Google Cloud project that owns the mailbox's OAuth client, enable the [Google Calendar API](https://console.cloud.google.com/apis/library/calendar-json.googleapis.com).
2. In SwiftMail choose **Calendar** (⌘2), then **Connect calendar** beside the account. For a new account, turn on **Use Google Calendar** when you add it. If the account predates per-account client IDs, enter the original client ID in **Settings → Accounts → Account settings** and reconnect there.
3. Review the account and permissions in Google's consent screen. SwiftMail asks for the existing mail permissions plus [read access to the calendar list and read/write access to events](https://developers.google.com/workspace/calendar/api/auth) (`calendar.calendarlist.readonly` and `calendar.events`). Grant both Calendar permissions to complete the reconnect.
4. Repeat for other accounts. Check or uncheck calendars in the sidebar to control what appears together. Hiding a calendar only changes this Mac's view. To stop using Calendar with an account, disable **Use Google Calendar** in Account settings and reconnect. To revoke an existing Google authorization, remove that connection in your Google Account, then reconnect mail.

### Using Calendar

Use **D**, **W**, **M** or **A** for day, week, month or 30-day agenda. **T** jumps to today and brings the current time into view on the timeline. The arrow keys step through dates. **⌘F** searches the displayed range for event titles, calendars, places, guest names and email addresses. **⌘R** refreshes it. **⌘1** returns to Mail.

Once you’ve opened Calendar and connected the mailbox, open a conversation and choose **Message → Create Event from Message…**. SwiftMail uses the subject as a draft title on the same account’s primary calendar. Recipients and the message body stay in Mail.

Hover over an empty slot to preview the start time. Click or drag a range to prepare an event. Set the end time directly or choose 15 minutes, 30 minutes, 1 hour or 2 hours. Dragging an existing editable event opens its proposed time for review. **N** opens the editor from the keyboard. Check the destination calendar and guest addresses before saving. Google can [send invitations and updates](https://developers.google.com/workspace/calendar/api/v3/reference/events/insert) to guests. Responding to an invitation sends your answer. Edits and deletions on recurring events affect the selected occurrence. For series-wide changes, open the event in Google Calendar.

SwiftMail keeps calendar events and pending changes in the mail database on your Mac. It checks for updates while running, including after wake or reconnect. Press **⌘R** to refresh. Mail’s IMAP listener only signals mail changes.

Offline edits appear as pending. If someone else edits the event, [Google’s version check](https://developers.google.com/workspace/calendar/api/guides/version-resources) prevents a stale overwrite. Choose **Review change** to inspect the local copy before discarding it. The server copy remains available.

## Delivery

A running Mac needs outbound TLS to `imap.gmail.com:993` for the optional listener. A Workspace administrator can block IMAP. Keep All Mail visible in IMAP. [History sync and local notifications](gmail-delivery.md) continue on the regular timer if the connection fails. A signal can be delayed or missed. This path needs no Pub/Sub topic, billing account, APNs provider or server.
