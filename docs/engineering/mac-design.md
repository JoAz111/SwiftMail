# SwiftMail for macOS

This document describes the target behavior. The screenshots are real offscreen AppKit captures of the sample mailbox.

## Product contract

See the [Gmail delivery and storage decision](gmail-delivery.md) for the optional per-account IMAP IDLE listener, polling fallback and measurements on the file-backed Core Data store. The [window measurement run](mac-window-run.md) uses a dedicated synthetic app on an isolated Mac.

A keyboard-first Gmail client that opens cached mail without the network, keeps unsent work through interruption and stays responsive as the archive grows. One maintainer should be able to trace any operation from gesture to local commit to Gmail confirmation. Keep the existing macOS 26 minimum, local Google sign-in, MIT license and local build. The current project stays private. A future public export starts with one commit and excludes private configuration, generated files and history.

### What the user should see

- On launch show the last known account and newest cached Inbox page. A stale badge may settle later. First sign-in gets a first screen of committed rows before background hydration. A failed store open shows a recovery path. Never silently swap in preview or discard local work.
- Show the mailbox or the conversation beside the sidebar at every window width. Opening a row replaces the list. Back and Escape return to the same position. Keep the sidebar resizable between 180 and 280 pt. Remember widths and visibility without putting messages in preferences.
- The list groups by date. Keep sender, subject, preview, date, unread indicator, attachment, star, label, draft and selection state. Use distinct focused and inactive selection, visible keyboard focus, contextual menus, drag to labels and native multi-selection. Respect dark mode, increased contrast, reduced motion, VoiceOver, long names and bidirectional text.
- J/K navigates the visible order. Enter opens, E archives, U toggles unread per the existing command, R replies, F forwards, C composes, ⌘K searches and Escape backs out one level. Preserve the remaining KeyRouter bindings. Text input, marked text and editor undo take precedence. Never send a shortcut to a covered window, hidden account or dismissed editor.
- Opening a cold conversation shows its header. Keep any known-good body while refreshing. Retry is visible on failure. Only a successful reveal for the current account, conversation and content revision may mark it read. Explicit Mark Unread wins over an older automatic action.
- Mail actions show immediate local feedback. Pending, offline, reauthorization, failed and unknown states remain distinct. Undo cancels a scheduled send only before the queue claims it. Reopen the exact recipients, body and attachments when undoing. Show failed and unresolved sends after relaunch. Never show delivery success based solely on queue insertion.
- Search returns local results immediately and expands to cached headers and Gmail. Preserve query identity, result order and selection as pages arrive. Indicate offline coverage and retry failures. Account switches invalidate stale results and detach any old reader.

## Calendar workspace

The sidebar switcher and **Navigate** menu select Mail or Calendar. Keep the mailbox selection and reader mounted while Calendar is open. The hidden workspace gives up keyboard focus, accessibility navigation and menu actions. Calendar reuses the split divider, title bar clearances, typography, account footer and light and dark surfaces. Event tints identify their calendars. A lock identifies calendars that cannot be edited.

[Week in dark mode](../../Tests/Goldens/calendar-week-dark.png) · [Week in light mode](../../Tests/Goldens/calendar-week-light.png)

