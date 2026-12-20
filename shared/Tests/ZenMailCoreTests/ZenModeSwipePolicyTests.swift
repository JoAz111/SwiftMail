import Testing
@testable import ZenMailCore

@Suite("Zen Mode swipe policy")
struct ZenModeSwipePolicyTests {
    @Test("Direction stays undecided until movement is intentional")
    func directionLockWaitsForIntent() {
        #expect(
            ZenModeSwipePolicy.lockedAxis(
                horizontal: 6,
                vertical: 4
            ) == nil
        )
        #expect(
            ZenModeSwipePolicy.lockedAxis(
                horizontal: 14,
                vertical: 5
            ) == .horizontal
        )
        #expect(
            ZenModeSwipePolicy.lockedAxis(
                horizontal: 5,
                vertical: 14
            ) == .vertical
        )
        #expect(
            ZenModeSwipePolicy.lockedAxis(
                horizontal: 12,
                vertical: 11
            ) == nil
        )
    }

    @Test("A deliberate right drag means Done and left means Later")
    func deliberateDistanceCommitsExpectedAction() {
        #expect(
            ZenModeSwipePolicy.resolve(
                translationX: 116,
                translationY: 8,
                predictedEndX: 142,
                containerWidth: 390
            ) == .done
        )
        #expect(
            ZenModeSwipePolicy.resolve(
                translationX: -116,
                translationY: 8,
                predictedEndX: -142,
                containerWidth: 390
            ) == .later
        )
    }

    @Test("A short intentional flick commits without making swipes feel heavy")
    func intentionalFlickCommits() {
        #expect(
            ZenModeSwipePolicy.resolve(
                translationX: 44,
                translationY: 6,
                predictedEndX: 230,
                containerWidth: 390
            ) == .done
        )
        #expect(
            ZenModeSwipePolicy.resolve(
                translationX: -44,
                translationY: 6,
                predictedEndX: -230,
                containerWidth: 390
            ) == .later
        )
    }

    @Test("Vertical, tiny, and direction-reversing drags never action mail")
    func ambiguousMovementCancels() {
        #expect(
            ZenModeSwipePolicy.resolve(
                translationX: 120,
                translationY: 132,
                predictedEndX: 230,
                containerWidth: 390
            ) == .cancel
        )
        #expect(
            ZenModeSwipePolicy.resolve(
                translationX: 28,
                translationY: 2,
                predictedEndX: 260,
                containerWidth: 390
            ) == .cancel
        )
        #expect(
            ZenModeSwipePolicy.resolve(
                translationX: 46,
                translationY: 2,
                predictedEndX: -240,
                containerWidth: 390
            ) == .cancel
        )
    }
}
