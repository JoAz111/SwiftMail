# Connect Outlook to SwiftMail

Use an Outlook.com mailbox or a Microsoft 365 mailbox hosted in Exchange Online. SwiftMail connects to Microsoft Graph directly from your Mac. This version has been exercised with synthetic accounts. Live Microsoft sign-in, shared mailbox policies and delivery timing still need verification.

## Register a desktop app

1. In [Microsoft Entra app registrations](https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade), create an app. Choose the account types that include your mailbox. For both organizational and personal Microsoft accounts, choose the option that includes both.
2. Under **Authentication**, add the iOS/macOS platform with bundle ID `app.swiftmail.mac`. Confirm the [registered redirect](https://learn.microsoft.com/en-us/entra/msal/objc/redirect-uris-ios) is exactly `msauth.app.swiftmail.mac://auth`.
3. Configure delegated Graph permissions for **User.Read**, **Mail.ReadWrite** and **Mail.Send**. Include **Calendars.ReadWrite** for the default Mail and Calendar setup. SwiftMail also requests **offline_access** to stay signed in. Your organization may require administrator consent.
4. Copy the **Application (client) ID** from Overview. SwiftMail uses the [authorization code flow with PKCE](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow). You don’t need a client secret.

## Sign in

At first launch or under **Settings → Accounts → Add account**, select **Microsoft**. Calendar starts enabled so one sign-in connects both services. Turn off **Include Outlook Calendar** for mail only. Paste your client ID. Continue in Microsoft’s sign-in window. SwiftMail stores the refresh grant in Keychain. Use a distinct mailbox address for each connected account.

Press **⌘2** for Calendar. The primary calendar uses [Graph change tracking](https://learn.microsoft.com/en-us/graph/delta-query-events). SwiftMail refreshes other accessible calendars with bounded date queries. Calendar updates can take until the next scheduled refresh. Press **⌘R** for a manual refresh. A Teams meeting requires a calendar that supports it.

## Scope of this build

- Standard mail folders sync incrementally. Opening an older conversation can require a connection to download its HTML or attachments. Outlook custom folders, Gmail-style labels, vacation settings and send-as aliases do not have full parity.
- New Outlook drafts are stored on this Mac while composing. Remote Outlook draft editing and cross-device draft autosave are outside this version. Send uses a fresh MIME draft, [an immutable message ID](https://learn.microsoft.com/en-us/graph/outlook-immutable-id) and a Sent check. If delivery is uncertain, check Sent before submitting another copy.
- The combined calendar can show multiple accounts. An edit remains pending until acknowledged. Use **Review change** if the server version changed. A version check before a write reduces conflicts. Live verification of conditional writes and invitation delivery remains outstanding.
- Removing an account clears its cached data on this Mac. Finish local drafts, pending sends and calendar edits first. SwiftMail never asks for access to the macOS calendar database.
