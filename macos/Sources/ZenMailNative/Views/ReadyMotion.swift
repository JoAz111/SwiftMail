// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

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
    static let labelOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.7, 0, .easeOut), .init(0.80625, 1), .init(1, 1),
    ])
    static let labelY = FigmaMotionTrack([
        .init(0, 10), .init(0.7, 10, .easeOut), .init(0.80625, 0), .init(1, 0),
    ])
    static let labelScale = FigmaMotionTrack([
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

struct FigmaAIMotionScene: View {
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
    static let labelOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.425, 0, .easeOut), .init(0.5375, 1), .init(1, 1),
    ])
    static let labelY = FigmaMotionTrack([
        .init(0, 10), .init(0.425, 10, .spring), .init(0.5375, 0), .init(1, 0),
    ])
    static let labelScale = FigmaMotionTrack([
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

struct FigmaReadyMotionScene: View {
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
