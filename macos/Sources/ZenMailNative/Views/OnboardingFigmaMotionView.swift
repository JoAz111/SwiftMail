// SPDX-License-Identifier: MIT
//
// This file defines the SwiftUI Onboarding Figma Motion View surface. It owns presentation and interaction wiring for this feature; observable stores own state and engine services own persistence, network, and other side effects.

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

private struct FigmaMotionAsset: View {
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

private struct FigmaResolvedLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .tracking(1.54)
            .foregroundStyle(Color(hex: 0xC7C7CC))
            .fixedSize()
    }
}

struct WelcomeMotionState: Equatable {
    var trayScale: CGFloat
    var mailAOpacity: CGFloat
    var mailARotation: CGFloat
    var mailAX: CGFloat
    var mailAY: CGFloat
    var mailAScale: CGFloat
    var mailBOpacity: CGFloat
    var mailBRotation: CGFloat
    var mailBX: CGFloat
    var mailBY: CGFloat
    var mailBScale: CGFloat
    var mailCOpacity: CGFloat
    var mailCRotation: CGFloat
    var mailCX: CGFloat
    var mailCY: CGFloat
    var mailCScale: CGFloat
    var shieldOpacity: CGFloat
    var shieldY: CGFloat
    var shieldScale: CGFloat
    var labelOpacity: CGFloat
    var labelY: CGFloat
    var labelScale: CGFloat
}

enum WelcomeMotionTimeline {
    static let duration: TimeInterval = 3

    private static let trayScale = FigmaMotionTrack([
        .init(0, 1), .init(0.47333, 1, .overshoot),
        .init(0.52667, 1.05, .easeOut), .init(0.60667, 1), .init(1, 1),
    ])
    private static let mailAOpacity = FigmaMotionTrack([
        .init(0, 1), .init(0.3, 1, .easeIn), .init(0.4, 0), .init(1, 0),
    ])
    private static let mailARotation = FigmaMotionTrack([
        .init(0, 0.14), .init(0.06, 0.14, .easeInOut), .init(0.34, 0), .init(1, 0),
    ])
    private static let mailAX = FigmaMotionTrack([
        .init(0, 0), .init(0.06, 0, .easeInOut), .init(0.34, 279), .init(1, 279),
    ])
    private static let mailAY = FigmaMotionTrack([
        .init(0, 0), .init(0.06, 0, .easeInOut), .init(0.34, 192), .init(1, 192),
    ])
    private static let mailAScale = FigmaMotionTrack([
        .init(0, 1), .init(0.06, 1, .easeInOut), .init(0.34, 0.66), .init(1, 0.66),
    ])
    private static let mailBOpacity = FigmaMotionTrack([
        .init(0, 1), .init(0.36667, 1, .easeIn), .init(0.46667, 0), .init(1, 0),
    ])
    private static let mailBRotation = FigmaMotionTrack([
        .init(0, -0.122), .init(0.11333, -0.122, .easeInOut), .init(0.40667, 0), .init(1, 0),
    ])
    private static let mailBX = FigmaMotionTrack([
        .init(0, 0), .init(0.11333, 0, .easeInOut), .init(0.40667, -256), .init(1, -256),
    ])
    private static let mailBY = FigmaMotionTrack([
        .init(0, 0), .init(0.11333, 0, .easeInOut), .init(0.40667, 160), .init(1, 160),
    ])
    private static let mailBScale = FigmaMotionTrack([
        .init(0, 1), .init(0.11333, 1, .easeInOut), .init(0.40667, 0.66), .init(1, 0.66),
    ])
    private static let mailCOpacity = FigmaMotionTrack([
        .init(0, 1), .init(0.43333, 1, .easeIn), .init(0.53333, 0), .init(1, 0),
    ])
    private static let mailCRotation = FigmaMotionTrack([
        .init(0, -0.105), .init(0.17333, -0.105, .easeInOut), .init(0.47333, 0), .init(1, 0),
    ])
    private static let mailCX = FigmaMotionTrack([
        .init(0, 0), .init(0.17333, 0, .easeInOut), .init(0.47333, 260), .init(1, 260),
    ])
    private static let mailCY = FigmaMotionTrack([
        .init(0, 0), .init(0.17333, 0, .easeInOut), .init(0.47333, -88), .init(1, -88),
    ])
    private static let mailCScale = FigmaMotionTrack([
        .init(0, 1), .init(0.17333, 1, .easeInOut), .init(0.47333, 0.66), .init(1, 0.66),
    ])
    private static let shieldOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.46667, 0, .easeOut), .init(0.60667, 1), .init(1, 1),
    ])
    private static let shieldY = FigmaMotionTrack([
        .init(0, 18), .init(0.46667, 18, .spring), .init(0.60667, 0), .init(1, 0),
    ])
    private static let shieldScale = FigmaMotionTrack([
        .init(0, 0.58), .init(0.46667, 0.58, .overshoot), .init(0.60667, 1), .init(1, 1),
    ])
    private static let labelOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.62667, 0, .easeOut), .init(0.74667, 1), .init(1, 1),
    ])
    private static let labelY = FigmaMotionTrack([
        .init(0, 10), .init(0.62667, 10, .easeOut), .init(0.74667, 0), .init(1, 0),
    ])
    private static let labelScale = FigmaMotionTrack([
        .init(0, 0.96), .init(0.62667, 0.96, .easeOut), .init(0.74667, 1), .init(1, 1),
    ])

    static func state(at time: Double) -> WelcomeMotionState {
        WelcomeMotionState(
            trayScale: trayScale.value(at: time),
            mailAOpacity: mailAOpacity.value(at: time),
            mailARotation: mailARotation.value(at: time),
            mailAX: mailAX.value(at: time),
            mailAY: mailAY.value(at: time),
            mailAScale: mailAScale.value(at: time),
            mailBOpacity: mailBOpacity.value(at: time),
            mailBRotation: mailBRotation.value(at: time),
            mailBX: mailBX.value(at: time),
            mailBY: mailBY.value(at: time),
            mailBScale: mailBScale.value(at: time),
            mailCOpacity: mailCOpacity.value(at: time),
            mailCRotation: mailCRotation.value(at: time),
            mailCX: mailCX.value(at: time),
            mailCY: mailCY.value(at: time),
            mailCScale: mailCScale.value(at: time),
            shieldOpacity: shieldOpacity.value(at: time),
            shieldY: shieldY.value(at: time),
            shieldScale: shieldScale.value(at: time),
            labelOpacity: labelOpacity.value(at: time),
            labelY: labelY.value(at: time),
            labelScale: labelScale.value(at: time)
        )
    }
}

