import Foundation

public enum ZenModeSwipeAxis: Equatable, Sendable {
    case horizontal
    case vertical
}

public enum ZenModeSwipeDecision: Equatable, Sendable {
    case done
    case later
    case cancel
}

/// Resolves Zen Mode drags without relying on animation or view state.
///
/// The policy deliberately requires both horizontal intent and meaningful
/// travel. A quick flick may commit before crossing the full distance
/// threshold, but a tiny or diagonal movement never actions mail.
public enum ZenModeSwipePolicy {
    public static let directionLockDistance = 10.0
    public static let horizontalDominance = 1.15
    public static let minimumFlickDistance = 36.0

    public static func lockedAxis(
        horizontal: Double,
        vertical: Double
    ) -> ZenModeSwipeAxis? {
        let horizontalDistance = abs(horizontal)
        let verticalDistance = abs(vertical)

        guard hypot(horizontalDistance, verticalDistance)
                >= directionLockDistance
        else {
            return nil
        }

        if horizontalDistance >= verticalDistance * horizontalDominance {
            return .horizontal
        }

        if verticalDistance >= horizontalDistance * horizontalDominance {
            return .vertical
        }

        return nil
    }

    public static func resolve(
        translationX: Double,
        translationY: Double,
        predictedEndX: Double,
        containerWidth: Double
    ) -> ZenModeSwipeDecision {
        guard containerWidth > 0,
              lockedAxis(
                horizontal: translationX,
                vertical: translationY
              ) == .horizontal
        else {
            return .cancel
        }

        guard translationX != 0 else {
            return .cancel
        }

        let direction = translationX > 0 ? 1.0 : -1.0
        let predictedDirection = predictedEndX > 0 ? 1.0 : -1.0
        guard predictedEndX == 0 || predictedDirection == direction else {
            return .cancel
        }

        let distanceThreshold = min(
            132,
            max(84, containerWidth * 0.28)
        )
        let projectionThreshold = max(
            distanceThreshold * 1.7,
            containerWidth * 0.52
        )
        let travelledFarEnough = abs(translationX) >= distanceThreshold
        let flickedWithIntent = abs(translationX) >= minimumFlickDistance
            && abs(predictedEndX) >= projectionThreshold

        guard travelledFarEnough || flickedWithIntent else {
            return .cancel
        }

        return direction > 0 ? .done : .later
    }
}