- The mini month follows the Mac's first weekday. Day and week use a single [AppKit scroll view](https://developer.apple.com/documentation/appkit/nsscrollview) below fixed date and all-day rows. Adjacent meetings can reuse a column. Simultaneous meetings split it. The time ruler and event labels use local time.
- Show the selected range in the mini month. Use a single red accent for today and the current time. Use opaque event fills so hour rules never cross a title. Keep color independent of the lock, recurrence and meeting indicators.
- Derive **Up next** from the visible calendars and the loaded date range. Exclude all-day and declined events. Hovering a free slot previews a time in 15-minute steps. Recompute occupied slots on event layout so moving the pointer has constant cost.
- Click or drag a range to open an editor. Rescheduling by drag preserves the event duration and waits for Save. The editor shows an inclusive last day for all-day events. The [Calendar event resource](https://developers.google.com/workspace/calendar/api/v3/reference/events) represents the end as exclusive. Editing or deleting an instance must preserve other occurrences.
- Identical read-only Google subscriptions appear once in the schedule and stay independently selectable per account. Writable and primary calendars preserve the account that owns the edit. Hiding a source has no remote effect. A draft created from Mail starts on that mailbox's primary calendar. No recipients, quoted text or attachments are copied.
- Calendar opening and navigation must not block the mail engine. Read the displayed date range from Core Data. The scheduler refreshes a bounded window through the account’s direct Google or Microsoft API. Calendar access is optional. See [connection and usage](../setup/google-setup.md#connect-calendar).

## Mailbox and reader layout

![Wide light inbox showing six sample conversations](../../Tests/Goldens/updates-1220-light.png)

![Narrow dark inbox with the same selection and order](../../Tests/Goldens/updates-640-dark.png)

| Surface | Geometry and interaction |
| --- | --- |
| Main window | Keep the traffic lights out of the toolbar hit area. Minimum normal layout needs 180 pt for navigation, a divider and 480 pt for content. Hiding the sidebar expands the content. Preserve its last width on return. |
| Navigation | Mail and Calendar switcher, search, mailbox counts, scrollable labels and an account footer. Keep Compose visible in the mailbox toolbar. |
| List | Use a 58 pt toolbar and 38 pt date headings and rows. Keep one line per conversation with a colored 22 pt avatar, 104–146 pt sender column, subject, preview, optional label, attachment, date and star. Reveal quick actions on hover when there is space. Expose the complete sender, subject and state through accessibility. |
| Selection | Keep focus independent from bulk selection. A click opens a conversation. Command-click toggles membership and Shift-click selects a range. A star button edits only that conversation. Opening a draft resumes its editor. After archive prefer the next visible conversation, then the previous one. If neither exists show the empty state. |
| Reading | Leave the previous document masked while switching threads. Reuse its height to avoid layout jumps. Keep one vertical scroll owner for conversation and reply. Scroll only when the user navigates or the reply insertion point would be obscured. Keep the editor and trusted host separate from message frames. |
| Recovery | A refresh failure keeps the last usable document. A cold failure shows Retry. A send whose outcome is unknown appears in a persistent review list with links to Sent and Drafts. Only a deliberate new send may follow an unresolved dispatch. |

The dedicated reader has a quiet toolbar with Back, frequent controls and a More menu. Center the subject and conversation in a column up to 892 pt wide. In long threads, leave the first and last two messages visible. The disclosure shows the intervening senders and snippets. Load each older HTML frame when its message opens. Keep the most recent message easy to reach and show file type and size next to attachment actions.

Center the 760 × 644 pt compose panel over the whole window. Fit smaller windows while keeping the Send row reachable. Expand and restore preserve the same editor and draft. Zen Mode shows the newest message in a 760 pt column with a route into the full conversation and a keyboard action bar.

## Ownership and boundaries

| Owner | Responsibility |
| --- | --- |
| AppKit window and split controller | First responder, split widths, toolbar, focus restoration, window lifecycle. Transition through a narrow bridge from the current SwiftUI scene. |
| Outline and table controllers | Native navigation and reusable cells. Apply a single ordered snapshot keyed by account, mailbox, filter and thread. No managed objects, HTML or per-row SwiftUI hosts. |
| Reader controller | One owner of scrolling and reply placement. Keep a stable WKWebView for HTML, a separate trusted editor, and a real retry surface. |
| MailStore and projections | Main-actor selection, visible IDs and optimistic state. Build one diff per transaction. Reuse existing row formatting and thread cursors. |
| Engine and persistence | One boundary for authentication, commands, queries and events. Existing Core Data model, private contexts and ordered account mutations. No view may query Gmail or Keychain. |
| Gmail adapter | Parse and sanitize off the main thread. Limit concurrency, honor server retry delays and cancel stale work. |
| Settings and account setup | Keep the current SwiftUI surfaces until the main window has parity. No second live mail engine or hidden duplicate list. |

Use the current list as the migration baseline. During conversion share only value projections and command callbacks. Release a replaced controller’s delegates, event monitors, outstanding work and associated documents. Keep a reversible switch until the replacement passes the same scenarios. AppKit is a control and interaction choice. A hang trace must distinguish layout, I/O waits, parsing and WebKit.

### Durability and Gmail

1. Save the action and local prediction together. Acknowledge local acceptance separately from delivery. Keep confirmed per-message Gmail labels and replay ordered intents against only their original messages. An unrelated reply can put the conversation back in Inbox.
2. Serialize send claims per account. Schedule the earliest due action independently of inbound polling and re-arm after inserts, retries, cancellations, launch, wake and reconnection. Persist a dispatch marker before sending. Keep the draft and staged bytes until either a validated Gmail response or an exact Sent match. Unknown dispatches must be reconciled before another attempt.
3. Apply all pages of Gmail history in order. Deduplicate within each page, protect newer per-thread state and advance the account cursor only after all covered work is durable. On expired history seed recent rows, reconcile cached membership with a persisted repair cursor and replay changes since the repair began. A restart must resume safely.
4. Give the foreground account priority. Permit bounded independent network reads, ordered commits and fair scheduling across accounts. Coalesce refreshes on activation, wake and reconnection. Use the existing constrained and background cadences. An in-flight pass may need a trailing refresh.
5. Mailbox queries, live patches and search use consistent message membership. Preserve older visible rows during page refresh, let newer values win and reapply pending edits. Demand additional pages when the filtered list reaches its end. Preserve keyboard and scroll anchors by ID.

### Content and privacy

Keep sanitized HTML, isolated frames, nonpersistent website data, tracker controls, URL policy and process recovery. Support blocked external content by default with an explicit load action, including previews. Keep inline attachments available. Prefer initials to network avatar lookups. Store tokens in Keychain. Never attach addresses, bodies, OAuth values, queries or persistent message IDs to diagnostics or goldens. Use only synthetic mail for screenshots. No hosted services other than user-authorized Gmail access.

## Concurrency, invalidation and failure handling

| Event | Owner and invariant |
| --- | --- |
| Cached launch | LaunchSnapshot reads local state. Seed MailStore before the auth change. A slow badge correction or poll must leave the selected account unchanged. The remaining synchronous persistent-store open needs its own measured interval and an asynchronous recovery path. |
| Mailbox change | The projection owns the order. Keep one table controller per active window. A changed account, label or category invalidates old viewport work, drag state and selection. An unchanged ID sequence allows partial reload. Structural changes restore the anchor and selection by ID. |
| Body request | The account, conversation, load token, document revision, asset location and rendering preferences must still match when the result arrives. Keep a single pending read acknowledgement until the latest body is ready. An explicit unread or navigation away cancels it. A timeout may lift the mask but never acknowledges reading. |
| Send | Save the intent before the undo window opens. Claim one send at a time. Persist a dispatch marker before invoking the transport. On a definite rejection preserve the draft and report the failure. After uncertain dispatch preserve the payload and marker, reconcile by source identifiers and refuse automatic retry. A lost process can also leave a running action that never reached Gmail. Treat that case conservatively. |
| Expired history | Set a durable per-account repair cursor before clearing the expired history ID. Read the new baseline before listing. Defer Inbox pruning during repair. Walk cached thread IDs in stable ascending order and recheck metadata in bounded slices. Verify a missing thread again before removing its projection. Advance each repair cursor after its slice commits. Continue incremental history from the new baseline. |
| Account removal | Stop new account work and wait for leases, pause sync and cancel the deadline. Drop or quarantine cached body, avatar, document and editor state as appropriate. Reject stale callbacks even when two accounts have identical provider IDs. |
| Memory pressure | Shed reconstructible data first. Keep active draft text, attachment staging, pending mutations and the visible document. Cap new speculative work until the user resumes navigating. Do not evict the only copy of unsent work. |

### Rendering choices

AppKit owns hit testing, text metrics, reusable table rows, native actions and split geometry. Keep WebKit for untrusted HTML and the existing rich editor. No Metal-backed text renderer is planned. Only consider custom drawing for measured bottlenecks where reuse, query shape and invalidation have already been addressed. Native text selection, accessibility, keyboard navigation and input methods are acceptance requirements.

## Resource budgets

These are goals pending measurement on the same Mac, display, OS, toolchain and build configuration.

| Scenario | Target and definition |
| --- | --- |
| Returning launch | p95 ≤500 ms from launch to selectable cached page even when Gmail is stalled. Separate migrations. |
| Keyboard triage | p95 visible selection within two display frames. Keep continuous main-thread work below about 5 ms per frame. No wrong body, hang or lost focus. |
| Warm open | p95 ≤100 ms from input to the correct body revealed. Report failed, cold and superseded requests separately. |
| Idle | Under 200 MiB attributable footprint and under 1% average CPU over 60 seconds after settling. |
| Normal reading | Under 300 MiB including attributable WebKit helpers. Repeat 200 opens and return to the same page. Retained views and bytes should plateau. Record large attachments and model inference separately. |
| Reusable payloads | Start with 16 MiB message data, 8 MiB prepared HTML and 8 MiB inline bytes. Pin active work, evict by cost, skip oversized speculative entries. These are cache targets only. |
| Lists and images | 50 rows per page and a 150-row visible window target. Bound dormant account snapshots and decoded avatars separately. Cancel speculative work when hidden, constrained or under pressure. |

## How to qualify a build

Only end-to-end scenarios and golden comparisons count as behavioral evidence. Build and packaging checks establish that a runnable product exists. They cannot show that a message arrived. No unit runs or source-text assertions.

Use an isolated debug app and the production views against synthetic mail for UI runs. Capture the actual window or native view and the ordered visible state. Keep the same fixture, viewport, appearance, font scale and selection. Review the first reference before freezing it. Never regenerate expected files automatically during comparison. Compare stable states exactly and inspect deliberate visual changes. Keep animation, date and OS chrome out of deterministic comparisons where they cannot be controlled. Use an optimized build for quantitative gates.

For delivery and sync, use a disposable transport with the production engine, persistence, queue and renderer end to end. Exercise interruption before/after dispatch, zero delay, undo races, delayed Sent, duplicate history IDs across pages, expired cursor, offline archive, reconnect and account switches. Inspect persisted mail after an actual restart. A separate live Gmail trial requires a dedicated authorized account. Never use a personal inbox for automatic mutations. Keep fallback access until there is evidence for these scenarios.

### Verification environments

The [background commands](benchmarks.md#background-verification) include `--reader` for actual WebKit message images and `--launch` for an optimized, fresh-process Core Data startup benchmark. Keep screenshot evidence separate from timing. A WebKit readiness signal cannot establish that the CSS rendered correctly or that the compositor displayed a new frame.

1. **Default background check.** Run `bash scripts/offscreen-goldens.sh`. The separate executable requires a nonactivating application policy. It stores synthetic mail under a fresh build folder. It performs an interrupted send, relaunches, exercises the local transport and production storage, and drives AppKit controls and WebKit in memory. No global input events are posted. `--capture` writes candidates for manual review without changing the references.
2. **Performance checks.** Use `--soak` for an optimized 200-open sequence. Report the runner process separately from WebKit helpers. Use `--large` for the separate 10,000-conversation import and paging check. A single in-memory action has a different starting point from a physical keyboard event and a different ending point from a displayed frame.
3. **Dedicated Mac session.** Use a macOS VM or an idle second Mac for the desktop scheme, focus transitions, genuine key and mouse events, drag and drop, screen-reader interaction, window restoration and compose. A different Space shares the same user's input. Keep desktop automation out of the user's active login.
4. **Disposable Gmail.** Check the actual wire contract with a dedicated account and authorized test recipients. Compare server labels and drafts after restarts. Check disabled network, token expiry, limited power and an account switch during each operation. Keep the daily-driver gate closed until the high-risk journeys are verified.

### External contracts

Follow [Gmail history](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.history/list), [synchronization](https://developers.google.com/workspace/gmail/api/guides/sync) and [draft lifecycle](https://developers.google.com/workspace/gmail/api/guides/drafts). Use Apple’s [responsiveness guidance](https://developer.apple.com/documentation/xcode/improving-app-responsiveness), [table view reuse](https://developer.apple.com/documentation/appkit/nstableview/makeview(withidentifier:owner:)) and [memory profiling](https://developer.apple.com/documentation/xcode/gathering-information-about-memory-use) when validating the native implementation.