private struct FigmaWelcomeMotionScene: View {
    let state: WelcomeMotionState

    var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                FigmaMotionAsset(name: "welcome-tray")
                    .frame(width: 317.774, height: 174.75)
                    .offset(x: -8.887, y: 3)
            }
            .frame(width: 300, height: 156, alignment: .topLeading)
            .scaleEffect(state.trayScale)
            .offset(x: 330, y: 250)

            mail(
                name: "welcome-mail-a",
                origin: CGPoint(x: 107.376, y: 49.284),
                opacity: state.mailAOpacity,
                rotation: state.mailARotation,
                x: state.mailAX,
                y: state.mailAY,
                scale: state.mailAScale
            )
            mail(
                name: "welcome-mail-b",
                origin: CGPoint(x: 678.191, y: 59.221),
                opacity: state.mailBOpacity,
                rotation: state.mailBRotation,
                x: state.mailBX,
                y: state.mailBY,
                scale: state.mailBScale
            )
            mail(
                name: "welcome-mail-c",
                origin: CGPoint(x: 150.388, y: 310.808),
                opacity: state.mailCOpacity,
                rotation: state.mailCRotation,
                x: state.mailCX,
                y: state.mailCY,
                scale: state.mailCScale
            )

            FigmaMotionAsset(name: "welcome-shield")
                .frame(width: 104, height: 116)
                .scaleEffect(state.shieldScale)
                .opacity(state.shieldOpacity)
                .offset(x: 428, y: 112 + state.shieldY)

            FigmaResolvedLabel(text: "LOCAL PREVIEW READY")
                .scaleEffect(state.labelScale)
                .opacity(state.labelOpacity)
                .offset(x: 399, y: 440 + state.labelY)
        }
        .frame(width: 960, height: 500, alignment: .topLeading)
    }

    private func mail(
        name: String,
        origin: CGPoint,
        opacity: CGFloat,
        rotation: CGFloat,
        x: CGFloat,
        y: CGFloat,
        scale: CGFloat
    ) -> some View {
        FigmaMotionAsset(name: name)
            .frame(width: 170, height: 112)
            .scaleEffect(scale)
            .rotationEffect(.radians(Double(rotation)))
            .opacity(opacity)
            .offset(x: origin.x + x, y: origin.y + y)
    }
}

