import Testing
@testable import ZenMailCore

@Suite("Watch Done swipe policy")
struct WatchDoneSwipePolicyTests {
    @Test("Vertical and diagonal drags stay available for Watch paging")
    func verticalAndDiagonalDragsDoNotComplete() {
        #expect(
            WatchDoneSwipePolicy.shouldComplete(
                horizontal: -18,
                vertical: -90,
                predictedHorizontal: -82,
                predictedVertical: -130
            ) == false
        )
        #expect(
            WatchDoneSwipePolicy.shouldComplete(
                horizontal: -60,
                vertical: -60,
                predictedHorizontal: -90,
                predictedVertical: -90
            ) == false
        )
    }

    @Test("Tiny launch jitter does not steal the vertical pager")
    func tinyJitterDoesNotLockAnAxis() {
        #expect(
            WatchDoneSwipePolicy.axis(
                horizontal: -3,
                vertical: 1
            ) == nil
        )
        #expect(
            WatchDoneSwipePolicy.axis(
                horizontal: -7,
                vertical: -7
            ) == nil
        )
    }

    @Test("A short horizontal drag snaps back")
    func shortHorizontalDragDoesNotComplete() {
        #expect(
            WatchDoneSwipePolicy.shouldComplete(
                horizontal: -38,
                vertical: 4,
                predictedHorizontal: -64,
                predictedVertical: 6
            ) == false
        )
    }

    @Test("A committed left flick completes Done")
    func committedLeftFlickCompletes() {
        #expect(
            WatchDoneSwipePolicy.shouldComplete(
                horizontal: -28,
                vertical: 3,
                predictedHorizontal: -94,
                predictedVertical: 5
            )
        )
    }

    @Test("Rightward motion never reveals or completes Done")
    func rightwardMotionIsIgnored() {
        #expect(
            WatchDoneSwipePolicy.revealOffset(
                horizontal: 80,
                vertical: 2
            ) == 0
        )
        #expect(
            WatchDoneSwipePolicy.shouldComplete(
                horizontal: 80,
                vertical: 2,
                predictedHorizontal: 110,
                predictedVertical: 3
            ) == false
        )
    }

    @Test("Reveal follows horizontal drag and remains bounded")
    func revealIsBounded() {
        #expect(
            WatchDoneSwipePolicy.revealOffset(
                horizontal: -42,
                vertical: 5
            ) == -42
        )
        #expect(
            WatchDoneSwipePolicy.revealOffset(
                horizontal: -180,
                vertical: 5
            ) == -WatchDoneSwipePolicy.maximumReveal
        )
        #expect(
            WatchDoneSwipePolicy.revealOffset(
                horizontal: -20,
                vertical: -80
            ) == 0
        )
    }
}
