# SwiftMail · Mail and Calendar sync

SwiftMail on macOS uses **one sync engine and one Core Data SQLite store**. Google and Microsoft accounts connect directly. Each account gets its own credentials in Keychain and can opt in to Calendar during sign-in. SwiftMail has no hosted sync service, EventKit dependency or macOS Calendar permission prompt. Calendars stored only on the Mac remain outside SwiftMail.

| Account | Mail | Calendar |
| --- | --- | --- |
| Google | [Gmail API history](https://developers.google.com/workspace/gmail/api/guides/sync) with optional IMAP IDLE to signal new activity | [Google Calendar API](https://developers.google.com/workspace/calendar/api/guides/sync) with a sync token per calendar |
| Outlook.com and Microsoft 365 | [Microsoft Graph message changes](https://learn.microsoft.com/en-us/graph/delta-query-messages) tracked per folder | [Graph calendar view](https://learn.microsoft.com/en-us/graph/delta-query-events) with changes tracked per supported calendar and fixed date range |

Generic IMAP mailboxes, JMAP and CalDAV are deferred. Gmail IDLE only signals that Gmail history may have changed. The [Google](../setup/google-setup.md) and [Microsoft](../setup/microsoft-setup.md) guides cover account setup and provider limitations.

## What runs on the Mac

- **Launch.** Mail paints cached rows first. The app starts `NativeSyncScheduler` for all accounts. A pass runs up to three mail jobs. Calendar has its own limit of three jobs under the same scheduler, so a slow Calendar response cannot block the inbox. A given account runs at most one job of each kind at once.
- **Open Calendar.** `ScheduleStore` reads a local snapshot, then asks the scheduler for coverage. The view flags unsynced dates and shows the last refresh after a failure. New snapshots replace the visible interval only if the user is still there.
- **Move an event.** The AppKit timeline tracks the pointer locally. Dropping opens the editor. Save persists a pending change, which overlays the cached event across restarts. The next successful reconciliation removes it. A conflicting change stays available under **Review change**.
- **Return to Mail.** The scheduler keeps working. An incoming Gmail invitation can trigger a refresh. While SwiftMail is quit, [local reminders](https://developer.apple.com/documentation/usernotifications/scheduling-a-notification-locally-from-your-app) reflect the last schedule submitted to macOS, subject to notification permissions.

## Scheduling and storage

The scheduler coalesces requests, pauses work for account removal and handles sleep, wake and reconnect. Calendar normally checks for changes about once a minute when visible and five minutes in the background, subject to the shared heartbeat and provider throttling. Manual refresh requests discovery. Remote calendar changes can wait until the next refresh. [Google push](https://developers.google.com/workspace/calendar/api/guides/push) and [Graph webhooks](https://learn.microsoft.com/en-us/graph/change-notifications-delivery-webhooks) both need a receiving endpoint.

`MailPersistenceController` owns the container. Existing mail, drafts and queued sends stay in place. Four new entities hold calendar sources, indexed occurrences, window coverage and pending edits. Each record is scoped to its account and calendar. [Private contexts](https://developer.apple.com/documentation/coredata/using-core-data-in-the-background) return values to the UI. The [model upgrade](https://developer.apple.com/documentation/coredata/migrating-your-data-model-automatically) must preserve queued work.

Each calendar has a primary interval from four weeks before the start of this week to twelve weeks after that boundary. Visiting distant dates fills one extra browsing interval without advancing the primary cursor. A failed download leaves the last saved interval readable. A complete page sequence, its final cursor and acknowledged edits commit in one save. Expiration rebuilds only the affected range.

- **Google Calendar.** Initial listings use date bounds. Incremental requests follow the [events.list rules](https://developers.google.com/workspace/calendar/api/v3/reference/events/list), including cancellations without dates. HTTP 410 triggers a fresh listing. Changes use [version checks](https://developers.google.com/workspace/calendar/api/guides/version-resources). New events retain their ID through retries.
- **Outlook Calendar.** The primary calendar follows [v1.0 calendarView delta](https://learn.microsoft.com/en-us/graph/api/event-delta?view=graph-rest-1.0). Secondary calendars use [complete bounded listings](https://learn.microsoft.com/en-us/graph/api/calendar-list-calendarview?view=graph-rest-1.0). The client checks the current version before editing, sends conditional writes and reuses the [transaction ID](https://learn.microsoft.com/en-us/graph/api/resources/event?view=graph-rest-1.0) on create retries. Live tenant behavior still needs verification.
- **Outlook Mail.** Six standard folders maintain independent links. Changes refresh conversations in batches of up to 20. The mapper writes the same local projections used for Gmail. Each folder link commits with pending notification records. An interrupted page can replay. Composing drafts stay local. A send creates a separate MIME draft and checks Sent after submission.

## Linear checkpoints

| Step | Implemented and exercised offscreen | Remaining verification |
| --- | --- | --- |
| 1 · Shared store | Recover a pending send from the previous schema. Upgrade a separate 10,000-conversation database in place and reopen it twice with all conversations intact. Verify cached calendar edits and account removal. | Check the upgrade with a disposable account on an isolated Mac. |
| 2 · Google Calendar | Fetch paged results, interrupt a delta, process a cancellation and recover an expired sync token. | Live recurrence changes across daylight saving transitions and wake from sleep. |
| 3 · Durable edits | Reopen an offline edit, reconcile a timeout after create, retain conflicts and plan reminders. | Verify system notification delivery and invitation responses on a disposable account. |
| 4 · Microsoft | Exercise PKCE, token renewal, calendar changes, folder sync, reading, sending and mixed-account isolation against simulated providers. | Verify live consent, tenant policies, conditional edits, send reconciliation and throttling. |
| 5 · Responsiveness | Run [synthetic journeys, goldens and cached process timing](benchmarks.md). On the M1 the offscreen inbox reached selection in 146.5 ms median and 186.6 ms p95. | Measure actual input, first frame, idle CPU and total memory on a [dedicated desktop](mac-window-run.md). |

The visible performance goals are p95 feedback within two display frames, cached week navigation within 50 ms and Dock click to usable inbox within 500 ms. The idle goals are under 200 MiB across all processes and under 1% CPU. Follow Apple’s [responsiveness](https://developer.apple.com/documentation/xcode/improving-app-responsiveness) and [Apple silicon scheduling](https://developer.apple.com/documentation/apple-silicon/tuning-your-code-s-performance-for-apple-silicon) guidance. Offscreen results cover only part of that path.

## Swift implementation rules

Keep Swift files within 400 lines and functions within 70. Bound batches and concurrency, validate provider data before saving and make failures explicit. Preserve account isolation and durable work through migration and removal. Use synthetic end-to-end runs and reviewed goldens. Keep live accounts and visible UI automation off the working desktop.
