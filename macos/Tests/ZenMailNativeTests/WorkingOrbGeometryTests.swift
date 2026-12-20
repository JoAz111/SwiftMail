// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Working Orb Geometry Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Working orb geometry")
struct WorkingOrbGeometryTests {
    @Test func bundledMetalPipelineIsPreparedBeforeTheButtonIsClicked() throws {
        let source = try viewSource("WorkingOrbView.swift")

        #expect(source.contains("static let shared = try? WorkingOrbMetalContext()"))
        #expect(source.contains("device.makeDefaultLibrary(bundle: .module)"))
        #expect(source.contains("WorkingOrbCanvasFallback"))
    }

    @Test func inlinePresetKeepsTheToolbarRendererBoundedAndDepthSorted() {
        let dots = WorkingOrbGeometry.dots(size: 20, time: 0.6)

        #expect(dots.count == 39)
        #expect(dots.allSatisfy { $0.radius >= 0.3 })
        #expect(dots.allSatisfy { $0.opacity > 0 && $0.opacity <= 1 })
        #expect(zip(dots, dots.dropFirst()).allSatisfy { pair in
            pair.0.depth <= pair.1.depth
        })
    }

    @Test func workingStateMovesWithoutChangingItsStableDotBudget() {
        let first = WorkingOrbGeometry.dots(size: 20, time: 1.0)
        let repeated = WorkingOrbGeometry.dots(size: 20, time: 1.0)
        let advanced = WorkingOrbGeometry.dots(size: 20, time: 1.1)

        #expect(first == repeated)
        #expect(advanced.count == first.count)
        #expect(zip(first, advanced).contains { pair in
            pair.0.center != pair.1.center
        })
    }

    private func viewSource(_ filename: String) throws -> String {
        let testsURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let sourceURL = testsURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Sources/ZenMailNative/Views")
            .appending(path: filename)
        return try String(contentsOf: sourceURL, encoding: .utf8)
    }
}
