// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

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
    static let labelOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.62667, 0, .easeOut), .init(0.74667, 1), .init(1, 1),
    ])
    static let labelY = FigmaMotionTrack([
        .init(0, 10), .init(0.62667, 10, .easeOut), .init(0.74667, 0), .init(1, 0),
    ])
    static let labelScale = FigmaMotionTrack([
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

struct FigmaWelcomeMotionScene: View {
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

    func mail(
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
    static let labelOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.61333, 0, .easeOut), .init(0.74, 1), .init(1, 1),
    ])
    static let labelY = FigmaMotionTrack([
        .init(0, 12), .init(0.61333, 12, .spring), .init(0.74, 0), .init(1, 0),
    ])
    static let labelScale = FigmaMotionTrack([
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

struct FigmaGoalMotionScene: View {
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