struct GoalMotionState: Equatable {
    var speedOpacity: CGFloat
    var focusOpacity: CGFloat
    var zeroOpacity: CGFloat
    var lensY: CGFloat
    var lensScale: CGFloat
    var labelOpacity: CGFloat
    var labelY: CGFloat
    var labelScale: CGFloat
}

enum GoalMotionTimeline {
    static let duration: TimeInterval = 3

    private static let speedOpacity = FigmaMotionTrack([
        .init(0, 1, .easeOut), .init(0.21333, 0.36), .init(1, 0.36),
    ])
    private static let focusOpacity = FigmaMotionTrack([
        .init(0, 0.36, .easeOut), .init(0.21333, 1, .easeOut),
        .init(0.41333, 0.36, .easeOut), .init(0.58667, 1), .init(1, 1),
    ])
    private static let zeroOpacity = FigmaMotionTrack([
        .init(0, 0.36, .easeOut), .init(0.41333, 1, .easeOut),
        .init(0.58667, 0.36), .init(1, 0.36),
    ])
    private static let lensY = FigmaMotionTrack([
        .init(0, -92), .init(0.02667, -92, .spring), .init(0.21333, 0, .spring),
        .init(0.41333, 92, .easeInOut), .init(0.58667, 0), .init(1, 0),
    ])
    private static let lensScale = FigmaMotionTrack([
        .init(0, 0.92, .overshoot), .init(0.02667, 1.05, .easeOut),
        .init(0.21333, 0.94, .overshoot), .init(0.41333, 1.03, .overshoot),
        .init(0.58667, 1), .init(1, 1),
    ])
    private static let labelOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.61333, 0, .easeOut), .init(0.74, 1), .init(1, 1),
    ])
    private static let labelY = FigmaMotionTrack([
        .init(0, 12), .init(0.61333, 12, .spring), .init(0.74, 0), .init(1, 0),
    ])
    private static let labelScale = FigmaMotionTrack([
        .init(0, 0.96), .init(0.61333, 0.96, .easeOut), .init(0.74, 1), .init(1, 1),
    ])

    static func state(at time: Double) -> GoalMotionState {
        GoalMotionState(
            speedOpacity: speedOpacity.value(at: time),
            focusOpacity: focusOpacity.value(at: time),
            zeroOpacity: zeroOpacity.value(at: time),
            lensY: lensY.value(at: time),
            lensScale: lensScale.value(at: time),
            labelOpacity: labelOpacity.value(at: time),
            labelY: labelY.value(at: time),
            labelScale: labelScale.value(at: time)
        )
    }
}

private struct FigmaGoalMotionScene: View {
    let state: GoalMotionState

    var body: some View {
        ZStack(alignment: .topLeading) {
            FigmaMotionAsset(name: "goal-lanes")
                .frame(width: 630, height: 280)
                .offset(x: 128, y: 55)

            laneLabel("SPEED", opacity: state.speedOpacity, y: 85)
            laneLabel("FOCUS", opacity: state.focusOpacity, y: 177)
            laneLabel("ZERO", opacity: state.zeroOpacity, y: 269)

            FigmaMotionAsset(name: "goal-lens")
                .frame(width: 154, height: 154)
                .scaleEffect(state.lensScale)
                .offset(x: 675, y: 113 + state.lensY)

            FigmaResolvedLabel(text: "FOCUS SELECTED  ·  CHANGE ANYTIME")
                .scaleEffect(state.labelScale)
                .opacity(state.labelOpacity)
                .offset(x: 368, y: 414 + state.labelY)
        }
        .frame(width: 960, height: 500, alignment: .topLeading)
    }

