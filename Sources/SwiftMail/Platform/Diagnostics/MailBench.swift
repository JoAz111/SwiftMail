// SPDX-License-Identifier: MIT
//
// This file implements SwiftMail's built-in performance benchmark: a debug-only, repeatable run
// that opens threads through the same store path as a click, waits for the document to be on
// screen, then scrolls the thread list one display frame at a time and counts missed frames.
// It exists so every performance change is judged against the same scene, the way a game
// ships a fixed benchmark. It compiles only into debug builds and explicit optimized bench
// builds (SWIFTMAIL_BENCH); ordinary release builds contain none of it.

#if DEBUG || SWIFTMAIL_BENCH
import AppKit
import Foundation
import OSLog

/// What the benchmark does, parsed from launch arguments. Absent unless `--swiftmail-bench`.
struct MailBenchPlan: Equatable {
    static let flag = "--swiftmail-bench"

    var opens = 20
    var passes = 2
    var scrollSeconds = 20.0
    var quitWhenDone = false
    var outputPath = "/tmp/swiftmail-bench.json"

    /// True in debug builds and in optimized bench builds; false everywhere else.
    static var isAvailable: Bool {
        #if SWIFTMAIL_BENCH
        true
        #else
        _isDebugAssertConfiguration()
        #endif
    }

    static func parse(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        isAvailable: Bool = MailBenchPlan.isAvailable
    ) -> MailBenchPlan? {
        guard isAvailable, arguments.contains(flag) else { return nil }
        var plan = MailBenchPlan()
        for argument in arguments {
            guard argument.hasPrefix(flag + "-"),
                  let equals = argument.firstIndex(of: "=")
            else {
                if argument == flag + "-quit" { plan.quitWhenDone = true }
                continue
            }
            let key = String(argument[argument.index(argument.startIndex, offsetBy: flag.count + 1)..<equals])
            let value = String(argument[argument.index(after: equals)...])
            switch key {
            case "opens": if let n = Int(value), n > 0 { plan.opens = min(n, 200) }
            case "passes": if let n = Int(value), n > 0 { plan.passes = min(n, 5) }
            case "scroll": if let s = Double(value), s >= 0 { plan.scrollSeconds = min(s, 120) }
            case "out": if !value.isEmpty { plan.outputPath = value }
            default: break
            }
        }
        return plan
    }
}

/// Summary statistics, in milliseconds.
struct MailBenchSummary: Codable, Equatable {
    var count: Int
    var p50: Double
    var p90: Double
    var max: Double

    /// Nearest-rank percentiles; an empty sample summarizes to zeros.
    static func of(_ samples: [Double]) -> MailBenchSummary {
        guard !samples.isEmpty else { return MailBenchSummary(count: 0, p50: 0, p90: 0, max: 0) }
        let sorted = samples.sorted()
        func rank(_ p: Double) -> Double {
            sorted[Swift.max(0, Int((p * Double(sorted.count)).rounded(.up)) - 1)]
        }
        return MailBenchSummary(count: sorted.count, p50: rank(0.5), p90: rank(0.9), max: sorted.last!)
    }
}

/// Frame pacing from consecutive display-link timestamps (seconds).
struct MailBenchFrames: Codable, Equatable {
    var frames: Int
    /// Frames that arrived later than 1.5 refresh intervals after the previous one.
    var hitches: Int
    /// Time spent late, in ms per second of scrolling (Apple's hitch-time ratio).
    var hitchMillisecondsPerSecond: Double
    var worstFrameMilliseconds: Double

