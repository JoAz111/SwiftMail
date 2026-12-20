# Speed tests on Apple silicon

How quickly can you get around a full inbox? These two tests use the Mac app’s own inbox and reader with fictional mail. Both ran offscreen on an **Apple M1 with 16 GB of memory**, running macOS 27.2.1 and Swift 6.4. The runner was compiled for arm64 with release optimizations.

| What we timed | Samples | Median | 95th percentile |
| --- | ---: | ---: | ---: |
| Reopen a cached HTML conversation | 195 | 6.8 ms | 11.4 ms |
| Start a new process and select a row in a 10,000-conversation inbox | 20 | 146.5 ms | 186.6 ms |

We’re aiming to open SwiftMail in **half a Dock bounce**. That goal needs a separate [visible launch test](mac-window-run.md#half-a-dock-bounce) on a physical Mac. Neither offscreen time measures the Dock animation.

## What the numbers mean

**Reading mail.** The [reader test](../macos/Sources/ZenMailNative/App/ReaderJourney.swift) cycles through five HTML conversations 200 times in total. Each sample starts with a programmatic press on an inbox row. It ends when WebKit confirms the matching message body is ready to read. The first five opens warm the cache and are excluded. Remote images are off. The slowest warm open took 20.8 ms. The same process captured reader screenshots before the timed opens. Its footprint was 99.6 MiB at open 25, 39.2 MiB at open 100 and 39.9 MiB at open 200. These figures exclude WebKit helpers and the full app window.

**Opening the inbox.** The [mailbox test](../macos/Sources/ZenMailNative/App/OfflineMailJourney.swift) saves 10,000 sample conversations to a local store. Each of 20 new processes reopens that store, fetches the first 50 conversations and unread count, draws the list offscreen and selects the second row. Timing runs from process creation until the selection succeeds. The files were recently used, so macOS could still have them cached.

The slowest of the 20 launches took **603.3 ms**. Across all 20 launches, opening the store and engine took 9.4 ms median, fetching the page and unread count took 7.2 ms, and drawing the table and selecting a row took 53.9 ms. These stages exclude process creation and early AppKit setup. Each stage has its own median across the 20 runs.

We also upgraded two copies of synthetic databases from before the [shared-store change](sync-plan.md). One recovered an interrupted send without dispatching it again. The other retained 10,000 conversations, passed SQLite’s integrity check and reopened both HTML and plain text twice. The launch measurements above use an already upgraded schema.

These results describe this Mac and this sample mailbox. They exclude physical input, Dock activation, the first visible frame and live delivery from either provider. Opening a message for the first time, fetching remote content or upgrading a large mailbox can take longer. The [window measurement guide](mac-window-run.md) covers visible launch, keypress timing and whole-app memory.

## Repeat the measurements

From the repository root on a Mac set up for the [local build](getting-started.md#get-the-source), run these commands in order. The startup test requires Python 3.

```sh
bash macos/scripts/offscreen-goldens.sh --launch
ZENMAIL_READER_REFERENCES="$PWD/macos/Goldens/Reader" bash macos/scripts/offscreen-goldens.sh --soak
```

The [runner](../macos/scripts/offscreen-goldens.sh) also checks sample mail, calendar actions and reference screenshots. It reports the runner’s memory separately. That figure excludes WebKit helpers, so it cannot tell you how much memory the entire app uses.

## Background verification

See [Gmail delivery and storage](gmail-delivery.md) for how the local inbox stays in sync.

Run `./script/build_and_run.sh --verify` to check the app while you work. This shortcut goes straight to the offscreen runner, skipping signing, termination of existing apps and launch. The other modes of that script are for interactive development.

Run these commands from the repository root. The runner uses synthetic accounts, isolated SQLite stores and simulated Google and Microsoft responses. Its temporary IMAP server listens on `127.0.0.1`. It cannot activate the app and never posts system input events or sends mail through Gmail.

| Command | Evidence |
| --- | --- |
| `bash macos/scripts/offscreen-goldens.sh` | Exercise project changes, token refresh, IDLE renewal and reconnect, polling, interrupted delivery, deadlines, history, cached search, native navigation and WebKit read acknowledgement. Check Calendar permissions, merged accounts, event changes and timeline gestures. Compare six Mail and two Calendar PNGs. |
| `bash macos/scripts/prepare-window-run.sh` | Prepare a [separate measurement app](mac-window-run.md) with a synthetic mailbox and no network entitlement. Leaves the app closed. |
| `bash macos/scripts/offscreen-goldens.sh --sync` | Run synthetic Google Calendar and Microsoft Graph sync, offline replay, account isolation, reader and send journeys. |
| `bash macos/scripts/offscreen-goldens.sh --capture` | Write candidates into a new build folder for manual review. References in `macos/Goldens/` stay unchanged. |
| `bash macos/scripts/offscreen-goldens.sh --soak` | Use an optimized build of the sample runner for 200 opens. Record action-to-body timing and runner footprint. WebKit helpers are excluded from the memory samples. |
| `bash macos/scripts/offscreen-goldens.sh --large` | Import 10,000 conversations into a second disposable account. Compare 200 local pages with the expected order and check account isolation. |
| `bash macos/scripts/offscreen-goldens.sh --launch` | Build the optimized runner. Seed 10,000 threads and time 20 new processes opening Core Data, drawing the cached AppKit table and changing selection. Requires Python 3. This excludes the Dock, window and compositor. |
| `bash macos/scripts/offscreen-goldens.sh --reader` | Open six sample emails in WebKit at 900 pt in light mode and 480 pt in both modes. Inspect the 18 captures under the printed output path. Six representative reader images must also match the reviewed references in `macos/Goldens/Reader`. |

Font, locale, screen scale and AppKit changes across machines can cause pixel differences. Inspect candidates before replacing any reference. The sample runner uses the same NSViews and WebKit host as the app, with controls activated in process. It cannot see the composited desktop, test global shortcuts or prove delivery through Gmail.

Reserve the `ZenMailNativeUITests` scheme for a dedicated macOS desktop such as a VM. It drives the frontmost app with real UI events. Keep that scheme off a machine someone is actively using.