    private func laneLabel(_ text: String, opacity: CGFloat, y: CGFloat) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .tracking(1.68)
            .foregroundStyle(Color(hex: 0xC2C2C9))
            .fixedSize()
            .opacity(opacity)
            .offset(x: 150, y: y)
    }
}

struct WorkflowMotionState: Equatable {
    var secondRowOpacity: CGFloat
    var thirdRowY: CGFloat
    var activeOpacity: CGFloat
    var activeRotation: CGFloat
    var activeX: CGFloat
    var activeY: CGFloat
    var activeScale: CGFloat
    var jOpacity: CGFloat
    var jScale: CGFloat
    var eOpacity: CGFloat
    var eScale: CGFloat
    var labelOpacity: CGFloat
    var labelY: CGFloat
    var labelScale: CGFloat
}

enum WorkflowMotionTimeline {
    static let duration: TimeInterval = 3.2

    private static let secondRowOpacity = FigmaMotionTrack([
        .init(0, 1), .init(0.275, 1, .stepEnd), .init(0.28125, 0), .init(1, 0),
    ])
    private static let thirdRowY = FigmaMotionTrack([
        .init(0, 0), .init(0.31875, 0, .swiftOut), .init(0.4375, -105), .init(1, -105),
    ])
    private static let activeOpacity = FigmaMotionTrack([
        .init(0, 1), .init(0.48125, 1, .easeIn), .init(0.56875, 0), .init(1, 0),
    ])
    private static let activeRotation = FigmaMotionTrack([
        .init(0, 0), .init(0.275, 0, .easeIn), .init(0.54375, -0.14), .init(1, -0.14),
    ])
    private static let activeX = FigmaMotionTrack([
        .init(0, 0), .init(0.0625, 0, .spring), .init(0.275, 0, .easeIn),
        .init(0.54375, 588), .init(1, 588),
    ])
    private static let activeY = FigmaMotionTrack([
        .init(0, 0), .init(0.0625, 0, .spring), .init(0.275, 105, .easeIn),
        .init(0.54375, 160), .init(1, 160),
    ])
    private static let activeScale = FigmaMotionTrack([
        .init(0, 1), .init(0.275, 1, .easeInOut), .init(0.54375, 0.48), .init(1, 0.48),
    ])
    private static let jOpacity = FigmaMotionTrack([
        .init(0, 0.58, .easeOut), .init(0.10625, 1, .easeOut),
        .init(0.2375, 0.58), .init(1, 0.58),
    ])
    private static let jScale = FigmaMotionTrack([
        .init(0, 1), .init(0.075, 1, .easeIn), .init(0.13125, 0.88, .overshoot),
        .init(0.2375, 1), .init(1, 1),
    ])
    private static let eOpacity = FigmaMotionTrack([
        .init(0, 0.58), .init(0.25, 0.58, .easeOut), .init(0.3375, 1, .easeOut),
        .init(0.48125, 0.58), .init(1, 0.58),
    ])
    private static let eScale = FigmaMotionTrack([
        .init(0, 1), .init(0.29375, 1, .easeIn), .init(0.35625, 0.88, .overshoot),
        .init(0.48125, 1), .init(1, 1),
    ])
    private static let labelOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.60625, 0, .easeOut), .init(0.73125, 1), .init(1, 1),
    ])
    private static let labelY = FigmaMotionTrack([
        .init(0, 10), .init(0.60625, 10, .spring), .init(0.73125, 0), .init(1, 0),
    ])
    private static let labelScale = FigmaMotionTrack([
        .init(0, 0.96), .init(0.60625, 0.96, .easeOut), .init(0.73125, 1), .init(1, 1),
    ])

    static func state(at time: Double) -> WorkflowMotionState {
        WorkflowMotionState(
            secondRowOpacity: secondRowOpacity.value(at: time),
            thirdRowY: thirdRowY.value(at: time),
            activeOpacity: activeOpacity.value(at: time),
            activeRotation: activeRotation.value(at: time),
            activeX: activeX.value(at: time),
            activeY: activeY.value(at: time),
            activeScale: activeScale.value(at: time),
            jOpacity: jOpacity.value(at: time),
            jScale: jScale.value(at: time),
            eOpacity: eOpacity.value(at: time),
            eScale: eScale.value(at: time),
            labelOpacity: labelOpacity.value(at: time),
            labelY: labelY.value(at: time),
            labelScale: labelScale.value(at: time)
        )
    }
}