    static func measure(timestamps: [Double], refreshInterval: Double) -> MailBenchFrames {
        guard timestamps.count > 1, refreshInterval > 0 else {
            return MailBenchFrames(frames: Swift.max(0, timestamps.count - 1), hitches: 0, hitchMillisecondsPerSecond: 0, worstFrameMilliseconds: 0)
        }
        var hitches = 0
        var late = 0.0
        var worst = 0.0
        for (previous, current) in zip(timestamps, timestamps.dropFirst()) {
            let delta = current - previous
            worst = Swift.max(worst, delta)
            if delta > refreshInterval * 1.5 {
                hitches += 1
                late += delta - refreshInterval
            }
        }
        let duration = timestamps.last! - timestamps.first!
        return MailBenchFrames(
            frames: timestamps.count - 1,
            hitches: hitches,
            hitchMillisecondsPerSecond: duration > 0 ? late * 1_000 / duration : 0,
            worstFrameMilliseconds: worst * 1_000
        )
    }
}

struct MailBenchReport: Codable {
    /// Why the run measured nothing, when it couldn't; a zeroed report must never look like a result.
    var error: String?
    var date: Date
    var threadsOpened: Int
    /// Click to document on screen, per pass (pass 1 is cold for most threads, later passes warm).
    var openPasses: [MailBenchSummary]
    /// Opens whose document never appeared within the timeout.
    var openTimeouts: Int
    var scroll: MailBenchFrames
    var residentMegabytes: Double
}

/// Signals from the render path. `AppSignposts.openDocumentPresented` calls in here, from
/// whichever thread presents, so the probe records the exact instant under a lock and the
/// runner reads it afterwards: polling granularity never enters the measurement.
enum MailBenchProbe {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var presentations = 0
    nonisolated(unsafe) private static var lastPresented: ContinuousClock.Instant?

    static func documentPresented() {
        let now = ContinuousClock.now
        lock.withLock {
            presentations += 1
            lastPresented = now
        }
    }

    static func snapshot() -> (count: Int, at: ContinuousClock.Instant?) {
        lock.withLock { (presentations, lastPresented) }
    }
}

enum MailBenchFailure {
    /// A run that opened nothing or couldn't scroll is a failed run, not a fast one.
    static func reason(threadsOpened: Int, opensMeasured: Int, scrollRequested: Bool, scrollFrames: Int) -> String? {
        if threadsOpened == 0 { return "no threads to open (signed out, empty inbox, or Keychain access denied)" }
        if opensMeasured == 0 { return "no open reached the screen" }
        if scrollRequested && scrollFrames == 0 { return "thread list scroll view not found" }
        return nil
    }
}

@MainActor
final class MailBenchRunner: NSObject {
    private static let log = Logger(subsystem: AppLog.subsystem, category: "bench")

    private let plan: MailBenchPlan
    private let store: MailStore
    private let threads: () -> [MailThread]
    private var frameTimestamps: [Double] = []
    private var refreshInterval = 1.0 / 60
    private var scrollStep: ((Double) -> Void)?

    init(plan: MailBenchPlan, store: MailStore, threads: @escaping () -> [MailThread]) {
        self.plan = plan
        self.store = store
        self.threads = threads
    }

