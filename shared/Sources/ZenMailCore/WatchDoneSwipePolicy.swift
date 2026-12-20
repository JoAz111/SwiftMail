import Foundation

public enum WatchSwipeAxis: Equatable, Sendable {
    case horizontal
    case vertical
}

/// Pure directional and completion rules for the Watch Done gesture.
///
/// Keeping the decision outside SwiftUI lets vertical paging and horizontal
/// triage share the same surface without relying on gesture-recognizer timing.
public enum WatchDoneSwipePolicy {
    public static let completionThreshold = 72.0
    public static let flickProjectionThreshold = 88.0
    public static let minimumFlickTravel = 24.0
    public static let directionLockDistance = 8.0
    public static let directionDominance = 1.2
    public static let maximumReveal = 104.0

    public static func axis(
        horizontal: Double,
        vertical: Double
    ) -> WatchSwipeAxis? {
        let horizontalDistance = abs(horizontal)
        let verticalDistance = abs(vertical)

        guard hypot(horizontalDistance, verticalDistance)
                >= directionLockDistance
        else {
            return nil
        }

        if horizontalDistance >= verticalDistance * directionDominance {
            return .horizontal
        }

        if verticalDistance >= horizontalDistance * directionDominance {
            return .vertical
        }

        return nil
    }

    public static func revealOffset(
        horizontal: Double,
        vertical: Double,
        maximumReveal: Double = maximumReveal
    ) -> Double {
        guard axis(horizontal: horizontal, vertical: vertical) == .horizontal,
              horizontal < 0
        else {
            return 0
        }

        return max(-maximumReveal, horizontal)
    }

    public static func shouldComplete(
        horizontal: Double,
        vertical: Double,
        predictedHorizontal: Double,
        predictedVertical: Double,
        threshold: Double = completionThreshold
    ) -> Bool {
        guard axis(horizontal: horizontal, vertical: vertical) == .horizontal,
              axis(
                  horizontal: predictedHorizontal,
                  vertical: predictedVertical
              ) == .horizontal
        else {
            return false
        }

        let travelledFarEnough = horizontal <= -threshold
        let flickedWithIntent = horizontal <= -minimumFlickTravel
            && predictedHorizontal <= -flickProjectionThreshold

        return travelledFarEnough || flickedWithIntent
    }
}
