// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

struct OnboardingFigmaMotionView: View {
    let stepID: String
    let motionIsPermitted: Bool

    /// The whole scene is re-evaluated each tick, so the decorative loop runs
    /// at 30 fps rather than the display's full rate.
    static let frameInterval: TimeInterval = 1.0 / 30.0

    @State private var startedAt = Date()

    private var scene: OnboardingFigmaScene {
        OnboardingFigmaScene(rawValue: stepID) ?? .welcome
    }

    var body: some View {
        GeometryReader { geometry in
            let scale = min(
                geometry.size.width / OnboardingFigmaScene.designSize.width,
                geometry.size.height / OnboardingFigmaScene.designSize.height
            )

            TimelineView(.animation(
                minimumInterval: Self.frameInterval,
                paused: !motionIsPermitted
            )) { context in
                let progress = motionIsPermitted
                    ? FigmaMotionProgress.loop(
                        at: context.date,
                        from: startedAt,
                        duration: scene.duration
                    )
                    : 1

                sceneView(progress: progress)
                    .frame(
                        width: OnboardingFigmaScene.designSize.width,
                        height: OnboardingFigmaScene.designSize.height
                    )
                    .scaleEffect(max(scale, 0), anchor: .center)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
        .onAppear { startedAt = Date() }
        .onChange(of: stepID) { _, _ in startedAt = Date() }
        .onChange(of: motionIsPermitted) { _, isPermitted in
            if isPermitted { startedAt = Date() }
        }
        .clipped()
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func sceneView(progress: Double) -> some View {
        switch scene {
        case .welcome:
            FigmaWelcomeMotionScene(state: WelcomeMotionTimeline.state(at: progress))
        case .goal:
            FigmaGoalMotionScene(state: GoalMotionTimeline.state(at: progress))
        case .workflow:
            FigmaWorkflowMotionScene(state: WorkflowMotionTimeline.state(at: progress))
        case .ai:
            FigmaAIMotionScene(state: AIMotionTimeline.state(at: progress))
        case .ready:
            FigmaReadyMotionScene(state: ReadyMotionTimeline.state(at: progress))
        }
    }
}

enum OnboardingFigmaScene: String {
    case welcome
    case goal
    case workflow
    case ai
    case ready

    static let designSize = CGSize(width: 960, height: 500)

    var duration: TimeInterval {
        switch self {
        case .welcome, .goal:
            3
        case .workflow, .ai, .ready:
            3.2
        }
    }
}

enum FigmaMotionProgress {
    static func loop(at date: Date, from start: Date, duration: TimeInterval) -> Double {
        let elapsed = max(0, date.timeIntervalSince(start))
        return elapsed.truncatingRemainder(dividingBy: duration) / duration
    }
}

struct FigmaScalarFrame {
    let time: Double
    let value: CGFloat
    let curve: FigmaMotionCurve

    init(_ time: Double, _ value: CGFloat, _ curve: FigmaMotionCurve = .linear) {
        self.time = time
        self.value = value
        self.curve = curve
    }
}

struct FigmaMotionTrack {
    let frames: [FigmaScalarFrame]

    init(_ frames: [FigmaScalarFrame]) {
        self.frames = frames
    }

    func value(at time: Double) -> CGFloat {
        guard let first = frames.first else { return 0 }
        guard time > first.time else { return first.value }

        for index in 0..<(frames.count - 1) {
            let current = frames[index]
            let next = frames[index + 1]
            if abs(time - next.time) < 0.000_000_1 { return next.value }
            guard time < next.time else { continue }
            let span = next.time - current.time
            guard span > 0 else { return next.value }
            let local = (time - current.time) / span
            let eased = current.curve.apply(local)
            return current.value + (next.value - current.value) * CGFloat(eased)
        }

        return frames.last?.value ?? first.value
    }
}

enum FigmaMotionCurve {
    case linear
    case easeIn
    case easeOut
    case easeInOut
    case overshoot
    case swiftOut
    case spring
    case stepEnd

    func apply(_ progress: Double) -> Double {
        switch self {
        case .linear:
            progress
        case .easeIn:
            Self.cubicBezier(progress, x1: 0.42, y1: 0, x2: 1, y2: 1)
        case .easeOut:
            Self.cubicBezier(progress, x1: 0, y1: 0, x2: 0.58, y2: 1)
        case .easeInOut:
            Self.cubicBezier(progress, x1: 0.42, y1: 0, x2: 0.58, y2: 1)
        case .overshoot:
            Self.cubicBezier(progress, x1: 0.45, y1: 1.45, x2: 0.8, y2: 1)
        case .swiftOut:
            Self.cubicBezier(progress, x1: 0.2, y1: 0.8, x2: 0.2, y2: 1)
        case .spring:
            Self.sampled(progress, values: Self.springValues)
        case .stepEnd:
            progress < 1 ? 0 : 1
        }
    }

    private static let springValues: [Double] = [
        0, 0.03, 0.1077, 0.2165, 0.342, 0.4728, 0.6001, 0.7175,
        0.8208, 0.9077, 0.9776, 1.0307, 1.0684, 1.0925, 1.1051,
        1.1084, 1.1047, 1.096, 1.084, 1.0703, 1.0561, 1.0424,
        1.0297, 1.0187, 1.0094, 1.0019, 0.9963, 0.9923, 0.9898,
        0.9885, 0.9882, 0.9887, 0.9897, 0.991, 0.9925, 0.994,
        0.9955, 0.9969, 0.9981, 0.9991, 0.9998, 1.0004, 1.0009,
        1.0011, 1.0012, 1.0013, 1.0012, 1.0011, 1.001, 1.0008,
        1.0006,
    ]

    private static func sampled(_ progress: Double, values: [Double]) -> Double {
        let position = min(max(progress, 0), 1) * Double(values.count - 1)
        let lower = Int(floor(position))
        let upper = min(lower + 1, values.count - 1)
        let fraction = position - Double(lower)
        return values[lower] + (values[upper] - values[lower]) * fraction
    }

    private static func cubicBezier(
        _ progress: Double,
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double
    ) -> Double {
        let target = min(max(progress, 0), 1)
        var lower = 0.0
        var upper = 1.0
        var parameter = target

        for _ in 0..<12 {
            let x = bezier(parameter, control1: x1, control2: x2)
            if abs(x - target) < 0.000_001 { break }
            if x < target {
                lower = parameter
            } else {
                upper = parameter
            }
            parameter = (lower + upper) / 2
        }

        return bezier(parameter, control1: y1, control2: y2)
    }

    private static func bezier(
        _ parameter: Double,
        control1: Double,
        control2: Double
    ) -> Double {
        let inverse = 1 - parameter
        return 3 * inverse * inverse * parameter * control1
            + 3 * inverse * parameter * parameter * control2
            + parameter * parameter * parameter
    }
}

struct FigmaMotionAsset: View {
    let name: String

    private static let imageCache = NSCache<NSString, NSImage>()

    var body: some View {
        Image(nsImage: Self.image(named: name))
            .resizable()
            .interpolation(.high)
    }

    private static func image(named name: String) -> NSImage {
        let key = name as NSString
        if let cachedImage = imageCache.object(forKey: key) {
            return cachedImage
        }

        guard let url = Bundle.module.url(
            forResource: name,
            withExtension: "svg",
            subdirectory: "OnboardingMotion"
        ) ?? Bundle.module.url(forResource: name, withExtension: "svg"),
        let image = NSImage(contentsOf: url)
        else { return NSImage() }

        imageCache.setObject(image, forKey: key)
        return image
    }
}

struct FigmaResolvedLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.54)
            .foregroundStyle(Color(hex: 0xC7C7CC))
            .fixedSize()
    }
}
