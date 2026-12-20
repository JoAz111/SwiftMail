// SPDX-License-Identifier: MIT
//
// This file defines the SwiftUI Working Orb View surface. It owns presentation and interaction wiring for this feature; observable stores own state and engine services own persistence, network, and other side effects.

import AppKit
import MetalKit
import SwiftUI

/// Native Metal rendering of thinking-orbs' inline `working` state.
/// The original MIT notice is bundled at ThirdPartyNotices/thinking-orbs.txt.
struct WorkingOrbView: View {
    let isAnimating: Bool
    var size: CGFloat = 20

    @Environment(\.decorativeMotionAllowed) private var decorativeMotionAllowed
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if WorkingOrbMetalSupport.isAvailable {
                WorkingOrbMetalView(
                    isAnimating: motionIsPermitted,
                    colorScheme: colorScheme
                )
            } else {
                WorkingOrbCanvasFallback(isAnimating: motionIsPermitted)
            }
        }
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var motionIsPermitted: Bool {
        isAnimating && decorativeMotionAllowed
    }
}

enum WorkingOrbMetalSupport {
    @MainActor
    static var isAvailable: Bool {
        WorkingOrbMetalContext.shared != nil
    }
}

struct WorkingOrbDot: Equatable, Sendable {
    let center: SIMD2<Float>
    let radius: Float
    let opacity: Float
    let depth: Float
}

/// The inline preset intentionally remains tiny: three paths with ten ghost
/// dots and three moving particles each. Keeping this deterministic makes the
/// toolbar animation immediate and gives tests a stable performance contract.
enum WorkingOrbGeometry {
    static func dots(size: CGFloat, time: TimeInterval) -> [WorkingOrbDot] {
        let size = Double(size)
        guard size > 0 else { return [] }

        let tunedTime = time * 3.9
        let center = size / 2
        let radius = center * 0.82
        let radiusScale = pow(size / 300, 0.6)
        let projector = Projector(
            yaw: tunedTime * 0.12,
            tilt: 0.3,
            center: center
        )
        var dots: [WorkingOrbDot] = []
        dots.reserveCapacity(39)

        for orbit in 0..<3 {
            let h1 = hash(Double(orbit), 1.7)
            let h2 = hash(Double(orbit), 5.2)
            let h3 = hash(Double(orbit), 8.9)
            let orbitRadius = radius * (0.45 + 0.52 * h1)
            let theta = h1 * 2 * .pi
            let phi = acos(2 * h2 - 1)

            let normal = SIMD3(
                sin(phi) * cos(theta),
                cos(phi),
                sin(phi) * sin(theta)
            )
            var u = SIMD3(-normal.y, normal.x, 0.0)
            u /= max(0.000_001, length(u))
            let v = cross(normal, u)
            let speed = (0.25 + 0.55 * h3) * (h3 > 0.5 ? 1 : -1)

            for index in 0..<10 {
                let angle = (Double(index) / 10) * 2 * .pi
                let point = (u * cos(angle) + v * sin(angle)) * orbitRadius
                let projected = projector.project(point)
                let depth = (projected.z / orbitRadius + 1) / 2
                append(
                    to: &dots,
                    projected: projected,
                    radius: max(0.3, 2.16 * radiusScale),
                    white: 0.72,
                    alpha: 0.5 * (0.4 + 0.6 * depth)
                )
            }

            for particle in 0..<3 {
                let angle = tunedTime * speed
                    + (Double(particle) / 3) * 2 * .pi
                    + h2 * 6
                let point = (u * cos(angle) + v * sin(angle)) * orbitRadius
                let projected = projector.project(point)
                let depth = (projected.z / orbitRadius + 1) / 2
                append(
                    to: &dots,
                    projected: projected,
                    radius: max(0.3, (2.88 + 3.84 * depth) * radiusScale),
                    white: 0.3 - 0.22 * depth,
                    alpha: 1
                )
            }
        }

        dots.sort { $0.depth < $1.depth }
        return dots
    }

    private static func append(
        to dots: inout [WorkingOrbDot],
        projected: SIMD3<Double>,
        radius: Double,
        white: Double,
        alpha: Double
    ) {
        dots.append(WorkingOrbDot(
            center: SIMD2(Float(projected.x), Float(projected.y)),
            radius: Float(radius),
            opacity: Float(alpha * (1 - min(1, max(0, white)))),
            depth: Float(projected.z)
        ))
    }

    private static func hash(_ first: Double, _ second: Double) -> Double {
        let value = sin(first * 12.9898 + second * 78.233) * 43_758.5453
        return value - floor(value)
    }

    private static func length(_ vector: SIMD3<Double>) -> Double {
        sqrt(vector.x * vector.x + vector.y * vector.y + vector.z * vector.z)
    }

    private static func cross(_ lhs: SIMD3<Double>, _ rhs: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(
            lhs.y * rhs.z - lhs.z * rhs.y,
            lhs.z * rhs.x - lhs.x * rhs.z,
            lhs.x * rhs.y - lhs.y * rhs.x
        )
    }

    private struct Projector {
        let yaw: Double
        let tilt: Double
        let center: Double

        func project(_ point: SIMD3<Double>) -> SIMD3<Double> {
            let sinTilt = sin(tilt)
            let cosTilt = cos(tilt)
            let sinYaw = sin(yaw)
            let cosYaw = cos(yaw)
            let rotatedX = point.x * cosYaw + point.z * sinYaw
            let rotatedZ = -point.x * sinYaw + point.z * cosYaw
            let rotatedY = point.y * cosTilt - rotatedZ * sinTilt
            let depth = point.y * sinTilt + rotatedZ * cosTilt
            return SIMD3(center + rotatedX, center - rotatedY, depth)
        }
    }
}