    func run() async {
        Self.log.notice("bench: waiting for the thread list")
        var candidates: [MailThread] = []
        for _ in 0..<300 {
            candidates = threads()
            if !candidates.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Let launch prefetch settle, as it would before a person's first click.
        try? await Task.sleep(for: .seconds(2))
        candidates = Array(threads().prefix(plan.opens))

        var passes: [MailBenchSummary] = []
        var timeouts = 0
        for pass in 1...plan.passes {
            var samples: [Double] = []
            for thread in candidates {
                let before = MailBenchProbe.snapshot().count
                let start = ContinuousClock.now
                store.open(thread)
                var presentedAt: ContinuousClock.Instant?
                while ContinuousClock.now - start < .seconds(3) {
                    let probe = MailBenchProbe.snapshot()
                    if probe.count > before {
                        presentedAt = probe.at
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(2))
                }
                if let presentedAt {
                    samples.append((presentedAt - start).milliseconds)
                } else {
                    timeouts += 1
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            let summary = MailBenchSummary.of(samples)
            passes.append(summary)
            Self.log.notice("bench: open pass \(pass) p50=\(summary.p50, privacy: .public)ms p90=\(summary.p90, privacy: .public)ms max=\(summary.max, privacy: .public)ms")
            store.closeThread()
            try? await Task.sleep(for: .seconds(1))
        }

        let scroll = await scrollThreadList(seconds: plan.scrollSeconds)
        let failure = MailBenchFailure.reason(
            threadsOpened: candidates.count,
            opensMeasured: passes.reduce(0) { $0 + $1.count },
            scrollRequested: plan.scrollSeconds > 0,
            scrollFrames: scroll.frames
        )
        if let failure { Self.log.error("bench: FAILED: \(failure, privacy: .public)") }
        let report = MailBenchReport(
            error: failure,
            date: Date(),
            threadsOpened: candidates.count,
            openPasses: passes,
            openTimeouts: timeouts,
            scroll: scroll,
            residentMegabytes: Self.residentMegabytes()
        )
        write(report)
        if plan.quitWhenDone { NSApp.terminate(nil) }
    }

    // MARK: - Scrolling

    /// Scrolls the visible thread list with a display link, stepping the clip view once per
    /// frame (the same bounds change a trackpad makes), and records each frame's timestamp.
    private func scrollThreadList(seconds: Double) async -> MailBenchFrames {
        guard seconds > 0,
              let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil && $0.frame.height > 300 }),
              let content = window.contentView,
              let scrollView = Self.threadListScrollView(in: content)
        else {
            Self.log.error("bench: no thread list scroll view; skipping scroll")
            return MailBenchFrames.measure(timestamps: [], refreshInterval: 0)
        }
        let clip = scrollView.contentView
        let travel = Swift.max(0, (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height)
        guard travel > 0 else {
            return MailBenchFrames.measure(timestamps: [], refreshInterval: 0)
        }
        // Flick back and forth at up to 2,400 pt/s, slowing near each turn like momentum.
        var position = clip.bounds.origin.y
        var direction = 1.0
        var lastTime: Double?
        scrollStep = { time in
            defer { lastTime = time }
            guard let lastTime else { return }
            let dt = Swift.min(time - lastTime, 0.05)
            let phase = travel > 0 ? position / travel : 0
            let ease = 0.25 + 0.75 * sin(Double.pi * Swift.min(Swift.max(direction > 0 ? phase : 1 - phase, 0.02), 0.98))
            position += direction * 2_400 * ease * dt
            if position >= travel { position = travel; direction = -1 }
            if position <= 0 { position = 0; direction = 1 }
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: position))
            scrollView.reflectScrolledClipView(clip)
        }
        frameTimestamps = []
        let link = content.displayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        try? await Task.sleep(for: .seconds(seconds))
        link.invalidate()
        scrollStep = nil
        return MailBenchFrames.measure(timestamps: frameTimestamps, refreshInterval: refreshInterval)
    }

    @objc private func frame(_ link: CADisplayLink) {
        refreshInterval = link.targetTimestamp - link.timestamp
        frameTimestamps.append(link.timestamp)
        scrollStep?(link.timestamp)
    }

    /// The thread list is the widest visible scroll view that is not inside a web view and
    /// has content to scroll.
    private static func threadListScrollView(in root: NSView) -> NSScrollView? {
        var best: NSScrollView?
        func visit(_ view: NSView) {
            if view.isHidden || view.alphaValue < 0.01 { return }
            if NSStringFromClass(type(of: view)).hasPrefix("WK") { return }
            if let scroll = view as? NSScrollView,
               let document = scroll.documentView,
               document.frame.height > scroll.contentView.bounds.height + 1,
               scroll.frame.width > (best?.frame.width ?? 0) {
                best = scroll
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return best
    }

    // MARK: - Output

    static func residentMegabytes() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private func write(_ report: MailBenchReport) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(report).write(to: URL(fileURLWithPath: plan.outputPath), options: .atomic)
            Self.log.notice("bench: report written to \(self.plan.outputPath, privacy: .public)")
        } catch {
            Self.log.error("bench: report write failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}

private extension Duration {
    var milliseconds: Double {
        let parts = components
        return Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1e15
    }
}
#endif