private struct FigmaWorkflowMotionScene: View {
    let state: WorkflowMotionState

    var body: some View {
        ZStack(alignment: .topLeading) {
            inboxList
                .frame(width: 392, height: 344, alignment: .topLeading)
                .clipped()
                .offset(x: 92, y: 44)

            FigmaMotionAsset(name: "workflow-active-mail")
                .frame(width: 348, height: 86)
                .scaleEffect(state.activeScale)
                .rotationEffect(.radians(Double(state.activeRotation)))
                .opacity(state.activeOpacity)
                .offset(x: 114 + state.activeX, y: 68 + state.activeY)

            FigmaMotionKeycap(
                assetName: "workflow-keycap",
                key: "J",
                size: 82,
                assetInset: 1,
                fontSize: 30
            )
            .scaleEffect(state.jScale)
            .opacity(state.jOpacity)
            .offset(x: 528, y: 92)

            FigmaMotionKeycap(
                assetName: "workflow-keycap",
                key: "E",
                size: 82,
                assetInset: 1,
                fontSize: 30
            )
            .scaleEffect(state.eScale)
            .opacity(state.eOpacity)
            .offset(x: 626, y: 92)

            FigmaResolvedLabel(text: "2 KEYS  ·  1 THREAD CLEARED")
                .scaleEffect(state.labelScale)
                .opacity(state.labelOpacity)
                .offset(x: 390, y: 440 + state.labelY)
        }
        .frame(width: 960, height: 500, alignment: .topLeading)
    }

    private var inboxList: some View {
        ZStack(alignment: .topLeading) {
            FigmaMotionAsset(name: "workflow-list-outline")
                .frame(width: 391, height: 343)
                .offset(x: 1, y: 1)

            row("workflow-row-a", y: 24, opacity: 1, offsetY: 0)
            row("workflow-row-b", y: 129, opacity: state.secondRowOpacity, offsetY: 0)
            row("workflow-row-c", y: 234, opacity: 1, offsetY: state.thirdRowY)

            detail("workflow-avatar-a", x: 37, y: 52, width: 30, height: 30, opacity: 1, offsetY: 0)
            detail("workflow-avatar-b", x: 37, y: 157, width: 30, height: 30, opacity: state.secondRowOpacity, offsetY: 0)
            detail("workflow-avatar-c", x: 37, y: 262, width: 30, height: 30, opacity: 1, offsetY: state.thirdRowY)

            detail("workflow-line-a1", x: 84, y: 52, width: 148, height: 8, opacity: 1, offsetY: 0)
            detail("workflow-line-a2", x: 84, y: 72, width: 105, height: 6, opacity: 1, offsetY: 0)
            detail("workflow-line-b1", x: 84, y: 157, width: 132, height: 8, opacity: state.secondRowOpacity, offsetY: 0)
            detail("workflow-line-b2", x: 84, y: 177, width: 122, height: 6, opacity: state.secondRowOpacity, offsetY: 0)
            detail("workflow-line-c1", x: 84, y: 262, width: 160, height: 8, opacity: 1, offsetY: state.thirdRowY)
            detail("workflow-line-c2", x: 84, y: 282, width: 94, height: 6, opacity: 1, offsetY: state.thirdRowY)
        }
    }

    private func row(
        _ name: String,
        y: CGFloat,
        opacity: CGFloat,
        offsetY: CGFloat
    ) -> some View {
        FigmaMotionAsset(name: name)
            .frame(width: 348, height: 86)
            .opacity(opacity)
            .offset(x: 22, y: y + offsetY)
    }