private struct WorkingOrbGPUDot {
    var geometry: SIMD4<Float>
    var color: SIMD4<Float>
}

private struct WorkingOrbUniforms {
    var viewport: SIMD4<Float>
}

@MainActor
private final class WorkingOrbMetalContext {
    static let shared = try? WorkingOrbMetalContext()

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue()
        else { throw InitializationError.metalUnavailable }

        let library = try device.makeDefaultLibrary(bundle: .module)
        guard let vertexFunction = library.makeFunction(name: "workingOrbVertex"),
              let fragmentFunction = library.makeFunction(name: "workingOrbFragment")
        else { throw InitializationError.shaderUnavailable }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        self.device = device
        self.commandQueue = commandQueue
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
    }

    private enum InitializationError: Error {
        case metalUnavailable
        case shaderUnavailable
    }
}

private struct WorkingOrbMetalView: NSViewRepresentable {
    let isAnimating: Bool
    let colorScheme: ColorScheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MTKView {
        guard let metalContext = WorkingOrbMetalContext.shared else {
            return MTKView(frame: .zero, device: nil)
        }

        let view = MTKView(frame: .zero, device: metalContext.device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.framebufferOnly = true
        view.autoResizeDrawable = true
        view.preferredFramesPerSecond = 30
        view.enableSetNeedsDisplay = true
        view.isPaused = true
        view.wantsLayer = true
        view.layer?.isOpaque = false

        let renderer = WorkingOrbRenderer(context: metalContext)
        context.coordinator.renderer = renderer
        view.delegate = renderer
        return view
    }

    func updateNSView(_ view: MTKView, context: Context) {
        guard let renderer = context.coordinator.renderer else { return }
        renderer.foregroundColor = resolvedForegroundColor
        renderer.isAnimating = isAnimating

        view.enableSetNeedsDisplay = !isAnimating
        view.isPaused = !isAnimating
        if !isAnimating {
            view.draw()
        }
    }

    static func dismantleNSView(_ view: MTKView, coordinator: Coordinator) {
        view.isPaused = true
        view.delegate = nil
        coordinator.renderer = nil
    }

    private var resolvedForegroundColor: SIMD3<Float> {
        let appearance = NSAppearance(
            named: colorScheme == .dark ? .darkAqua : .aqua
        )
        var result = SIMD3<Float>(repeating: colorScheme == .dark ? 0.82 : 0.36)
        appearance?.performAsCurrentDrawingAppearance {
            guard let color = NSColor(ZenPalette.textSecondary).usingColorSpace(.sRGB) else { return }
            result = SIMD3(Float(color.redComponent), Float(color.greenComponent), Float(color.blueComponent))
        }
        return result
    }

    final class Coordinator {
        fileprivate var renderer: WorkingOrbRenderer?
    }
}

private final class WorkingOrbRenderer: NSObject, MTKViewDelegate {
    let context: WorkingOrbMetalContext
    var foregroundColor = SIMD3<Float>(repeating: 0.5)
    var isAnimating = false

    private let dotBuffer: MTLBuffer

    init(context: WorkingOrbMetalContext) {
        self.context = context
        dotBuffer = context.device.makeBuffer(
            length: MemoryLayout<WorkingOrbGPUDot>.stride * 64,
            options: .storageModeShared
        )!
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }

        let side = min(bounds.width, bounds.height)
        let time = isAnimating ? ProcessInfo.processInfo.systemUptime : 0.6
        let dots = WorkingOrbGeometry.dots(size: side, time: time)
        let gpuDots = dots.map { dot in
            WorkingOrbGPUDot(
                geometry: SIMD4(dot.center.x, dot.center.y, dot.radius, 0),
                color: SIMD4(foregroundColor, dot.opacity)
            )
        }
        let byteCount = gpuDots.count * MemoryLayout<WorkingOrbGPUDot>.stride
        gpuDots.withUnsafeBytes { bytes in
            guard let source = bytes.baseAddress else { return }
            dotBuffer.contents().copyMemory(from: source, byteCount: byteCount)
        }

        guard let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = context.commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)
        else { return }

        let pixelsPerPoint = max(1, view.drawableSize.width / bounds.width)
        var uniforms = WorkingOrbUniforms(viewport: SIMD4(
            Float(bounds.width),
            Float(bounds.height),
            Float(1 / pixelsPerPoint),
            0
        ))

        encoder.setRenderPipelineState(context.pipeline)
        encoder.setVertexBuffer(dotBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(
            &uniforms,
            length: MemoryLayout<WorkingOrbUniforms>.stride,
            index: 1
        )
        encoder.drawPrimitives(
            type: .triangle,
            vertexStart: 0,
            vertexCount: 6,
            instanceCount: gpuDots.count
        )
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

private struct WorkingOrbCanvasFallback: View {
    let isAnimating: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isAnimating)) { timeline in
            Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: true) { context, size in
                let time = isAnimating ? timeline.date.timeIntervalSinceReferenceDate : 0.6
                for dot in WorkingOrbGeometry.dots(size: min(size.width, size.height), time: time) {
                    let radius = CGFloat(dot.radius)
                    context.fill(
                        Path(ellipseIn: CGRect(
                            x: CGFloat(dot.center.x) - radius,
                            y: CGFloat(dot.center.y) - radius,
                            width: radius * 2,
                            height: radius * 2
                        )),
                        with: .color(ZenPalette.textSecondary.opacity(Double(dot.opacity)))
                    )
                }
            }
        }
    }
}
