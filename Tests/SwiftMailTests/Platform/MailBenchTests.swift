// SPDX-License-Identifier: MIT
// is how open latency and scroll smoothness are judged, so its parsing, statistics and frame
// accounting must be exact, and it must never activate outside an explicit debug launch.

import Foundation
import Testing
@testable import SwiftMail

// MARK: - Plan

@Test func benchIsOffWithoutTheFlag() {
    #expect(MailBenchPlan.parse(arguments: ["SwiftMail"], isAvailable: true) == nil)
    #expect(MailBenchPlan.parse(arguments: ["SwiftMail", "--swiftmail-bench-opens=5"], isAvailable: true) == nil)
}

@Test func benchNeverRunsInBuildsWithoutItEvenWithTheFlag() {
    // A shipped build must not open, mark read, and scroll a customer's mail.
    #expect(MailBenchPlan.parse(arguments: ["SwiftMail", "--swiftmail-bench"], isAvailable: false) == nil)
}

@Test func benchDefaultsToTwentyOpensTwoPassesTwentySecondsOfScroll() {
    let plan = MailBenchPlan.parse(arguments: ["SwiftMail", "--swiftmail-bench"], isAvailable: true)
    #expect(plan == MailBenchPlan(opens: 20, passes: 2, scrollSeconds: 20, quitWhenDone: false, outputPath: "/tmp/swiftmail-bench.json"))
}

@Test func benchReadsItsOptions() {
    let plan = MailBenchPlan.parse(arguments: [
        "SwiftMail", "--swiftmail-bench", "--swiftmail-bench-opens=7", "--swiftmail-bench-passes=3",
        "--swiftmail-bench-scroll=0", "--swiftmail-bench-out=/tmp/b.json", "--swiftmail-bench-quit"
    ], isAvailable: true)
    #expect(plan == MailBenchPlan(opens: 7, passes: 3, scrollSeconds: 0, quitWhenDone: true, outputPath: "/tmp/b.json"))
}

@Test func benchIgnoresInvalidOptionsAndClampsRunaways() {
    let invalid = MailBenchPlan.parse(arguments: [
        "SwiftMail", "--swiftmail-bench", "--swiftmail-bench-opens=0", "--swiftmail-bench-passes=x",
        "--swiftmail-bench-scroll=-1", "--swiftmail-bench-out="
    ], isAvailable: true)
    #expect(invalid == MailBenchPlan())
    let huge = MailBenchPlan.parse(arguments: [
        "SwiftMail", "--swiftmail-bench", "--swiftmail-bench-opens=100000", "--swiftmail-bench-passes=99",
        "--swiftmail-bench-scroll=9999"
    ], isAvailable: true)
    #expect(huge?.opens == 200)
    #expect(huge?.passes == 5)
    #expect(huge?.scrollSeconds == 120)
}

// MARK: - Statistics

@Test func emptySampleSummarizesToZerosInsteadOfCrashing() {
    #expect(MailBenchSummary.of([]) == MailBenchSummary(count: 0, p50: 0, p90: 0, max: 0))
}

@Test func percentilesUseNearestRankRegardlessOfInputOrder() {
    // 1...10 shuffled: nearest-rank p50 is the 5th value, p90 the 9th.
    let summary = MailBenchSummary.of([7, 2, 10, 1, 9, 4, 3, 8, 6, 5])
    #expect(summary == MailBenchSummary(count: 10, p50: 5, p90: 9, max: 10))
}

@Test func singleSampleIsEveryPercentile() {
    #expect(MailBenchSummary.of([42]) == MailBenchSummary(count: 1, p50: 42, p90: 42, max: 42))
}

// MARK: - Frames

@Test func steadyCadenceHasNoHitches() {
    let interval = 1.0 / 120
    let timestamps = (0...120).map { Double($0) * interval }
    let frames = MailBenchFrames.measure(timestamps: timestamps, refreshInterval: interval)
    #expect(frames.frames == 120)
    #expect(frames.hitches == 0)
    #expect(frames.hitchMillisecondsPerSecond == 0)
}

@Test func oneDroppedFrameIsOneHitchLateByOneInterval() {
    // 0, 10, 30, 40 ms at a 10 ms refresh: the 10→30 gap missed one frame.
    let frames = MailBenchFrames.measure(timestamps: [0, 0.010, 0.030, 0.040], refreshInterval: 0.010)
    #expect(frames.frames == 3)
    #expect(frames.hitches == 1)
    #expect(abs(frames.worstFrameMilliseconds - 20) < 1e-9)
    // 10 ms late across 40 ms of scrolling = 250 ms late per second.
    #expect(abs(frames.hitchMillisecondsPerSecond - 250) < 1e-6)
}

@Test func jitterUnderHalfAFrameIsNotAHitch() {
    // Exactly 1.5 intervals is display jitter, not a missed frame.
    let frames = MailBenchFrames.measure(timestamps: [0, 0.015, 0.025], refreshInterval: 0.010)
    #expect(frames.hitches == 0)
}

@Test func tooFewFramesMeasureAsEmpty() {
    #expect(MailBenchFrames.measure(timestamps: [], refreshInterval: 0.01).frames == 0)
    #expect(MailBenchFrames.measure(timestamps: [1], refreshInterval: 0.01).hitches == 0)
}

// MARK: - Probe

@Test func onlyAPresentationThatCompletesAnOpenIsCounted() {
    // A stray presentation (no open in flight) must not end the next open's timer early.
    // Signposts are process-global: close any interval an earlier test left open first.
    AppSignposts.openDocumentPresented()
    let start = MailBenchProbe.snapshot().count
    AppSignposts.openDocumentPresented()
    #expect(MailBenchProbe.snapshot().count == start)

    let before = ContinuousClock.now
    AppSignposts.openDocument()
    AppSignposts.openDocumentPresented()
    let probe = MailBenchProbe.snapshot()
    #expect(probe.count == start + 1)
    #expect(probe.at.map { $0 >= before } == true)
}

// MARK: - Failure

@Test func aRunThatOpenedNothingIsAFailureNotAZeroMillisecondResult() {
    // Signed out or Keychain denied: the list is empty and every summary is zero.
    #expect(MailBenchFailure.reason(threadsOpened: 0, opensMeasured: 0, scrollRequested: true, scrollFrames: 0) != nil)
    #expect(MailBenchFailure.reason(threadsOpened: 20, opensMeasured: 0, scrollRequested: false, scrollFrames: 0) != nil)
}

@Test func missingScrollIsAFailureOnlyWhenScrollWasRequested() {
    #expect(MailBenchFailure.reason(threadsOpened: 20, opensMeasured: 40, scrollRequested: true, scrollFrames: 0) != nil)
    #expect(MailBenchFailure.reason(threadsOpened: 20, opensMeasured: 40, scrollRequested: false, scrollFrames: 0) == nil)
    #expect(MailBenchFailure.reason(threadsOpened: 20, opensMeasured: 40, scrollRequested: true, scrollFrames: 600) == nil)
}
