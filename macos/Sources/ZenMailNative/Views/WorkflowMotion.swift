// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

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
    static let labelOpacity = FigmaMotionTrack([
        .init(0, 0), .init(0.60625, 0, .easeOut), .init(0.73125, 1), .init(1, 1),
    ])
    static let labelY = FigmaMotionTrack([
        .init(0, 10), .init(0.60625, 10, .spring), .init(0.73125, 0), .init(1, 0),
    ])
    static let labelScale = FigmaMotionTrack([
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

struct FigmaWorkflowMotionScene: View {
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

struct FigmaMotionKeycap: View {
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
