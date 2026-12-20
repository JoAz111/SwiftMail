// SPDX-License-Identifier: MIT
//
// This file contains executable tests for the built-in performance benchmark. The benchmark
// is how open latency and scroll smoothness are judged, so its parsing, statistics and frame
// accounting must be exact, and it must never activate outside an explicit debug launch.

import Foundation
import Testing
@testable import ZenMailNative

// MARK: - Plan

@Test func benchIsOffWithoutTheFlag() {
    #expect(ZenBenchPlan.parse(arguments: ["ZenMail"], isAvailable: true) == nil)
    #expect(ZenBenchPlan.parse(arguments: ["ZenMail", "--zenmail-bench-opens=5"], isAvailable: true) == nil)
}

@Test func benchNeverRunsInBuildsWithoutItEvenWithTheFlag() {
    // A shipped build must not open, mark read, and scroll a customer's mail.
    #expect(ZenBenchPlan.parse(arguments: ["ZenMail", "--zenmail-bench"], isAvailable: false) == nil)
}

@Test func benchDefaultsToTwentyOpensTwoPassesTwentySecondsOfScroll() {
    let plan = ZenBenchPlan.parse(arguments: ["ZenMail", "--zenmail-bench"], isAvailable: true)
    #expect(plan == ZenBenchPlan(opens: 20, passes: 2, scrollSeconds: 20, quitWhenDone: false, outputPath: "/tmp/zenmail-bench.json"))
}

@Test func benchReadsItsOptions() {
    let plan = ZenBenchPlan.parse(arguments: [
        "ZenMail", "--zenmail-bench", "--zenmail-bench-opens=7", "--zenmail-bench-passes=3",
        "--zenmail-bench-scroll=0", "--zenmail-bench-out=/tmp/b.json", "--zenmail-bench-quit"
    ], isAvailable: true)
    #expect(plan == ZenBenchPlan(opens: 7, passes: 3, scrollSeconds: 0, quitWhenDone: true, outputPath: "/tmp/b.json"))
}

@Test func benchIgnoresInvalidOptionsAndClampsRunaways() {
    let invalid = ZenBenchPlan.parse(arguments: [
        "ZenMail", "--zenmail-bench", "--zenmail-bench-opens=0", "--zenmail-bench-passes=x",
        "--zenmail-bench-scroll=-1", "--zenmail-bench-out="
    ], isAvailable: true)
    #expect(invalid == ZenBenchPlan())
    let huge = ZenBenchPlan.parse(arguments: [
        "ZenMail", "--zenmail-bench", "--zenmail-bench-opens=100000", "--zenmail-bench-passes=99",
        "--zenmail-bench-scroll=9999"
    ], isAvailable: true)
    #expect(huge?.opens == 200)
    #expect(huge?.passes == 5)
    #expect(huge?.scrollSeconds == 120)
}

// MARK: - Statistics

@Test func emptySampleSummarizesToZerosInsteadOfCrashing() {
    #expect(ZenBenchSummary.of([]) == ZenBenchSummary(count: 0, p50: 0, p90: 0, max: 0))
}

@Test func percentilesUseNearestRankRegardlessOfInputOrder() {
    // 1...10 shuffled: nearest-rank p50 is the 5th value, p90 the 9th.
    let summary = ZenBenchSummary.of([7, 2, 10, 1, 9, 4, 3, 8, 6, 5])
    #expect(summary == ZenBenchSummary(count: 10, p50: 5, p90: 9, max: 10))
}

@Test func singleSampleIsEveryPercentile() {
    #expect(ZenBenchSummary.of([42]) == ZenBenchSummary(count: 1, p50: 42, p90: 42, max: 42))
}

// MARK: - Frames

@Test func steadyCadenceHasNoHitches() {
    let interval = 1.0 / 120
    let timestamps = (0...120).map { Double($0) * interval }
    let frames = ZenBenchFrames.measure(timestamps: timestamps, refreshInterval: interval)
    #expect(frames.frames == 120)
    #expect(frames.hitches == 0)
    #expect(frames.hitchMillisecondsPerSecond == 0)
}

@Test func oneDroppedFrameIsOneHitchLateByOneInterval() {
    // 0, 10, 30, 40 ms at a 10 ms refresh: the 10→30 gap missed one frame.
    let frames = ZenBenchFrames.measure(timestamps: [0, 0.010, 0.030, 0.040], refreshInterval: 0.010)
    #expect(frames.frames == 3)
    #expect(frames.hitches == 1)
    #expect(abs(frames.worstFrameMilliseconds - 20) < 1e-9)
    // 10 ms late across 40 ms of scrolling = 250 ms late per second.
    #expect(abs(frames.hitchMillisecondsPerSecond - 250) < 1e-6)
}

@Test func jitterUnderHalfAFrameIsNotAHitch() {
    // Exactly 1.5 intervals is display jitter, not a missed frame.
    let frames = ZenBenchFrames.measure(timestamps: [0, 0.015, 0.025], refreshInterval: 0.010)
    #expect(frames.hitches == 0)
}

@Test func tooFewFramesMeasureAsEmpty() {
    #expect(ZenBenchFrames.measure(timestamps: [], refreshInterval: 0.01).frames == 0)
    #expect(ZenBenchFrames.measure(timestamps: [1], refreshInterval: 0.01).hitches == 0)
}

// MARK: - Probe

@Test func onlyAPresentationThatCompletesAnOpenIsCounted() {
    // A stray presentation (no open in flight) must not end the next open's timer early.
    // Signposts are process-global: close any interval an earlier test left open first.
    ZenSignposts.openDocumentPresented()
    let start = ZenBenchProbe.snapshot().count
    ZenSignposts.openDocumentPresented()
    #expect(ZenBenchProbe.snapshot().count == start)

    let before = ContinuousClock.now
    ZenSignposts.openDocument()
    ZenSignposts.openDocumentPresented()
    let probe = ZenBenchProbe.snapshot()
    #expect(probe.count == start + 1)
    #expect(probe.at.map { $0 >= before } == true)
}

// MARK: - Failure

@Test func aRunThatOpenedNothingIsAFailureNotAZeroMillisecondResult() {
    // Signed out or Keychain denied: the list is empty and every summary is zero.
    #expect(ZenBenchFailure.reason(threadsOpened: 0, opensMeasured: 0, scrollRequested: true, scrollFrames: 0) != nil)
    #expect(ZenBenchFailure.reason(threadsOpened: 20, opensMeasured: 0, scrollRequested: false, scrollFrames: 0) != nil)
}

@Test func missingScrollIsAFailureOnlyWhenScrollWasRequested() {
    #expect(ZenBenchFailure.reason(threadsOpened: 20, opensMeasured: 40, scrollRequested: true, scrollFrames: 0) != nil)
    #expect(ZenBenchFailure.reason(threadsOpened: 20, opensMeasured: 40, scrollRequested: false, scrollFrames: 0) == nil)
    #expect(ZenBenchFailure.reason(threadsOpened: 20, opensMeasured: 40, scrollRequested: true, scrollFrames: 600) == nil)
}
