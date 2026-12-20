# SwiftMail window measurements

**Prepared only.** Use a separate physical Apple silicon Mac for final timings. A disposable macOS 26+ guest can exercise the workflow. Report guest results separately because display pacing, memory pressure and GPU scheduling differ. Run no foreground tests on a working desktop.

## What is in the kit

The optimized, ad-hoc signed `SwiftMail-Measure.app` has its own identifier `app.swiftmail.mac.measure`, an App Sandbox container, no outgoing network entitlement, no mailto registration and no Google sign-in. It opens a file-backed Core Data mailbox with 10,000 synthetic threads. It uses the native window, list, navigation and reader with local message transport. Even-numbered messages contain a small HTML newsletter and odd-numbered messages use plain text. This fixture covers UI and storage work. It excludes TLS, account authentication, real notification delivery, remote images, large attachments and the memory cost of an active Gmail connection.

Build again from the repository root with `bash scripts/measure/prepare-window-run.sh`. The script prepares the data and app without activating it. It prints the archive location at the end. For a new run sheet, use `python3 window-results.py --prepare frames.csv` from the kit directory. Use a fresh sheet per machine and display refresh rate.

## Before recording

1. On the isolated Mac, extract the kit in a local folder outside cloud-synced storage. A file provider can add Finder metadata after extraction and cause [strict signature verification to fail](https://developer.apple.com/library/archive/qa/qa1940/_index.html). Verify the bundle with `codesign --verify --deep --strict SwiftMail-Measure.app`. Confirm the identifier and app name. This is a private development build. If Gatekeeper blocks a transferred build, build it from the local checkout on the test Mac.
2. Record the Mac model, RAM, macOS build, build ID, power state, display resolution and refresh rate. Use a fixed display rate. Keep window size and display position constant. Record cold launches after a reboot separately from fresh processes with a warm filesystem cache.
3. Open the app once to copy the seed into its container. Check that the first page shows numbered Cache subjects and that opening two adjacent threads displays the matching HTML and text. Quit fully. Pin the measurement app to that Mac's Dock. Exclude this setup launch from the returning-launch distribution.
4. Point an external high-speed camera at the physical switch and the display. Prefer a visible switch-closure indicator, a wired mouse and keyboard, and at least 240 fps. Use at least twice the fixed display refresh rate. If only button motion is visible, label the start as an estimate. Record one camera-frame interval of quantization uncertainty plus any uncertainty at the switch. Keep Instruments closed during the primary video trials.

## Half a Dock bounce

The launch goal is a usable inbox by the time the Dock icon reaches the top of its first bounce. Include the Dock and the inbox in the same recording. Mark the first peak of the icon and the first frame with populated rows and a visible selection. Press **J** immediately to confirm the selection moves.

Across the 20 launches, report how many reached a responsive inbox by that first peak. Record a disabled or indistinct animation as unmeasurable. Report the elapsed times separately. The [offscreen benchmark](benchmarks.md) cannot establish this result.

## Frame counts

Use the original capture rate, even if the player slows the footage. For each trial enter the frame of the input, the first frame showing the requested result, the capture rate and the display rate. Use `ok`, `miss`, `wrong` or `hang` in the outcome column. Keep failures in the report. Leave unattempted rows empty.

| Trial | Starting event | First visible result | Returning-user goal |
| --- | --- | --- | --- |
| 20 Dock launches | Mouse button release on the Dock icon with the process gone | Cached rows and current selection drawn. Press J immediately to verify navigation works. A splash, blank list or unresponsive selection fails. | p95 ≤500 ms |
| 100 selection changes | J or K key closure with focus on the list | Highlight moves to the expected adjacent subject. Use separate key presses. Include runs that scroll a row into view. | p95 ≤2 display frames |
| 50 warm opens | Return key closure on a previously opened thread | Correct message content is legible. A stale body or placeholder fails. Alternate plain text and HTML. | p95 ≤100 ms |

Run `python3 window-results.py frames.csv` for median, nearest-rank p95, maximum, failures and sample completeness. The script reports elapsed milliseconds as 1,000 times the difference in frame numbers divided by capture fps. Preserve the raw sheet. Report a borderline result within the camera uncertainty as inconclusive.

For a separate diagnostic pass, use Instruments App Launch, Animation Hitches or System Trace. Inspect intervals in subsystem `app.swiftmail.mac`, category `interaction`. The `launch.interactive` interval starts in app initialization and ends at inbox publication. The `nav.select` interval measures selection handling. Neither interval establishes when pixels appeared. Refer to [Apple's responsiveness guidance](https://developer.apple.com/documentation/xcode/improving-app-responsiveness).

## Whole-app memory and sustained work

Use Activity Monitor and Instruments on the isolated Mac to identify the measurement app and its attributable WebKit content, GPU and networking helpers. Verify process ownership or responsibility and compare process lifetimes as the isolated app opens and quits. Include only helpers attributable to SwiftMail. Flag shared or inaccessible processes and report a lower bound when attribution is incomplete. Keep separate numbers for the app process and the group. Never add the RSS of every WebKit process on the machine.

The kit's `window-footprint.sh` requires the explicit `--isolated` flag, the phase, the measurement app PID and any verified helper PIDs. For example, after replacing the sample PIDs, run `bash window-footprint.sh --isolated reading 1234 1240 1241`. It records a minute of physical footprint with the macOS footprint tool and leaves raw results in a new folder. Check for process turnover during sampling and repeat with updated PIDs if needed. Use [Apple's memory tools](https://developer.apple.com/documentation/xcode/gathering-information-about-memory-use) for retained objects or missing helper data.

| Phase | Workload | Record |
| --- | --- | --- |
| idle | Wait 60 seconds after launch, then sample for a minute | Group median and maximum in MiB. Aim below 200 MiB and below 1% average CPU. |
| reading | Repeatedly open HTML and plain-text messages, then return to the list | Group median and maximum. Aim below 300 MiB. |
| after200 | Complete 200 opens, return to the original list and sample | Compare with idle and note visible WebKit helpers. |
| settled | Wait another minute and repeat at the same list position | Repeat the workload to check whether retained footprint stabilizes. |

The optimized kit includes the existing optional reader benchmark. To drive the 200-open workload on the isolated Mac, quit the app, then run the following from the kit folder.

```sh
./SwiftMail-Measure.app/Contents/MacOS/SwiftMail --swiftmail-bench \
  --swiftmail-bench-opens=50 --swiftmail-bench-passes=4 --swiftmail-bench-scroll=20 \
  --swiftmail-bench-out="$HOME/Library/Containers/app.swiftmail.mac.measure/Data/Library/Application Support/window-bench.json"
```

Check that all four passes opened 50 messages and that there were no timeouts. Its internal timing and app-only resident memory are diagnostic. Keep the video and attributable footprint results separate.

## Remaining Gmail qualification

The included app cannot sign in. A future live pass needs a separate authorized disposable account and the ordinary build. No live mail is required for this kit. Verify the dynamic OAuth callback after a clean install and after reauthorization, restart with Keychain access, and compare IDLE on and off. Compare Gmail and the local mailbox across token renewal, a long sleep, a broken connection, rapid arrivals, archived mail, spam, multi-account isolation and an expired history cursor. Count missing and duplicate alerts and distinguish a planned alert from a visible system banner. Keep Apple Mail available until these checks and real-window results are recorded.