    private func detail(
        _ name: String,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        opacity: CGFloat,
        offsetY: CGFloat
    ) -> some View {
        FigmaMotionAsset(name: name)
            .frame(width: width, height: height)
            .opacity(opacity)
            .offset(x: x, y: y + offsetY)
    }
}

private struct FigmaMotionKeycap: View {
    let assetName: String
    let key: String
    let size: CGFloat
    let assetInset: CGFloat
    let fontSize: CGFloat

    var body: some View {
        ZStack {
            FigmaMotionAsset(name: assetName)
                .frame(
                    width: size - assetInset,
                    height: size - assetInset
                )

            Text(key)
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(Color(hex: 0x1A1A1C))
        }
        .frame(width: size, height: size)
        .clipped()
    }
}

struct AIMotionState: Equatable {
    var sourceOpacity: CGFloat
    var sourceX: CGFloat
    var sourceScale: CGFloat
    var summaryOpacity: CGFloat
    var summaryX: CGFloat
    var summaryScale: CGFloat
    var actionOpacity: CGFloat
    var actionX: CGFloat
    var actionScaleX: CGFloat
    var lockOpacity: CGFloat
    var lockRotation: CGFloat
    var lockScale: CGFloat
    var approvedOpacity: CGFloat
    var approvedY: CGFloat
    var approvedScale: CGFloat
    var labelOpacity: CGFloat
    var labelY: CGFloat
    var labelScale: CGFloat
}

enum AIMotionTimeline {
    static let duration: TimeInterval = 3.2

    private static let sourceOpacity = FigmaMotionTrack([
        .init(0, 1, .easeIn), .init(0.34375, 0.16), .init(1, 0.16),
    ])
    private static let sourceX = FigmaMotionTrack([
        .init(0, 0, .easeInOut), .init(0.34375, -82), .init(1, -82),
    ])
    private static let sourceScale = FigmaMotionTrack([
        .init(0, 1, .easeInOut), .init(0.34375, 0.78), .init(1, 0.78),
    ])
    private static let summaryOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.1375, 0, .easeOut), .init(0.3625, 1), .init(1, 1),
    ])
    private static let summaryX = FigmaMotionTrack([
        .init(0, 54), .init(0.1375, 54, .spring), .init(0.3625, 0), .init(1, 0),
    ])
    private static let summaryScale = FigmaMotionTrack([
        .init(0, 0.84), .init(0.1375, 0.84, .overshoot), .init(0.3625, 1), .init(1, 1),
    ])
    private static let actionOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.31875, 0, .easeOut), .init(0.4375, 0.9),
        .init(0.69375, 0.9, .easeIn), .init(0.78125, 0), .init(1, 0),
    ])
    private static let actionX = FigmaMotionTrack([
        .init(0, 0), .init(0.50625, 0, .easeIn), .init(0.75625, 92), .init(1, 92),
    ])
    private static let actionScaleX = FigmaMotionTrack([
        .init(0, 0.12), .init(0.31875, 0.12, .easeOut), .init(0.50625, 1), .init(1, 1),
    ])
    private static let lockOpacity = FigmaMotionTrack([
        .init(0, 1), .init(0.63125, 1, .easeIn), .init(0.73125, 0), .init(1, 0),
    ])
    private static let lockRotation = FigmaMotionTrack([
        .init(0, 0), .init(0.4875, 0, .overshoot), .init(0.54375, 0.087, .overshoot),
        .init(0.61875, 0), .init(1, 0),
    ])
    private static let lockScale = FigmaMotionTrack([
        .init(0, 1), .init(0.4875, 1, .overshoot), .init(0.54375, 1.12, .easeOut),
        .init(0.61875, 1), .init(1, 1),
    ])
    private static let approvedOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.56875, 0, .easeOut), .init(0.6875, 1), .init(1, 1),
    ])
    private static let approvedY = FigmaMotionTrack([
        .init(0, 12), .init(0.56875, 12, .spring), .init(0.6875, 0), .init(1, 0),
    ])
    private static let approvedScale = FigmaMotionTrack([
        .init(0, 0.72), .init(0.56875, 0.72, .overshoot), .init(0.6875, 1), .init(1, 1),
    ])
    private static let labelOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.7, 0, .easeOut), .init(0.80625, 1), .init(1, 1),
    ])
    private static let labelY = FigmaMotionTrack([
        .init(0, 10), .init(0.7, 10, .easeOut), .init(0.80625, 0), .init(1, 0),
    ])
    private static let labelScale = FigmaMotionTrack([
        .init(0, 0.96), .init(0.7, 0.96, .easeOut), .init(0.80625, 1), .init(1, 1),
    ])

    static func state(at time: Double) -> AIMotionState {
        AIMotionState(
            sourceOpacity: sourceOpacity.value(at: time),
            sourceX: sourceX.value(at: time),
            sourceScale: sourceScale.value(at: time),
            summaryOpacity: summaryOpacity.value(at: time),
            summaryX: summaryX.value(at: time),
            summaryScale: summaryScale.value(at: time),
            actionOpacity: actionOpacity.value(at: time),
            actionX: actionX.value(at: time),
            actionScaleX: actionScaleX.value(at: time),
            lockOpacity: lockOpacity.value(at: time),
            lockRotation: lockRotation.value(at: time),
            lockScale: lockScale.value(at: time),
            approvedOpacity: approvedOpacity.value(at: time),
            approvedY: approvedY.value(at: time),
            approvedScale: approvedScale.value(at: time),
            labelOpacity: labelOpacity.value(at: time),
            labelY: labelY.value(at: time),
            labelScale: labelScale.value(at: time)
        )
    }
}

