# Thread-list paging

ZenMail renders chronological mailboxes from a bounded local window. Mailbox
size must not change the work required to open a sidebar destination or scroll
one viewport.

## Scope

The shared paging path covers Inbox, Snoozed, Sent, Starred, All Mail, Drafts,
Spam, Trash, and user labels. Search uses Gmail page tokens, and the reading
pane is one WebKit document; those surfaces intentionally keep their existing
data paths.

## Invariants

- A persistence request returns at most 50 thread summaries.
- The store targets three pages, or 150 summaries. It may temporarily exceed
  that bound when the edge eligible for removal is still visible.
- The next page starts loading within 12 rows of either retained edge.
- Fetching may overlap a scroll gesture. Removing an offscreen page may not;
  trimming waits for SwiftUI's idle scroll phase.
- Rows are ordered by `lastMessageAt DESC, threadID ASC`. The immutable Gmail
  thread ID makes equal timestamps deterministic.
- A cursor is exclusive. Older pages use `date < cursor.date`, then
  `threadID > cursor.threadID` for ties. Newer pages use the inverse relation.
- Page merges deduplicate by thread ID before restoring canonical order.
- Optimistic removals and destination inserts are applied to every page read,
  so a local action cannot flash stale mail back into the list.
- The Dock badge is not a subtotal of the retained Inbox window. It uses a
  separate Core Data count and receives the same synchronous optimistic deltas.
- Gmail page tokens are durable per account and mailbox/label. The sync
  heartbeat never walks historical pages.
- Historical pages contain headers, labels, dates, and Gmail snippets only.
  Full MIME bodies are hydrated for at most twelve visible/adjacent rows, with
  two requests in flight, and are then served from the local cache.
- Date buckets, row date labels, category pills, attachment summaries, and
  accessibility strings are projected only when the bounded thread window
  changes. Selection, hover, and scroll callbacks never rebuild that data.
- Company favicons are downsampled and eagerly decoded with ImageIO away from
  the main actor, then cached as one prepared AppKit image per sender domain.
- One remote page is committed in one Core Data transaction. A 50-row page
  never causes 50 SQLite saves.

## Native API choices

`ThreadListView` uses a `LazyVStack` marked with
[`scrollTargetLayout`](https://developer.apple.com/documentation/swiftui/view/scrolltargetlayout(isenabled:)).
Each thread row has a typed, stable target ID.

[`onScrollTargetVisibilityChange`](https://developer.apple.com/documentation/swiftui/view/onscrolltargetvisibilitychange(idtype:threshold:_:))
reports the rows that intersect the viewport. This avoids per-row `GeometryReader`
work and supplies both prefetch boundaries from one native callback. The store
uses a window-scoped ID-to-index map, so this high-frequency callback does not
linearly scan the retained rows.

[`onScrollPhaseChange`](https://developer.apple.com/documentation/swiftui/view/onscrollphasechange(_:))
distinguishes active, decelerating, and idle scrolling. The store fetches while
scrolling but defers structural trimming until idle.

[`ScrollPosition`](https://developer.apple.com/documentation/swiftui/scrollposition)
replaces the old proxy-only selection scrolling. Apple documents that an
identity-based position attempts to keep its identified view visible when data
is reordered, which is the behavior needed when an offscreen 50-row edge is
removed.

Core Data requests use
[`NSFetchRequest.fetchLimit`](https://developer.apple.com/documentation/coredata/nsfetchrequest/fetchlimit)
with `limit + 1`: the extra row produces `hasMore` without a second count query.
This is keyset pagination, not `fetchOffset`, so inserting new mail above a
cursor does not shift or duplicate older pages.

Page commits run on a private managed-object context, following Core Data's
queue confinement model. Speculative body warming consults
[`ProcessInfo.isLowPowerModeEnabled`](https://developer.apple.com/documentation/foundation/processinfo/islowpowermodeenabled)
and [`ProcessInfo.thermalState`](https://developer.apple.com/documentation/foundation/processinfo/thermalstate);
ZenMail stops that work in Low Power Mode or at serious/critical thermal state.

Gmail's own [synchronization guide](https://developers.google.com/workspace/gmail/api/guides/sync)
recommends caching enough recent mail for responsive scrolling and retrieving
older messages as the user scrolls. ZenMail follows that model. Historical
thread hydration requests Gmail's
[`format=metadata`](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.threads/get)
representation, avoiding body transfer, SwiftSoup sanitization, and attachment
work until a conversation is likely to be opened.

## Data flow

1. Mailbox selection publishes a warm cached window synchronously.
2. A cold selection reads the newest 50 summaries from local Core Data. First
   sync seeds one recent metadata page for every system mailbox.
3. Native target visibility requests the adjacent page before the user reaches
   the retained edge.
4. If SQLite cannot satisfy the requested older page, the engine consumes the
   durable Gmail page token for that mailbox or user label, downloads metadata,
   commits the page once, and repeats the same keyset query.
5. The twelve nearest visible/adjacent uncached conversations may hydrate their
   full sanitized bodies. Opening any other metadata-only row hydrates that row
   on demand.
6. The store validates account, cache generation, list identity, and cursor
   ownership before merging an asynchronous result.
7. When more than 150 rows are resident, the opposite offscreen edge is marked
   for removal.
8. At idle, the store protects visible rows and the opened document, removes
   the excess edge, and records that the discarded direction can be reloaded.

Background sync refreshes the newest page when the window still owns that edge.
A reader in a deep window is not teleported to the top; persisted changes become
visible as that reader pages back toward newer mail.

Search intentionally remains a Gmail API operation. Its own Gmail page token
is independent from mailbox paging. Result pages fetch and persist metadata in
parallel; selecting a result hydrates its full sanitized conversation through
the same persisted reading path as any other thread.

OAuth refresh and identity tokens remain in Keychain. Gmail requests reuse only
the access token in process memory for five minutes, invalidating it on sign-out
or an authentication failure. This removes synchronous Security.framework IPC
from every request without expanding the long-lived credential boundary.

The native first-run motion scenes also run a finite, cancellation-aware Swift
concurrency timeline and settle on their final frame. They do not use a
continuously cycling `PhaseAnimator`, and they resolve without animation when
the scene is inactive, Reduce Motion is enabled, Low Power Mode is active, or
the process reaches a serious/critical thermal state. This keeps onboarding
motion from holding SwiftUI's display cycle active after its visual story ends.

## Verification

`NativePersistenceTests` covers equal-date tie breaking, older/newer adjacency,
label scoping, continuation flags, and exact unread counts. `MailStoreTests`
covers 50/100/150 expansion, top trimming after a fourth page, and reverse
paging back to the newest page. Existing Dock badge tests cover optimistic read,
unread, archive, rollback, unchanged refresh, and account handoff behavior.
`NativeMailSyncEngineTests` covers recent-page seeding, four-request metadata
concurrency, durable continuation, lazy body hydration, and cancellation.
`MailSyncPersistenceTests` verifies that metadata commits do not erase an
already-sanitized body and that new metadata rows are marked for hydration.
`DatePolishTests` covers the cached thread-list projection, `AvatarTests`
covers one-time ImageIO preparation per domain, and the warmed-open regression
asserts that reusing cached messages does not republish the same document.