private struct FigmaAIMotionScene: View {
    let state: AIMotionState

    var body: some View {
        ZStack(alignment: .topLeading) {
            FigmaMotionAsset(name: "ai-thread-source")
                .frame(width: 348, height: 330)
                .scaleEffect(state.sourceScale)
                .opacity(state.sourceOpacity)
                .offset(x: 88 + state.sourceX, y: 38)

            FigmaMotionAsset(name: "ai-thread-summary")
                .frame(width: 304, height: 244)
                .scaleEffect(state.summaryScale)
                .opacity(state.summaryOpacity)
                .offset(x: 466 + state.summaryX, y: 52)

            FigmaResolvedLabel(text: "CATEGORIZED  ·  SUMMARY READY")
                .scaleEffect(state.labelScale)
                .opacity(state.labelOpacity)
                .offset(x: 331, y: 460 + state.labelY)
        }
        .frame(width: 960, height: 500, alignment: .topLeading)
    }
}

struct ReadyMotionState: Equatable {
    var inboxY: CGFloat
    var inboxScale: CGFloat
    var keyOpacities: [CGFloat]
    var keyYs: [CGFloat]
    var keyScales: [CGFloat]
    var labelOpacity: CGFloat
    var labelY: CGFloat
    var labelScale: CGFloat
}

enum ReadyMotionTimeline {
    static let duration: TimeInterval = 3.2

    private static let inboxY = FigmaMotionTrack([
        .init(0, 0, .easeInOut), .init(0.1625, 10, .easeInOut),
        .init(0.2375, -8, .easeInOut), .init(0.31875, 4, .easeOut),
        .init(0.41875, 0), .init(1, 0),
    ])
    private static let inboxScale = FigmaMotionTrack([
        .init(0, 1, .easeInOut), .init(0.24375, 0.97, .overshoot),
        .init(0.41875, 1), .init(1, 1),
    ])
    private static let keyOpacityTracks = [
        FigmaMotionTrack([.init(0, 0.34), .init(0.03125, 0.34, .easeOut), .init(0.10625, 1), .init(1, 1)]),
        FigmaMotionTrack([.init(0, 0.34), .init(0.0875, 0.34, .easeOut), .init(0.1625, 1), .init(1, 1)]),
        FigmaMotionTrack([.init(0, 0.34), .init(0.14375, 0.34, .easeOut), .init(0.21875, 1), .init(1, 1)]),
        FigmaMotionTrack([.init(0, 0.34), .init(0.2, 0.34, .easeOut), .init(0.275, 1), .init(1, 1)]),
        FigmaMotionTrack([.init(0, 0.34), .init(0.25625, 0.34, .easeOut), .init(0.33125, 1), .init(1, 1)]),
    ]
    private static let keyYTracks = [
        FigmaMotionTrack([.init(0, 8), .init(0.03125, 8, .spring), .init(0.10625, 0), .init(1, 0)]),
        FigmaMotionTrack([.init(0, 8), .init(0.0875, 8, .spring), .init(0.1625, 0), .init(1, 0)]),
        FigmaMotionTrack([.init(0, 8), .init(0.14375, 8, .spring), .init(0.21875, 0), .init(1, 0)]),
        FigmaMotionTrack([.init(0, 8), .init(0.2, 8, .spring), .init(0.275, 0), .init(1, 0)]),
        FigmaMotionTrack([.init(0, 8), .init(0.25625, 8, .spring), .init(0.33125, 0), .init(1, 0)]),
    ]
    private static let keyScaleTracks = [
        FigmaMotionTrack([.init(0, 0.82), .init(0.03125, 0.82, .overshoot), .init(0.0875, 1.1, .easeOut), .init(0.15, 1), .init(1, 1)]),
        FigmaMotionTrack([.init(0, 0.82), .init(0.0875, 0.82, .overshoot), .init(0.14375, 1.1, .easeOut), .init(0.20625, 1), .init(1, 1)]),
        FigmaMotionTrack([.init(0, 0.82), .init(0.14375, 0.82, .overshoot), .init(0.2, 1.1, .easeOut), .init(0.2625, 1), .init(1, 1)]),
        FigmaMotionTrack([.init(0, 0.82), .init(0.2, 0.82, .overshoot), .init(0.25625, 1.1, .easeOut), .init(0.31875, 1), .init(1, 1)]),
        FigmaMotionTrack([.init(0, 0.82), .init(0.25625, 0.82, .overshoot), .init(0.3125, 1.1, .easeOut), .init(0.375, 1), .init(1, 1)]),
    ]
    private static let labelOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.425, 0, .easeOut), .init(0.5375, 1), .init(1, 1),
    ])
    private static let labelY = FigmaMotionTrack([
        .init(0, 10), .init(0.425, 10, .spring), .init(0.5375, 0), .init(1, 0),
    ])
    private static let labelScale = FigmaMotionTrack([
        .init(0, 0.96), .init(0.425, 0.96, .easeOut), .init(0.5375, 1), .init(1, 1),
    ])

    static func state(at time: Double) -> ReadyMotionState {
        ReadyMotionState(
            inboxY: inboxY.value(at: time),
            inboxScale: inboxScale.value(at: time),
            keyOpacities: keyOpacityTracks.map { $0.value(at: time) },
            keyYs: keyYTracks.map { $0.value(at: time) },
            keyScales: keyScaleTracks.map { $0.value(at: time) },
            labelOpacity: labelOpacity.value(at: time),
            labelY: labelY.value(at: time),
            labelScale: labelScale.value(at: time)
        )
    }
}

private struct FigmaReadyMotionScene: View {
    let state: ReadyMotionState
    private let keys = ["J", "K", "E", "H", "R"]

    var body: some View {
        ZStack(alignment: .topLeading) {
            FigmaMotionAsset(name: "ready-inbox")
                .frame(width: 360, height: 244)
                .scaleEffect(state.inboxScale)
                .offset(x: 300, y: 50 + state.inboxY)

            ForEach(keys.indices, id: \.self) { index in
                FigmaMotionKeycap(
                    assetName: "ready-keycap",
                    key: keys[index],
                    size: 66,
                    assetInset: 1,
                    fontSize: 25
                )
                .scaleEffect(state.keyScales[index])
                .opacity(state.keyOpacities[index])
                .offset(
                    x: 285 + CGFloat(index) * 82,
                    y: 334 + state.keyYs[index]
                )
            }

            FigmaResolvedLabel(text: "5 / 5  ·  READY FOR THE PRACTICE INBOX")
                .scaleEffect(state.labelScale)
                .opacity(state.labelOpacity)
                .offset(x: 350, y: 442 + state.labelY)
        }
        .frame(width: 960, height: 500, alignment: .topLeading)
    }
}
