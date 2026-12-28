import SwiftUI
import UIKit
import Metal
import MetalKit
import simd
import CoreMotion
import os

// MARK: - Auto Hardware Graphics Tiering (Cached Once — Zero Per-Frame Allocations)

enum HardwareGraphicsTier: String, CaseIterable, Identifiable, Sendable {
    case auto = "Auto (Detected)"
    case high = "High (Retina)"
    case medium = "Medium (Balanced)"
    case retroPixel = "Retro Pixel (60 FPS)"

    var id: String { rawValue }

    /// Computed once at launch (never creates CMMotionManager or polls hardware per star)
    private static let cachedBaseTier: HardwareGraphicsTier = {
        #if targetEnvironment(simulator)
        return .high
        #else
        let mem = ProcessInfo.processInfo.physicalMemory
        if mem >= 7_500_000_000 { return .high }   // M-series iPad (8 GB+)
        if mem >= 3_800_000_000 { return .medium } // iPad Air / Mini
        return .retroPixel                         // Older / lower-RAM iPads
        #endif
    }()

    static func resolveEffective(selected: HardwareGraphicsTier) -> HardwareGraphicsTier {
        if selected != .auto { return selected }
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical {
            return .retroPixel
        }
        return cachedBaseTier
    }
}

// MARK: - Core Motion Gyro Parallax Sensor (20 Hz Lock-Free)

private final class GyroParallaxSensor: @unchecked Sendable {
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.drumba.gyro.parallax"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        return q
    }()

    private var lock = os_unfair_lock_s()
    private var isRunning = false
    private var hasBaseline = false
    private var baseGx: Double = 0
    private var baseGy: Double = 0
    private var smoothYaw: Double = 0
    private var smoothPitch: Double = 0

    func setEnabled(_ enabled: Bool) { if enabled { start() } else { stop() } }

    func start() {
        guard !isRunning, manager.isDeviceMotionAvailable else { return }
        isRunning = true
        os_unfair_lock_lock(&lock)
        hasBaseline = false
        smoothYaw = 0
        smoothPitch = 0
        os_unfair_lock_unlock(&lock)

        manager.deviceMotionUpdateInterval = 1.0 / 20.0
        manager.startDeviceMotionUpdates(to: queue) { [weak self] motion, _ in
            guard let self, let g = motion?.gravity else { return }
            os_unfair_lock_lock(&self.lock)
            if !self.hasBaseline {
                self.baseGx = g.x
                self.baseGy = g.y
                self.hasBaseline = true
            }
            let dx = min(max((g.y - self.baseGy) * 0.42, -0.092), 0.092)
            let dy = min(max((g.x - self.baseGx) * 0.34, -0.070), 0.070)
            self.smoothYaw = self.smoothYaw * 0.86 + dx * 0.14
            self.smoothPitch = self.smoothPitch * 0.86 + dy * 0.14
            os_unfair_lock_unlock(&self.lock)
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        manager.stopDeviceMotionUpdates()
        os_unfair_lock_lock(&lock)
        smoothYaw = 0
        smoothPitch = 0
        hasBaseline = false
        os_unfair_lock_unlock(&lock)
    }

    func readOffset() -> (yaw: Double, pitch: Double) {
        guard isRunning else { return (0, 0) }
        os_unfair_lock_lock(&lock)
        let res = (smoothYaw, smoothPitch)
        os_unfair_lock_unlock(&lock)
        return res
    }
}

// MARK: - 3D Camera Rig & Shared Projected Star Cache

private struct BackgroundDustStar {
    let x: Double
    let y: Double
    let z: Double
    let radius: CGFloat
    let alpha: Double
}

private struct ProjectedStar {
    let sampleIndex: Int
    let screenPt: CGPoint
    let depth: Double
    let scale: Double
    let isInteractive: Bool
}

private final class StarfieldCameraRig {
    var targetX: Double = 0
    var targetY: Double = 0
    var targetZ: Double = 0
    var yaw: Double = 0
    var pitch: Double = 0.56
    var camDist: Double = 2.25
    var galaxyInflation: Double = 0.0
    var panOffset: CGSize = .zero

    var goalTargetX: Double = 0
    var goalTargetY: Double = 0
    var goalTargetZ: Double = 0
    var goalYaw: Double = 0
    var goalPitch: Double = 0.56
    var goalCamDist: Double = 2.25
    var goalInflation: Double = 0.0
    var isAnimatingCamera: Bool = false

    var flareStartTime: TimeInterval = 0
    var flareTargetSampleID: UUID? = nil

    var lastTickTime: TimeInterval = 0
    var lastEdgeAuditionTime: TimeInterval = 0

    var lastProjectedStars: [ProjectedStar] = []
    var lastSunProj: (pt: CGPoint, depth: Double, scale: Double)? = nil
    var lastEffYaw: Double = 0
    var lastEffPitch: Double = 0.56

    var lastSunScreenPt: CGPoint? { lastSunProj?.pt }

    let dustStars: [BackgroundDustStar] = {
        var list: [BackgroundDustStar] = []
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func nextUnit() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 11) & 0x1FFFFF) / Double(0x1FFFFF)
        }
        for _ in 0..<110 {
            let theta = nextUnit() * Double.pi * 2.0
            let phi = (nextUnit() - 0.5) * Double.pi * 0.85
            let r = 2.6 + nextUnit() * 1.9
            list.append(BackgroundDustStar(
                x: cos(theta) * cos(phi) * r,
                y: sin(phi) * r * 0.72,
                z: sin(theta) * cos(phi) * r,
                radius: CGFloat(0.75 + nextUnit() * 1.1),
                alpha: 0.14 + nextUnit() * 0.28
            ))
        }
        return list
    }()

    func configureGoal(for galaxy: SampleGalaxy?, resetAngles: Bool = true) {
        if let g = galaxy {
            let a = g.anchor3D
            goalTargetX = Double(a.x)
            goalTargetY = Double(a.y)
            goalTargetZ = Double(a.z)
            goalCamDist = 0.76
            goalInflation = 1.0
            if resetAngles {
                goalYaw = 0.0
                goalPitch = 0.24
            }
        } else {
            goalTargetX = 0.0
            goalTargetY = 0.0
            goalTargetZ = 0.0
            goalCamDist = 2.25
            goalInflation = 0.0
            if resetAngles {
                goalYaw = 0.0
                goalPitch = 0.56
            }
        }
        panOffset = .zero
        isAnimatingCamera = true
    }

    func step(now: TimeInterval, zoomNorm: Double, isDraggingReticle: Bool, reticleNorm: CGPoint, canvasSize: CGSize) -> Bool {
        let dt = lastTickTime > 0 ? min(max(now - lastTickTime, 0.001), 0.1) : 0.041
        lastTickTime = now

        if isAnimatingCamera {
            let k = 1.0 - exp(-dt * 8.2)
            targetX += (goalTargetX - targetX) * k
            targetY += (goalTargetY - targetY) * k
            targetZ += (goalTargetZ - targetZ) * k
            yaw += (goalYaw - yaw) * k
            pitch += (goalPitch - pitch) * k
            camDist += (goalCamDist - camDist) * k
            galaxyInflation += (goalInflation - galaxyInflation) * k

            let rem = abs(goalTargetX - targetX) + abs(goalTargetZ - targetZ)
                + abs(goalYaw - yaw) + abs(goalPitch - pitch)
                + abs(goalCamDist - camDist) + abs(goalInflation - galaxyInflation)
            if rem < 0.0015 {
                targetX = goalTargetX; targetY = goalTargetY; targetZ = goalTargetZ
                yaw = goalYaw; pitch = goalPitch; camDist = goalCamDist
                galaxyInflation = goalInflation
                isAnimatingCamera = false
            }
        }

        var didPan = false
        if isDraggingReticle && zoomNorm > 0.015 && canvasSize.width > 1 && canvasSize.height > 1 {
            let margin: CGFloat = 0.14
            var vx: CGFloat = 0
            var vy: CGFloat = 0

            if reticleNorm.x < margin { vx = (margin - reticleNorm.x) / margin }
            else if reticleNorm.x > (1.0 - margin) { vx = -((reticleNorm.x - (1.0 - margin)) / margin) }
            if reticleNorm.y < margin { vy = (margin - reticleNorm.y) / margin }
            else if reticleNorm.y > (1.0 - margin) { vy = -((reticleNorm.y - (1.0 - margin)) / margin) }

            if vx != 0 || vy != 0 {
                let maxSpeed: CGFloat = 185.0
                let proposed = CGSize(width: panOffset.width + vx * maxSpeed * CGFloat(dt), height: panOffset.height + vy * maxSpeed * CGFloat(dt))
                let clamped = clampedPan(proposed, zoomNorm: zoomNorm, size: canvasSize)
                if abs(clamped.width - panOffset.width) > 0.1 || abs(clamped.height - panOffset.height) > 0.1 {
                    panOffset = clamped
                    didPan = true
                }
            }
        }
        return didPan
    }

    func clampedPan(_ offset: CGSize, zoomNorm: Double, size: CGSize) -> CGSize {
        let zoomScale = CGFloat(pow(6.0, zoomNorm))
        let maxX = max(0, size.width * (zoomScale - 1.0) * 0.52)
        let maxY = max(0, size.height * (zoomScale - 1.0) * 0.52)
        return CGSize(width: min(max(offset.width, -maxX), maxX), height: min(max(offset.height, -maxY), maxY))
    }

    func effectiveFocalAndDist(zoomNorm: Double, size: CGSize) -> (focal: Double, dist: Double) {
        let baseFocal = Double(size.width) * 0.60
        if galaxyInflation > 0.5 {
            let dolly = camDist * (1.0 - 0.62 * zoomNorm)
            let focal = baseFocal * (1.0 + 0.95 * zoomNorm)
            return (focal, max(0.22, dolly))
        } else {
            let dist = camDist * (1.0 - 0.24 * zoomNorm)
            let focal = baseFocal * pow(4.6, zoomNorm)
            return (focal, max(0.65, dist))
        }
    }

    func worldPosition(for item: SampleItem, focusedGalaxy: SampleGalaxy?) -> (x: Double, y: Double, z: Double) {
        let anchor = item.galaxy.anchor3D
        let isFocused = (focusedGalaxy == item.galaxy)
        let xzRadius: Double = isFocused ? (0.28 + 0.06 * galaxyInflation) : 0.27
        let ySpread: Double = isFocused ? (0.06 + 0.15 * galaxyInflation) : 0.065

        return (
            x: Double(anchor.x) + Double(item.normalizedX) * xzRadius,
            y: Double(anchor.y) + Double(item.normalizedY) * ySpread,
            z: Double(anchor.z) + Double(item.normalizedZ) * xzRadius
        )
    }

    func project(wx: Double, wy: Double, wz: Double, effYaw: Double, effPitch: Double, focal: Double, effDist: Double, size: CGSize) -> (pt: CGPoint, depth: Double, scale: Double)? {
        let dx = wx - targetX
        let dy = wy - targetY
        let dz = wz - targetZ

        let cosY = cos(effYaw), sinY = sin(effYaw)
        let x1 = dx * cosY + dz * sinY
        let z1 = -dx * sinY + dz * cosY

        let cosP = cos(effPitch), sinP = sin(effPitch)
        let y2 = dy * cosP - z1 * sinP
        let z2 = dy * sinP + z1 * cosP

        let depth = effDist - z2
        guard depth > 0.14 else { return nil }

        let s = focal / depth
        let sx = Double(size.width) * 0.5 + x1 * s + Double(panOffset.width)
        let sy = Double(size.height) * 0.5 - y2 * s + Double(panOffset.height)
        return (CGPoint(x: sx, y: sy), depth, s)
    }

    func projectAll(
        samples: [SampleItem],
        focusedGalaxy: SampleGalaxy?,
        effYaw: Double,
        effPitch: Double,
        zoomNorm: Double,
        size: CGSize
    ) {
        lastEffYaw = effYaw
        lastEffPitch = effPitch
        let (focal, effDist) = effectiveFocalAndDist(zoomNorm: zoomNorm, size: size)

        var projected: [ProjectedStar] = []
        projected.reserveCapacity(samples.count)

        for idx in 0..<samples.count {
            let item = samples[idx]
            let w = worldPosition(for: item, focusedGalaxy: focusedGalaxy)
            guard let p = project(wx: w.x, wy: w.y, wz: w.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: size) else { continue }
            if p.pt.x < -36 || p.pt.x > size.width + 36 || p.pt.y < -36 || p.pt.y > size.height + 36 { continue }
            let isInteractive = (focusedGalaxy == nil) || (focusedGalaxy == item.galaxy)
            projected.append(ProjectedStar(sampleIndex: idx, screenPt: p.pt, depth: p.depth, scale: p.scale, isInteractive: isInteractive))
        }

        projected.sort { $0.depth > $1.depth }
        lastProjectedStars = projected
        lastSunProj = project(wx: 0, wy: 0, wz: 0, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: size)
    }
}

// MARK: - Metal GPU Starfield Renderer (MTKView + Runtime MSL Shader + True Retro Pixel Downscaling)

private struct MetalPointVertex {
    var positionNDC: SIMD2<Float>
    var pointSizePx: Float
    var styleKind: Float   // 0 = star/dust, 1 = nebula cloud, 2 = central sun
    var color: SIMD4<Float>
    var extra: SIMD4<Float> // x = coreWhiteMix, y = haloStrength, z = glintStrength, w = 0
}

private let drumbaMetalShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct PointVertex {
    float2 positionNDC;
    float pointSizePx;
    float styleKind;
    float4 color;
    float4 extra;
};

struct VertexOut {
    float4 position [[position]];
    float pointSize [[point_size]];
    float styleKind;
    float4 color;
    float4 extra;
};

vertex VertexOut drumbaStarVertex(
    const device PointVertex* verts [[buffer(0)]],
    uint vid [[vertex_id]]
) {
    PointVertex v = verts[vid];
    VertexOut out;
    out.position = float4(v.positionNDC.x, v.positionNDC.y, 0.0, 1.0);
    out.pointSize = v.pointSizePx;
    out.styleKind = v.styleKind;
    out.color = v.color;
    out.extra = v.extra;
    return out;
}

fragment float4 drumbaStarFragment(
    VertexOut in [[stage_in]],
    float2 pc [[point_coord]]
) {
    float2 d = (pc - float2(0.5)) * 2.0;
    float r = length(d);
    if (r > 1.0) { discard_fragment(); }

    if (in.styleKind > 1.5 && in.styleKind < 2.5) {
        float core = smoothstep(0.42, 0.15, r);
        float corona = exp(-r * r * 4.0) * 0.68;
        float3 col = mix(in.color.rgb, float3(1.0, 0.99, 0.93), core);
        float a = clamp(core + corona, 0.0, 1.0) * in.color.a;
        return float4(col * a, a);
    }

    if (in.styleKind > 0.5 && in.styleKind < 1.5) {
        float cloud = exp(-r * r * 3.8);
        float a = cloud * in.color.a;
        return float4(in.color.rgb * a, a);
    }

    float halo = exp(-r * r * 6.8) * in.extra.y;
    float body = smoothstep(0.36, 0.16, r);
    float innerWhite = smoothstep(0.20, 0.04, r) * in.extra.x;

    float glint = 0.0;
    if (in.extra.z > 0.01) {
        float ax = exp(-abs(d.y) * 16.0) * smoothstep(1.0, 0.05, abs(d.x));
        float ay = exp(-abs(d.x) * 16.0) * smoothstep(1.0, 0.05, abs(d.y));
        glint = max(ax, ay) * in.extra.z;
    }

    float3 col = mix(in.color.rgb, float3(1.0, 1.0, 1.0), clamp(innerWhite + glint, 0.0, 1.0));
    float a = clamp(max(body, halo) + glint * 0.85, 0.0, 1.0) * in.color.a;
    return float4(col * a, a);
}
"""

private struct ConstellationMetalCanvas: UIViewRepresentable {
    let camera: StarfieldCameraRig
    let gyro: GyroParallaxSensor
    let samples: [SampleItem]
    let selectedSampleID: UUID?
    let focusedGalaxy: SampleGalaxy?
    let effectiveTier: HardwareGraphicsTier
    let zoomNorm: Double
    let isDraggingReticle: Bool
    let reticleNorm: CGPoint
    let onAuditionSample: (SampleItem, Bool) -> Void
    let onMetalFailed: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(camera: camera, gyro: gyro, onAuditionSample: onAuditionSample, onMetalFailed: onMetalFailed)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.isOpaque = false
        view.backgroundColor = .clear
        view.layer.isOpaque = false
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.colorPixelFormat = .bgra8Unorm
        view.autoResizeDrawable = false
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.preferredFramesPerSecond = 60

        UserDefaults.standard.set(true, forKey: "drumba.crash_sentinel.metal_init_active")

        if let device = MTLCreateSystemDefaultDevice() {
            view.device = device
            context.coordinator.setupMetal(device: device, pixelFormat: view.colorPixelFormat)
        } else {
            DispatchQueue.main.async { onMetalFailed() }
        }
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        let c = context.coordinator
        c.samples = samples
        c.selectedSampleID = selectedSampleID
        c.focusedGalaxy = focusedGalaxy
        c.effectiveTier = effectiveTier
        c.zoomNorm = zoomNorm
        c.isDraggingReticle = isDraggingReticle
        c.reticleNorm = reticleNorm
        c.onAuditionSample = onAuditionSample

        let scale: CGFloat
        switch effectiveTier {
        case .retroPixel:
            scale = 0.42
            uiView.layer.magnificationFilter = .nearest
            uiView.layer.minificationFilter = .nearest
        case .medium:
            scale = max(1.0, UIScreen.main.scale * 0.62)
            uiView.layer.magnificationFilter = .linear
            uiView.layer.minificationFilter = .linear
        case .high, .auto:
            scale = UIScreen.main.scale
            uiView.layer.magnificationFilter = .linear
            uiView.layer.minificationFilter = .linear
        }

        let bounds = uiView.bounds.size
        if bounds.width > 1 && bounds.height > 1 {
            let targetW = max(64, floor(bounds.width * scale))
            let targetH = max(64, floor(bounds.height * scale))
            if abs(uiView.drawableSize.width - targetW) > 0.5 || abs(uiView.drawableSize.height - targetH) > 0.5 {
                uiView.drawableSize = CGSize(width: targetW, height: targetH)
            }
        }
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        let camera: StarfieldCameraRig
        let gyro: GyroParallaxSensor
        var samples: [SampleItem] = []
        var selectedSampleID: UUID? = nil
        var focusedGalaxy: SampleGalaxy? = nil
        var effectiveTier: HardwareGraphicsTier = .high
        var zoomNorm: Double = 0
        var isDraggingReticle: Bool = false
        var reticleNorm: CGPoint = CGPoint(x: 0.34, y: 0.58)
        var onAuditionSample: (SampleItem, Bool) -> Void
        let onMetalFailed: () -> Void

        private var device: MTLDevice?
        private var commandQueue: MTLCommandQueue?
        private var pipelineState: MTLRenderPipelineState?
        private var vertexBuffer: MTLBuffer?
        private var vertexCapacity: Int = 0
        private var vertices: [MetalPointVertex] = []
        private var cleanFrameCount: Int = 0

        init(
            camera: StarfieldCameraRig,
            gyro: GyroParallaxSensor,
            onAuditionSample: @escaping (SampleItem, Bool) -> Void,
            onMetalFailed: @escaping () -> Void
        ) {
            self.camera = camera
            self.gyro = gyro
            self.onAuditionSample = onAuditionSample
            self.onMetalFailed = onMetalFailed
            super.init()
        }

        func setupMetal(device: MTLDevice, pixelFormat: MTLPixelFormat) {
            self.device = device
            self.commandQueue = device.makeCommandQueue()

            do {
                let library = try device.makeLibrary(source: drumbaMetalShaderSource, options: nil)
                guard let vFunc = library.makeFunction(name: "drumbaStarVertex"),
                      let fFunc = library.makeFunction(name: "drumbaStarFragment") else {
                    DispatchQueue.main.async { self.onMetalFailed() }
                    return
                }
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = vFunc
                desc.fragmentFunction = fFunc
                desc.colorAttachments[0].pixelFormat = pixelFormat
                desc.colorAttachments[0].isBlendingEnabled = true
                desc.colorAttachments[0].rgbBlendOperation = .add
                desc.colorAttachments[0].alphaBlendOperation = .add
                desc.colorAttachments[0].sourceRGBBlendFactor = .one
                desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                desc.colorAttachments[0].sourceAlphaBlendFactor = .one
                desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

                self.pipelineState = try device.makeRenderPipelineState(descriptor: desc)
            } catch {
                DispatchQueue.main.async { self.onMetalFailed() }
            }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let device = device,
                  let queue = commandQueue,
                  let pipeline = pipelineState,
                  let drawable = view.currentDrawable,
                  let passDesc = view.currentRenderPassDescriptor else { return }

            let viewSize = view.bounds.size
            guard viewSize.width > 1, viewSize.height > 1 else { return }

            let drawableW = Float(view.drawableSize.width)
            let drawableScale = Float(view.drawableSize.width / max(viewSize.width, 1))
            let now = Date().timeIntervalSinceReferenceDate

            let didEdgePan = camera.step(
                now: now,
                zoomNorm: zoomNorm,
                isDraggingReticle: isDraggingReticle,
                reticleNorm: reticleNorm,
                canvasSize: viewSize
            )
            let gyroOff = gyro.readOffset()
            let effYaw = camera.yaw + gyroOff.yaw
            let effPitch = camera.pitch + gyroOff.pitch

            camera.projectAll(
                samples: samples,
                focusedGalaxy: focusedGalaxy,
                effYaw: effYaw,
                effPitch: effPitch,
                zoomNorm: zoomNorm,
                size: viewSize
            )

            if didEdgePan && isDraggingReticle && (now - camera.lastEdgeAuditionTime >= 0.075) {
                let probe = CGPoint(x: reticleNorm.x * viewSize.width, y: reticleNorm.y * viewSize.height)
                var bestIdx: Int? = nil
                var bestDistSq: CGFloat = 38 * 38
                for p in camera.lastProjectedStars where p.isInteractive {
                    let dx = p.screenPt.x - probe.x
                    let dy = p.screenPt.y - probe.y
                    let dSq = dx * dx + dy * dy
                    if dSq < bestDistSq {
                        bestDistSq = dSq
                        bestIdx = p.sampleIndex
                    }
                }
                if let idx = bestIdx, idx < samples.count, samples[idx].id != selectedSampleID {
                    camera.lastEdgeAuditionTime = now
                    let candidate = samples[idx]
                    DispatchQueue.main.async { self.onAuditionSample(candidate, false) }
                }
            }

            let invW = Float(2.0 / viewSize.width)
            let invH = Float(2.0 / viewSize.height)
            @inline(__always)
            func toNDC(_ pt: CGPoint) -> SIMD2<Float> {
                SIMD2<Float>(Float(pt.x) * invW - 1.0, 1.0 - Float(pt.y) * invH)
            }

            vertices.removeAll(keepingCapacity: true)
            let (focal, effDist) = camera.effectiveFocalAndDist(zoomNorm: zoomNorm, size: viewSize)
            let isShipView = (focusedGalaxy != nil)
            let isRetro = (effectiveTier == .retroPixel)

            // 1. Deep-space dust stars
            for dust in camera.dustStars {
                if let dp = camera.project(
                    wx: dust.x, wy: dust.y, wz: dust.z,
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal * 0.72, effDist: effDist + 1.2,
                    size: viewSize
                ) {
                    if dp.pt.x < -10 || dp.pt.x > viewSize.width + 10 || dp.pt.y < -10 || dp.pt.y > viewSize.height + 10 { continue }
                    let px = max(isRetro ? 1.5 : 2.0, Float(dust.radius * 3.0) * drawableScale)
                    vertices.append(MetalPointVertex(
                        positionNDC: toNDC(dp.pt),
                        pointSizePx: px,
                        styleKind: 0,
                        color: SIMD4<Float>(1, 1, 1, Float(dust.alpha)),
                        extra: SIMD4<Float>(0.9, 0.0, 0.0, 0)
                    ))
                }
            }

            // 2. Layered NASA Nebula Gas Clouds
            for galaxy in SampleGalaxy.allCases {
                let a = galaxy.anchor3D
                guard let gp = camera.project(
                    wx: Double(a.x), wy: Double(a.y), wz: Double(a.z),
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal, effDist: effDist,
                    size: viewSize
                ) else { continue }

                let isDimmed = isShipView && (focusedGalaxy != galaxy)
                let nebR = min(max(Float(gp.scale * 0.36), 54), 220)
                let outer = galaxy.outerRGB
                let mid = galaxy.midRGB

                vertices.append(MetalPointVertex(
                    positionNDC: toNDC(gp.pt),
                    pointSizePx: min(nebR * 2.0 * drawableScale, 420.0),
                    styleKind: 1,
                    color: SIMD4<Float>(outer.0, outer.1, outer.2, isDimmed ? 0.025 : 0.13),
                    extra: .zero
                ))

                if !isRetro {
                    let offPt = CGPoint(x: gp.pt.x + gp.scale * 0.05, y: gp.pt.y - gp.scale * 0.025)
                    vertices.append(MetalPointVertex(
                        positionNDC: toNDC(offPt),
                        pointSizePx: min(nebR * 1.35 * drawableScale, 360.0),
                        styleKind: 1,
                        color: SIMD4<Float>(mid.0, mid.1, mid.2, isDimmed ? 0.02 : 0.15),
                        extra: .zero
                    ))
                }
            }

            // 3. Back-to-front 3D Stars interleaved with Central Sun
            let sunProj = camera.lastSunProj
            let sunDepth = sunProj?.depth ?? -999.0
            var sunDrawn = false
            let densityScale: Float = samples.count > 1200 ? 0.76 : (samples.count > 500 ? 0.88 : 1.0)
            let refDepth = isShipView ? 0.72 : 2.20

            func appendSun(_ sp: (pt: CGPoint, depth: Double, scale: Double)) {
                let pulse = Float(1.0 + 0.045 * sin(now * 1.9))
                let coreR = min(max(Float(sp.scale * 0.068) * pulse, isShipView ? 9.0 : 14.0), 24.0)
                let spritePx = min(coreR * 5.2 * drawableScale, 220.0)
                vertices.append(MetalPointVertex(
                    positionNDC: toNDC(sp.pt),
                    pointSizePx: max(spritePx, 6.0),
                    styleKind: 2,
                    color: SIMD4<Float>(1.0, 0.78, 0.34, 1.0),
                    extra: .zero
                ))
            }

            for p in camera.lastProjectedStars {
                if !sunDrawn, let sp = sunProj, p.depth < sunDepth {
                    appendSun(sp)
                    sunDrawn = true
                }

                let item = samples[p.sampleIndex]
                let isSelected = (item.id == selectedSampleID)
                let isDimmed = !p.isInteractive

                let depthRatio = Float(min(max(refDepth / p.depth, 0.45), 1.85))
                let depthAlpha = Float(min(max(0.34 + 0.66 * (refDepth / p.depth), 0.28), 1.0)) * (isDimmed ? 0.28 : 1.0)

                let baseDot: Float = isSelected
                    ? 4.4
                    : ((isShipView ? 2.2 : 1.7) * depthRatio * densityScale)
                let dotR = min(max(baseDot, 1.0), isSelected ? 4.8 : 4.2)

                let w = item.traditionalWildScore
                let rgb = w < 0.35 ? item.galaxy.coreRGB : (w < 0.70 ? item.galaxy.midRGB : item.galaxy.outerRGB)

                let glintWave = sin(now * 2.5 + Double(p.sampleIndex) * 2.17)
                let glintStrength: Float = {
                    if isSelected { return 0.95 }
                    if !isDimmed && !isRetro && p.sampleIndex % 17 == 0 && glintWave > 0.78 {
                        return Float((glintWave - 0.78) / 0.22) * 0.82
                    }
                    return 0.0
                }()

                let spriteRadiusPts = isSelected ? 15.0 : (glintStrength > 0.01 ? max(dotR * 3.2, 8.5) : dotR * 2.6)
                let spritePx = min(max(spriteRadiusPts * 2.0 * drawableScale, isRetro ? 2.0 : 3.0), min(drawableW * 0.25, 160.0))
                let whiteMix: Float = isSelected ? 0.95 : (dotR >= 2.2 && !isDimmed ? 0.65 : 0.15)
                let haloAmt: Float = isSelected ? 0.62 : (isRetro ? 0.15 : 0.28)

                vertices.append(MetalPointVertex(
                    positionNDC: toNDC(p.screenPt),
                    pointSizePx: spritePx,
                    styleKind: 0,
                    color: SIMD4<Float>(rgb.0, rgb.1, rgb.2, depthAlpha),
                    extra: SIMD4<Float>(whiteMix, haloAmt, glintStrength, 0)
                ))
            }

            if !sunDrawn, let sp = sunProj {
                appendSun(sp)
            }

            guard let cmdBuf = queue.makeCommandBuffer(),
                  let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) else { return }

            if !vertices.isEmpty {
                let needed = vertices.count
                if vertexBuffer == nil || vertexCapacity < needed {
                    let allocCount = max(needed, 2048)
                    vertexBuffer = device.makeBuffer(length: allocCount * MemoryLayout<MetalPointVertex>.stride, options: .storageModeShared)
                    vertexCapacity = allocCount
                }
                if let vb = vertexBuffer {
                    vertices.withUnsafeBytes { raw in
                        if let base = raw.baseAddress {
                            memcpy(vb.contents(), base, raw.count)
                        }
                    }
                    encoder.setRenderPipelineState(pipeline)
                    encoder.setVertexBuffer(vb, offset: 0, index: 0)
                    encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: vertices.count)
                }
            }

            encoder.endEncoding()
            cmdBuf.present(drawable)
            cmdBuf.commit()

            if cleanFrameCount < 25 {
                cleanFrameCount += 1
                if cleanFrameCount == 25 {
                    UserDefaults.standard.set(false, forKey: "drumba.crash_sentinel.metal_init_active")
                }
            }
        }
    }
}

// MARK: - Two-View 3D Constellation Starfield (Optimized Canvas + Temporary MTKView Preview Toggle)

struct ConstellationStarfieldView: View {
    let samples: [SampleItem]
    let libraryRevision: Int
    let selectedSample: SampleItem?
    @Binding var focusedGalaxy: SampleGalaxy?
    let gyroEnabled: Bool
    let sunPulseTrigger: UUID
    let selectedTier: HardwareGraphicsTier
    @Binding var useMetalPreview: Bool
    @Binding var previewRetroPixel: Bool

    let hasLinkedFolders: Bool
    let isScanning: Bool
    let scanProgress: Double
    let scanStatusText: String

    let onAuditionSample: (SampleItem, Bool) -> Void
    let onTriggerSunRandom: () -> Void
    let onRequestLinkFolder: () -> Void

    @State private var camera = StarfieldCameraRig()
    @State private var gyro = GyroParallaxSensor()
    @State private var galaxyCounts: [SampleGalaxy: Int] = [:]

    @State private var zoomNorm: Double = 0.0
    @State private var pinchBaseNorm: Double = 0.0

    @State private var reticleNorm: CGPoint = CGPoint(x: 0.34, y: 0.58)
    @State private var isDraggingReticle: Bool = false
    @State private var reticleDragStartNorm: CGPoint = .zero
    @State private var lastScrubAuditionTime: TimeInterval = 0

    @State private var isOrbitingCamera: Bool = false
    @State private var orbitStartYaw: Double = 0
    @State private var orbitStartPitch: Double = 0

    private let maxZoomFactor: Double = 6.0
    private let handleOffset = CGSize(width: 28, height: 28)
    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    private var effectiveTier: HardwareGraphicsTier {
        if useMetalPreview && previewRetroPixel { return .retroPixel }
        return HardwareGraphicsTier.resolveEffective(selected: selectedTier)
    }

    private var displayedZoomFactor: Double {
        pow(maxZoomFactor, zoomNorm)
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let reticlePt = CGPoint(x: reticleNorm.x * size.width, y: reticleNorm.y * size.height)

            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.02, green: 0.022, blue: 0.032),
                        Color(red: 0.032, green: 0.036, blue: 0.052),
                        Color(red: 0.018, green: 0.02, blue: 0.03)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if useMetalPreview {
                    // Real Metal GPU 60 FPS Renderer (MTKView)
                    ConstellationMetalCanvas(
                        camera: camera,
                        gyro: gyro,
                        samples: samples,
                        selectedSampleID: selectedSample?.id,
                        focusedGalaxy: focusedGalaxy,
                        effectiveTier: effectiveTier,
                        zoomNorm: zoomNorm,
                        isDraggingReticle: isDraggingReticle,
                        reticleNorm: reticleNorm,
                        onAuditionSample: onAuditionSample,
                        onMetalFailed: { useMetalPreview = false }
                    )
                    .allowsHitTesting(false)

                    // Lightweight 20 FPS HUD Layer (Labels + Sun Flare + Compass + Floating Card)
                    TimelineView(.periodic(from: .now, by: 1.0 / 20.0)) { timeline in
                        let now = timeline.date.timeIntervalSinceReferenceDate
                        ZStack {
                            metalHudCanvas(size: size, time: now)
                            floatingSampleOverlay(size: size)
                        }
                    }
                    .allowsHitTesting(false)
                } else {
                    // Option A: Heavily Optimized SwiftUI Canvas (Zero Per-Star Gradients, Zero Drag @State Churn)
                    TimelineView(.periodic(from: .now, by: 1.0 / 24.0)) { timeline in
                        let now = timeline.date.timeIntervalSinceReferenceDate
                        let didEdgePan = camera.step(
                            now: now,
                            zoomNorm: zoomNorm,
                            isDraggingReticle: isDraggingReticle,
                            reticleNorm: reticleNorm,
                            canvasSize: size
                        )
                        let gyroOff = gyro.readOffset()
                        let effYaw = camera.yaw + gyroOff.yaw
                        let effPitch = camera.pitch + gyroOff.pitch
                        let tier = effectiveTier

                        ZStack {
                            optimizedStarfieldCanvas(
                                size: size,
                                time: now,
                                effYaw: effYaw,
                                effPitch: effPitch,
                                tier: tier,
                                didEdgePan: didEdgePan
                            )
                            floatingSampleOverlay(size: size)
                        }
                    }
                    .allowsHitTesting(false)
                }

                if !hasLinkedFolders && !isScanning {
                    emptyLibraryOverlay
                } else if samples.isEmpty && !isScanning {
                    noMatchesOverlay
                }

                if !samples.isEmpty {
                    panHandleReticle(at: reticlePt, size: size)
                }

                // Top Bar: Centered Galaxy Picker + Top-Right Temporary MTKView Preview Switch
                VStack {
                    ZStack {
                        galaxyPickerBar
                        HStack {
                            Spacer()
                            tempRendererToggleBar
                                .padding(.trailing, 10)
                        }
                    }
                    .padding(.top, 9)

                    if isScanning {
                        scanBanner
                            .padding(.top, 4)
                    }
                    Spacer()
                }

                // Left-Edge Vertical Relative Logarithmic Zoom Rail
                HStack {
                    zoomSliderRail
                        .padding(.leading, 10)
                    Spacer()
                }

                // Transparent Tap Zone Over Bottom Compass Arc to Re-Center 0°
                VStack {
                    Spacer()
                    Color.clear
                        .frame(width: 260, height: 34)
                        .contentShape(Rectangle())
                        .onTapGesture { resetCameraOrientation() }
                        .padding(.bottom, 2)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(
                SpatialTapGesture()
                    .onEnded { value in
                        let pt = value.location

                        if let sunPt = camera.lastSunScreenPt, hypot(pt.x - sunPt.x, pt.y - sunPt.y) <= 32, !samples.isEmpty {
                            onTriggerSunRandom()
                            return
                        }

                        guard !samples.isEmpty else { return }
                        if let nearest = findNearestProjectedSample(to: pt, maxDist: 48) {
                            reticleNorm = CGPoint(
                                x: min(max(nearest.screenPt.x / max(size.width, 1), 0.05), 0.95),
                                y: min(max(nearest.screenPt.y / max(size.height, 1), 0.07), 0.93)
                            )
                            onAuditionSample(samples[nearest.sampleIndex], true)
                        }
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 2).onEnded { resetCameraOrientation() }
            )
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { drag in
                        guard !isDraggingReticle else { return }
                        if !isOrbitingCamera {
                            isOrbitingCamera = true
                            camera.isAnimatingCamera = false
                            orbitStartYaw = camera.yaw
                            orbitStartPitch = camera.pitch
                        }
                        let yawDelta = Double(drag.translation.width) / max(Double(size.width) * 0.42, 120.0) * (Double.pi * 0.5)
                        let pitchDelta = Double(drag.translation.height) / max(Double(size.height) * 0.55, 120.0) * 0.85

                        let clampedYaw = min(max(orbitStartYaw + yawDelta, -Double.pi * 0.5), Double.pi * 0.5)
                        let minP: Double = focusedGalaxy == nil ? 0.18 : -0.45
                        let maxP: Double = focusedGalaxy == nil ? 1.15 : 0.85
                        let clampedPitch = min(max(orbitStartPitch + pitchDelta, minP), maxP)

                        // Mutate camera rig directly — ZERO @State updates during drag!
                        camera.yaw = clampedYaw
                        camera.pitch = clampedPitch
                        camera.goalYaw = clampedYaw
                        camera.goalPitch = clampedPitch
                    }
                    .onEnded { _ in isOrbitingCamera = false }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        let deltaNorm = log(max(Double(value), 0.1)) / log(maxZoomFactor) * 0.65
                        let next = min(max(pinchBaseNorm + deltaNorm, 0.0), 1.0)
                        zoomNorm = next
                        camera.panOffset = camera.clampedPan(camera.panOffset, zoomNorm: next, size: size)
                    }
                    .onEnded { _ in pinchBaseNorm = zoomNorm }
            )
            .onChange(of: focusedGalaxy) { _, newGalaxy in
                zoomNorm = 0.0
                pinchBaseNorm = 0.0
                camera.configureGoal(for: newGalaxy, resetAngles: true)
            }
            .onChange(of: sunPulseTrigger) { _, _ in
                camera.flareStartTime = Date().timeIntervalSinceReferenceDate
                camera.flareTargetSampleID = selectedSample?.id
                if let active = selectedSample,
                   let match = camera.lastProjectedStars.first(where: { $0.sampleIndex < samples.count && samples[$0.sampleIndex].id == active.id }) {
                    withAnimation(.easeOut(duration: 0.18)) {
                        reticleNorm = CGPoint(
                            x: min(max(match.screenPt.x / max(size.width, 1), 0.06), 0.94),
                            y: min(max(match.screenPt.y / max(size.height, 1), 0.08), 0.92)
                        )
                    }
                }
            }
            .onChange(of: selectedSample?.id) { _, newID in
                if camera.flareTargetSampleID == nil && Date().timeIntervalSinceReferenceDate - camera.flareStartTime < 0.25 {
                    camera.flareTargetSampleID = newID
                }
                guard !isDraggingReticle,
                      let id = newID,
                      let match = camera.lastProjectedStars.first(where: { $0.sampleIndex < samples.count && samples[$0.sampleIndex].id == id }) else { return }
                reticleNorm = CGPoint(
                    x: min(max(match.screenPt.x / max(size.width, 1), 0.06), 0.94),
                    y: min(max(match.screenPt.y / max(size.height, 1), 0.08), 0.92)
                )
            }
        }
        .clipped()
        .onAppear {
            if UserDefaults.standard.bool(forKey: "drumba.crash_sentinel.metal_init_active") {
                UserDefaults.standard.set(false, forKey: "drumba.crash_sentinel.metal_init_active")
                useMetalPreview = false
            }
            rebuildGalaxyCounts()
            camera.configureGoal(for: focusedGalaxy, resetAngles: true)
            gyro.setEnabled(gyroEnabled)
        }
        .onDisappear { gyro.stop() }
        .onChange(of: gyroEnabled) { _, enabled in gyro.setEnabled(enabled) }
        .onChange(of: libraryRevision) { _, _ in rebuildGalaxyCounts() }
        .onChange(of: samples.count) { _, _ in rebuildGalaxyCounts() }
    }

    private func rebuildGalaxyCounts() {
        var counts: [SampleGalaxy: Int] = [:]
        for item in samples {
            counts[item.galaxy, default: 0] += 1
        }
        galaxyCounts = counts
    }

    // MARK: - Option A: Optimized SwiftUI Canvas (No Vector Lines, No Per-Star Gradients, Cached Counts)

    private func optimizedStarfieldCanvas(
        size: CGSize,
        time: TimeInterval,
        effYaw: Double,
        effPitch: Double,
        tier: HardwareGraphicsTier,
        didEdgePan: Bool
    ) -> some View {
        camera.projectAll(
            samples: samples,
            focusedGalaxy: focusedGalaxy,
            effYaw: effYaw,
            effPitch: effPitch,
            zoomNorm: zoomNorm,
            size: size
        )

        if didEdgePan && isDraggingReticle && (time - camera.lastEdgeAuditionTime >= 0.075) {
            let probe = CGPoint(x: reticleNorm.x * size.width, y: reticleNorm.y * size.height)
            if let hit = findNearestProjectedSample(to: probe, maxDist: 38) {
                let candidate = samples[hit.sampleIndex]
                if candidate.id != selectedSample?.id {
                    camera.lastEdgeAuditionTime = time
                    DispatchQueue.main.async { onAuditionSample(candidate, false) }
                }
            }
        }

        let (focal, effDist) = camera.effectiveFocalAndDist(zoomNorm: zoomNorm, size: size)
        let projected = camera.lastProjectedStars
        let sunProj = camera.lastSunProj
        let densityScale: CGFloat = samples.count > 1200 ? 0.74 : (samples.count > 500 ? 0.86 : 1.0)
        let selectedID = selectedSample?.id
        let isShipView = (focusedGalaxy != nil)
        let showNebulae = (tier != .retroPixel)
        let showGlints = (tier == .high)

        return Canvas { ctx, canvasSize in
            // 1. Deep-space static dust (fast rects — zero Bézier overhead)
            for dust in camera.dustStars {
                if let dp = camera.project(
                    wx: dust.x, wy: dust.y, wz: dust.z,
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal * 0.72, effDist: effDist + 1.2,
                    size: canvasSize
                ) {
                    if dp.pt.x < -8 || dp.pt.x > canvasSize.width + 8 || dp.pt.y < -8 || dp.pt.y > canvasSize.height + 8 { continue }
                    let d = dust.radius * 2.0
                    ctx.fill(Path(CGRect(x: dp.pt.x - dust.radius, y: dp.pt.y - dust.radius, width: d, height: d)), with: .color(Color.white.opacity(dust.alpha)))
                }
            }

            // 2. Layered NASA Nebula Gas Clouds (only 5–10 radial gradients total)
            if showNebulae {
                for galaxy in SampleGalaxy.allCases {
                    let a = galaxy.anchor3D
                    guard let gp = camera.project(wx: Double(a.x), wy: Double(a.y), wz: Double(a.z), effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: canvasSize) else { continue }
                    let isDimmed = isShipView && (focusedGalaxy != galaxy)
                    let nebBaseR = min(max(CGFloat(gp.scale * 0.35), 54), 220)

                    ctx.fill(
                        Path(ellipseIn: CGRect(x: gp.pt.x - nebBaseR, y: gp.pt.y - nebBaseR, width: nebBaseR * 2, height: nebBaseR * 2)),
                        with: .radialGradient(
                            Gradient(colors: [galaxy.outerColor.opacity(isDimmed ? 0.015 : 0.095), Color.clear]),
                            center: gp.pt,
                            startRadius: 0,
                            endRadius: nebBaseR
                        )
                    )

                    let offsetCore = CGPoint(x: gp.pt.x + gp.scale * 0.05, y: gp.pt.y - gp.scale * 0.02)
                    let coreR = nebBaseR * 0.65
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: offsetCore.x - coreR, y: offsetCore.y - coreR, width: coreR * 2, height: coreR * 2)),
                        with: .radialGradient(
                            Gradient(colors: [galaxy.midColor.opacity(isDimmed ? 0.02 : 0.12), Color.clear]),
                            center: offsetCore,
                            startRadius: 0,
                            endRadius: coreR
                        )
                    )
                }
            }

            // 3. Back-to-Front 3D Stars + Central Sun (NO per-star RadialGradients!)
            let sunDepth = sunProj?.depth ?? -999.0
            var sunDrawn = false
            let refDepth = isShipView ? 0.72 : 2.20

            for p in projected {
                if !sunDrawn, let sp = sunProj, p.depth < sunDepth {
                    drawCentralSun(in: &ctx, center: sp.pt, scale: sp.scale, time: time, isShipView: isShipView)
                    sunDrawn = true
                }

                let item = samples[p.sampleIndex]
                let isSelected = (item.id == selectedID)
                let isDimmed = !p.isInteractive

                let depthRatio = min(max(refDepth / p.depth, 0.45), 1.85)
                let depthAlpha = min(max(0.34 + 0.66 * (refDepth / p.depth), 0.26), 1.0) * (isDimmed ? 0.28 : 1.0)

                let baseDot: CGFloat = isSelected
                    ? 4.2
                    : ((isShipView ? 2.15 : 1.65) * CGFloat(depthRatio) * densityScale)
                let dotR = min(max(baseDot, 1.0), isSelected ? 4.6 : 4.2)

                let w = item.traditionalWildScore
                let starTint = w < 0.35 ? item.galaxy.coreColor : (w < 0.70 ? item.galaxy.midColor : item.galaxy.outerColor)

                if isSelected {
                    // Single focused RadialGradient halo ONLY on the selected star
                    let haloR: CGFloat = 18.0
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: p.screenPt.x - haloR, y: p.screenPt.y - haloR, width: haloR * 2, height: haloR * 2)),
                        with: .radialGradient(
                            Gradient(colors: [item.galaxy.coreColor.opacity(0.60), starTint.opacity(0.24), Color.clear]),
                            center: p.screenPt,
                            startRadius: 0,
                            endRadius: haloR
                        )
                    )
                } else if !isDimmed && dotR >= 2.0 {
                    // Ultra-cheap single translucent halo circle (no gradient shader per star!)
                    let haloR = dotR * 2.05
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: p.screenPt.x - haloR, y: p.screenPt.y - haloR, width: haloR * 2, height: haloR * 2)),
                        with: .color(starTint.opacity(0.14 * depthAlpha))
                    )
                }

                // Crisp star dot (tiny distant stars use fast rects; foreground stars use circles)
                let diam = dotR * 2.0
                let starRect = CGRect(x: p.screenPt.x - dotR, y: p.screenPt.y - dotR, width: diam, height: diam)
                if dotR < 1.65 && !isSelected {
                    ctx.fill(Path(starRect), with: .color(starTint.opacity(depthAlpha)))
                } else {
                    ctx.fill(Path(ellipseIn: starRect), with: .color(starTint.opacity(depthAlpha)))
                }

                // Bright white inner pinpoint strictly on foreground / selected stars (richer color contrast!)
                if isSelected || (!isDimmed && dotR >= 2.25) {
                    let innerR = dotR * (isSelected ? 0.60 : 0.42)
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: p.screenPt.x - innerR, y: p.screenPt.y - innerR, width: innerR * 2, height: innerR * 2)),
                        with: .color(Color.white.opacity(isSelected ? 1.0 : 0.76 * depthAlpha))
                    )
                }

                // Crisp 4-point white sparkle glints
                let glintWave = sin(time * 2.5 + Double(p.sampleIndex) * 2.17)
                if isSelected || (!isDimmed && showGlints && p.sampleIndex % 19 == 0 && glintWave > 0.80) {
                    let strength: CGFloat = isSelected ? 1.0 : CGFloat((glintWave - 0.80) / 0.20)
                    let arm: CGFloat = isSelected ? 11.0 : (4.0 + strength * 4.5)
                    drawFourPointGlint(in: &ctx, center: p.screenPt, armLength: arm, opacity: Double(0.50 + strength * 0.48))
                }
            }

            if !sunDrawn, let sp = sunProj {
                drawCentralSun(in: &ctx, center: sp.pt, scale: sp.scale, time: time, isShipView: isShipView)
            }

            // 4. Shared HUD elements (Flare Beam, Cached Labels, Compass Arc)
            drawSharedHudElements(in: &ctx, canvasSize: canvasSize, time: time, focal: focal, effDist: effDist, effYaw: effYaw, effPitch: effPitch)
        }
    }

    // MARK: - Lightweight HUD Overlay for MTKView Mode

    private func metalHudCanvas(size: CGSize, time: TimeInterval) -> some View {
        let (focal, effDist) = camera.effectiveFocalAndDist(zoomNorm: zoomNorm, size: size)
        return Canvas { ctx, canvasSize in
            drawSharedHudElements(
                in: &ctx,
                canvasSize: canvasSize,
                time: time,
                focal: focal,
                effDist: effDist,
                effYaw: camera.lastEffYaw,
                effPitch: camera.lastEffPitch
            )
        }
    }

    private func drawSharedHudElements(
        in ctx: inout GraphicsContext,
        canvasSize: CGSize,
        time: TimeInterval,
        focal: Double,
        effDist: Double,
        effYaw: Double,
        effPitch: Double
    ) {
        let isShipView = (focusedGalaxy != nil)

        // 1. Sun Randomizer Flare Pulse Beam
        let flareAge = time - camera.flareStartTime
        if flareAge >= 0 && flareAge < 0.58,
           let sp = camera.lastSunProj,
           let targetID = camera.flareTargetSampleID,
           let targetStar = camera.lastProjectedStars.first(where: { $0.sampleIndex < samples.count && samples[$0.sampleIndex].id == targetID }) {
            let t = flareAge / 0.58
            let fade = 1.0 - t
            var beam = Path()
            beam.move(to: sp.pt)
            beam.addLine(to: targetStar.screenPt)
            ctx.stroke(
                beam,
                with: .color(Color(red: 1.0, green: 0.90, blue: 0.55).opacity(fade * 0.65)),
                style: StrokeStyle(lineWidth: CGFloat(2.4 * fade + 0.6), lineCap: .round)
            )
            let ringR = CGFloat(8.0 + t * 32.0)
            ctx.stroke(
                Path(ellipseIn: CGRect(x: targetStar.screenPt.x - ringR, y: targetStar.screenPt.y - ringR, width: ringR * 2, height: ringR * 2)),
                with: .color(Color.white.opacity(fade * 0.85)),
                lineWidth: 1.5
            )
        }

        // 2. Galaxy Labels (O(1) cached dictionary lookup — zero per-frame filtering!)
        for galaxy in SampleGalaxy.allCases {
            if focusedGalaxy == galaxy { continue }
            let a = galaxy.anchor3D
            let count = galaxyCounts[galaxy] ?? 0
            guard let lp = camera.project(
                wx: Double(a.x), wy: Double(a.y) + 0.24, wz: Double(a.z),
                effYaw: effYaw, effPitch: effPitch,
                focal: focal, effDist: effDist,
                size: canvasSize
            ) else { continue }
            if lp.pt.x < 40 || lp.pt.x > canvasSize.width - 40 || lp.pt.y < 46 || lp.pt.y > canvasSize.height - 32 { continue }

            let labelText = Text("\(galaxy.rawValue)\(count > 0 && !isShipView ? " · \(count)" : "")")
                .font(.system(size: isShipView ? 8.5 : 10.5, weight: .heavy, design: .rounded))
                .foregroundColor(galaxy.midColor.opacity(isShipView ? 0.42 : (count > 0 ? 0.92 : 0.35)))
            ctx.draw(ctx.resolve(labelText), at: lp.pt, anchor: .center)
        }

        // 3. Bottom Subtle 180° Compass Horizon Arc (Drawn Directly — Zero @State Churn!)
        let arcW: CGFloat = 300
        let arcH: CGFloat = 22
        let ox = (canvasSize.width - arcW) * 0.5
        let oy = canvasSize.height - arcH - 12

        var arc = Path()
        arc.move(to: CGPoint(x: ox + 10, y: oy + arcH - 4))
        arc.addQuadCurve(to: CGPoint(x: ox + arcW - 10, y: oy + arcH - 4), control: CGPoint(x: ox + arcW * 0.5, y: oy - 6))
        ctx.stroke(arc, with: .color(Color.white.opacity(0.18)), lineWidth: 1.0)

        for step in -6...6 {
            let t = Double(step + 6) / 12.0
            let x = Double(ox + 10) + t * Double(arcW - 20)
            let lift = 4.0 * t * (1.0 - t) * Double(arcH * 0.55)
            let baseY = Double(oy + arcH - 4) - lift
            let tickH: Double = (step % 3 == 0) ? 6.0 : 3.2
            var tick = Path()
            tick.move(to: CGPoint(x: x, y: baseY))
            tick.addLine(to: CGPoint(x: x, y: baseY + tickH))
            ctx.stroke(tick, with: .color(Color.white.opacity(step == 0 ? 0.55 : 0.22)), lineWidth: 1.0)
        }

        let yawDeg = camera.yaw * 180.0 / Double.pi
        let normYaw = min(max((yawDeg + 90.0) / 180.0, 0.0), 1.0)
        let pipX = Double(ox + 10) + normYaw * Double(arcW - 20)
        let pipLift = 4.0 * normYaw * (1.0 - normYaw) * Double(arcH * 0.55)
        let pipY = Double(oy + arcH - 4) - pipLift
        ctx.fill(Path(ellipseIn: CGRect(x: pipX - 3.2, y: pipY - 3.2, width: 6.4, height: 6.4)), with: .color(theme.layerAccent))

        let labelY = oy + arcH + 4
        let leftLbl = Text("-90°").font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundColor(.white.opacity(0.38))
        let midText = abs(yawDeg) < 2.0 ? "0°" : String(format: "%+.0f°", yawDeg)
        let midLbl = Text(midText).font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundColor(abs(yawDeg) < 2.0 ? .white.opacity(0.52) : theme.layerAccent)
        let rightLbl = Text("+90°").font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundColor(.white.opacity(0.38))

        ctx.draw(ctx.resolve(leftLbl), at: CGPoint(x: ox + 36, y: labelY), anchor: .center)
        ctx.draw(ctx.resolve(midLbl), at: CGPoint(x: ox + arcW * 0.5, y: labelY), anchor: .center)
        ctx.draw(ctx.resolve(rightLbl), at: CGPoint(x: ox + arcW - 36, y: labelY), anchor: .center)
    }

    private func drawCentralSun(in ctx: inout GraphicsContext, center: CGPoint, scale: Double, time: TimeInterval, isShipView: Bool) {
        let pulse = 1.0 + 0.045 * sin(time * 1.9)
        let coreR = min(max(CGFloat(scale * 0.068) * CGFloat(pulse), isShipView ? 9.0 : 14.0), 24.0)
        let coronaR = coreR * 2.5

        ctx.fill(
            Path(ellipseIn: CGRect(x: center.x - coronaR, y: center.y - coronaR, width: coronaR * 2, height: coronaR * 2)),
            with: .radialGradient(
                Gradient(colors: [
                    Color(red: 1.0, green: 0.95, blue: 0.78).opacity(0.65),
                    Color(red: 1.0, green: 0.72, blue: 0.28).opacity(0.26),
                    Color(red: 0.95, green: 0.42, blue: 0.12).opacity(0.06),
                    Color.clear
                ]),
                center: center,
                startRadius: coreR * 0.3,
                endRadius: coronaR
            )
        )

        ctx.fill(
            Path(ellipseIn: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)),
            with: .radialGradient(
                Gradient(colors: [Color.white, Color(red: 1.0, green: 0.94, blue: 0.72), Color(red: 1.0, green: 0.76, blue: 0.34)]),
                center: center,
                startRadius: 0,
                endRadius: coreR
            )
        )
    }

    private func drawFourPointGlint(in context: inout GraphicsContext, center: CGPoint, armLength: CGFloat, opacity: Double) {
        var cross = Path()
        cross.move(to: CGPoint(x: center.x - armLength, y: center.y))
        cross.addLine(to: CGPoint(x: center.x + armLength, y: center.y))
        cross.move(to: CGPoint(x: center.x, y: center.y - armLength))
        cross.addLine(to: CGPoint(x: center.x, y: center.y + armLength))
        context.stroke(cross, with: .color(Color.white.opacity(opacity)), lineWidth: 1.0)
    }

    // MARK: - Temporary MTKView & Retro Pixel Preview Pill (For Testing This Build)

    private var tempRendererToggleBar: some View {
        HStack(spacing: 4) {
            Button {
                useMetalPreview.toggle()
            } label: {
                Text(useMetalPreview ? "MTK ON" : "CANVAS")
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundColor(useMetalPreview ? .black : .white.opacity(0.75))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(useMetalPreview ? theme.allAccent : Color(red: 0.12, green: 0.13, blue: 0.16))
                    .cornerRadius(5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(useMetalPreview ? theme.allAccent : Color.white.opacity(0.18), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)

            if useMetalPreview {
                Button {
                    previewRetroPixel.toggle()
                } label: {
                    Text("PIXEL")
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .foregroundColor(previewRetroPixel ? .black : .white.opacity(0.75))
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                        .background(previewRetroPixel ? theme.layerAccent : Color(red: 0.12, green: 0.13, blue: 0.16))
                        .cornerRadius(5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(previewRetroPixel ? theme.layerAccent : Color.white.opacity(0.18), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.black.opacity(0.55))
        .cornerRadius(7)
    }

    private var galaxyPickerBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                galaxyPill(title: "ALL", color: theme.layerAccent, isActive: focusedGalaxy == nil) { focusedGalaxy = nil }
                ForEach(SampleGalaxy.allCases) { galaxy in
                    galaxyPill(title: galaxy.shortPickerLabel, color: galaxy.midColor, isActive: focusedGalaxy == galaxy) { focusedGalaxy = galaxy }
                }
            }
            .padding(4)
        }
        .fixedSize(horizontal: true, vertical: false)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.84))
        .cornerRadius(9)
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.45), radius: 8)
    }

    private func galaxyPill(title: String, color: Color, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .tracking(0.5)
                .foregroundColor(isActive ? color : .white.opacity(0.68))
                .padding(.horizontal, 11)
                .frame(height: 25)
                .background(isActive ? color.opacity(0.18) : Color.clear)
                .cornerRadius(6)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(isActive ? color.opacity(0.85) : Color.clear, lineWidth: 1.1))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func floatingSampleOverlay(size: CGSize) -> some View {
        if let active = selectedSample,
           let match = camera.lastProjectedStars.first(where: { $0.sampleIndex < samples.count && samples[$0.sampleIndex].id == active.id }) {
            floatingSampleCard(sample: active, anchor: match.screenPt, canvasSize: size)
        }
    }

    private func findNearestProjectedSample(to pt: CGPoint, maxDist: CGFloat) -> ProjectedStar? {
        var best: ProjectedStar? = nil
        var bestScore = maxDist * maxDist

        for p in camera.lastProjectedStars where p.isInteractive {
            let dx = p.screenPt.x - pt.x
            let dy = p.screenPt.y - pt.y
            let dSq = dx * dx + dy * dy
            if dSq < bestScore {
                bestScore = dSq
                best = p
            }
        }
        return best
    }

    private func resetCameraOrientation() {
        camera.configureGoal(for: focusedGalaxy, resetAngles: true)
    }

    private func panHandleReticle(at reticlePt: CGPoint, size: CGSize) -> some View {
        let handleEnd = CGPoint(x: reticlePt.x + handleOffset.width, y: reticlePt.y + handleOffset.height)

        return ZStack {
            Canvas { ctx, _ in
                let r: CGFloat = 16.0
                ctx.stroke(Path(ellipseIn: CGRect(x: reticlePt.x - r, y: reticlePt.y - r, width: r * 2, height: r * 2)), with: .color(Color.white.opacity(0.86)), lineWidth: 1.4)

                let b: CGFloat = 20.0
                let tick: CGFloat = 5.5
                var brackets = Path()
                brackets.move(to: CGPoint(x: reticlePt.x - b, y: reticlePt.y - b + tick))
                brackets.addLine(to: CGPoint(x: reticlePt.x - b, y: reticlePt.y - b))
                brackets.addLine(to: CGPoint(x: reticlePt.x - b + tick, y: reticlePt.y - b))

                brackets.move(to: CGPoint(x: reticlePt.x + b - tick, y: reticlePt.y - b))
                brackets.addLine(to: CGPoint(x: reticlePt.x + b, y: reticlePt.y - b))
                brackets.addLine(to: CGPoint(x: reticlePt.x + b, y: reticlePt.y - b + tick))

                brackets.move(to: CGPoint(x: reticlePt.x - b, y: reticlePt.y + b - tick))
                brackets.addLine(to: CGPoint(x: reticlePt.x - b, y: reticlePt.y + b))
                brackets.addLine(to: CGPoint(x: reticlePt.x - b + tick, y: reticlePt.y + b))
                ctx.stroke(brackets, with: .color(theme.layerAccent.opacity(0.95)), lineWidth: 1.4)

                var stem = Path()
                stem.move(to: CGPoint(x: reticlePt.x + 11.5, y: reticlePt.y + 11.5))
                stem.addLine(to: handleEnd)
                ctx.stroke(stem, with: .color(Color.white.opacity(0.9)), style: StrokeStyle(lineWidth: 5.0, lineCap: .round))
                ctx.stroke(stem, with: .color(theme.layerAccent), style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
            }
            .allowsHitTesting(false)

            Circle()
                .fill(isDraggingReticle ? theme.layerAccent.opacity(0.28) : Color.white.opacity(0.11))
                .frame(width: 44, height: 44)
                .overlay(Circle().stroke(isDraggingReticle ? theme.layerAccent : Color.white.opacity(0.55), lineWidth: 1.4))
                .position(handleEnd)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            if !isDraggingReticle {
                                isDraggingReticle = true
                                reticleDragStartNorm = reticleNorm
                            }
                            let nx = reticleDragStartNorm.x + drag.translation.width / max(size.width, 1)
                            let ny = reticleDragStartNorm.y + drag.translation.height / max(size.height, 1)
                            reticleNorm = CGPoint(x: min(max(nx, 0.04), 0.96), y: min(max(ny, 0.06), 0.94))

                            let probePt = CGPoint(x: reticleNorm.x * size.width, y: reticleNorm.y * size.height)
                            if let nearest = findNearestProjectedSample(to: probePt, maxDist: 38),
                               samples[nearest.sampleIndex].id != selectedSample?.id {
                                let now = Date().timeIntervalSinceReferenceDate
                                if now - lastScrubAuditionTime >= 0.068 {
                                    lastScrubAuditionTime = now
                                    onAuditionSample(samples[nearest.sampleIndex], false)
                                }
                            }
                        }
                        .onEnded { _ in
                            isDraggingReticle = false
                            let probePt = CGPoint(x: reticleNorm.x * size.width, y: reticleNorm.y * size.height)
                            if let nearest = findNearestProjectedSample(to: probePt, maxDist: 48) {
                                withAnimation(.easeOut(duration: 0.12)) {
                                    reticleNorm = CGPoint(
                                        x: min(max(nearest.screenPt.x / max(size.width, 1), 0.05), 0.95),
                                        y: min(max(nearest.screenPt.y / max(size.height, 1), 0.07), 0.93)
                                    )
                                }
                                let chosen = samples[nearest.sampleIndex]
                                if chosen.id != selectedSample?.id { onAuditionSample(chosen, false) }
                            }
                        }
                )
        }
    }

    private func floatingSampleCard(sample: SampleItem, anchor: CGPoint, canvasSize: CGSize) -> some View {
        let cardW: CGFloat = 216
        let cardH: CGFloat = 56
        let placeLeft = anchor.x > canvasSize.width * 0.62
        let placeAbove = anchor.y > canvasSize.height * 0.66

        let targetX = placeLeft ? max(cardW * 0.5 + 54, anchor.x - cardW * 0.5 - 30) : min(canvasSize.width - cardW * 0.5 - 12, anchor.x + cardW * 0.5 + 46)
        let targetY = placeAbove ? max(cardH * 0.5 + 48, anchor.y - cardH * 0.5 - 24) : min(canvasSize.height - cardH * 0.5 - 32, anchor.y + cardH * 0.5 + 32)

        return HStack(spacing: 8) {
            MiniWaveformSpark(bins: sample.waveformBins, color: sample.galaxy.midColor)
                .frame(width: 40, height: 32)
                .background(Color.black.opacity(0.45))
                .cornerRadius(4)

            VStack(alignment: .leading, spacing: 2) {
                Text(sample.fileName).font(.system(size: 10.5, weight: .bold)).foregroundColor(.white).lineLimit(1)
                Text(sample.formattedInfo).font(.system(size: 8.5, weight: .medium, design: .monospaced)).foregroundColor(.gray).lineLimit(1)
                Text(sample.allTagLabels.prefix(3).joined(separator: " · ")).font(.system(size: 8.5, weight: .semibold)).foregroundColor(sample.galaxy.midColor).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(width: cardW, height: cardH)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92))
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(sample.galaxy.midColor.opacity(0.6), lineWidth: 1.1))
        .shadow(color: Color.black.opacity(0.55), radius: 8)
        .position(x: targetX, y: targetY)
    }

    private var zoomSliderRail: some View {
        VStack(spacing: 5) {
            Text("ZOOM").font(.system(size: 8, weight: .heavy, design: .monospaced)).foregroundColor(.gray)
            Text("6x").font(.system(size: 8.5, weight: .bold, design: .monospaced)).foregroundColor(.white.opacity(0.65))

            GeometryReader { railGeo in
                let h = max(1, railGeo.size.height)
                let thumbY = (1.0 - CGFloat(zoomNorm)) * h

                ZStack {
                    Capsule().fill(Color.white.opacity(0.14)).frame(width: 5)
                    VStack {
                        Spacer(minLength: 0)
                        Capsule().fill(theme.layerAccent).frame(width: 5, height: max(4, CGFloat(zoomNorm) * h))
                    }
                    Circle().fill(Color.white).frame(width: 16, height: 16)
                        .overlay(Circle().stroke(theme.layerAccent, lineWidth: 2))
                        .position(x: railGeo.size.width * 0.5, y: min(max(thumbY, 8), h - 8))
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let t = 1.0 - min(max(Double(drag.location.y / h), 0.0), 1.0)
                            zoomNorm = t
                            pinchBaseNorm = t
                            if t <= 0.01 { camera.panOffset = .zero }
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        zoomNorm = 0.0
                        pinchBaseNorm = 0.0
                        camera.panOffset = .zero
                    }
                }
            }
            .frame(width: 28, height: 132)

            Text(displayedZoomFactor < 1.05 ? "1x" : String(format: "%.1fx", displayedZoomFactor))
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundColor(displayedZoomFactor > 1.05 ? theme.layerAccent : .white.opacity(0.65))
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 5)
        .background(Color.black.opacity(0.45))
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.10), lineWidth: 1))
    }

    private var emptyLibraryOverlay: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles").font(.system(size: 28, weight: .semibold)).foregroundColor(theme.layerAccent)
            Text("Link a Sample Folder to Light Up the Constellation").font(.system(size: 14, weight: .bold)).foregroundColor(.white)
            Text("Drumba reads your iPad folders natively without duplicating WAVs.").font(.system(size: 11.5)).foregroundColor(.gray)

            Button(action: onRequestLinkFolder) {
                HStack(spacing: 6) {
                    Image(systemName: "folder.badge.plus")
                    Text("+ Link Folder").font(.system(size: 12, weight: .bold))
                }
                .foregroundColor(.black).padding(.horizontal, 18).frame(height: 36).background(theme.layerAccent).cornerRadius(8)
            }
            .buttonStyle(.plain).padding(.top, 4)
        }
        .padding(22).background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92)).cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.layerAccent.opacity(0.45), lineWidth: 1.2))
    }

    private var noMatchesOverlay: some View {
        VStack(spacing: 6) {
            Text("No One-Shots Match Current Filters").font(.system(size: 13, weight: .bold)).foregroundColor(.white)
            Text("Adjust TAGS or TRAD ↔ WILD to show more stars.").font(.system(size: 11)).foregroundColor(.gray)
        }
        .padding(16).background(Color.black.opacity(0.75)).cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.15), lineWidth: 1))
    }

    private var scanBanner: some View {
        HStack(spacing: 10) {
            ProgressView(value: scanProgress).progressViewStyle(.linear).tint(theme.layerAccent).frame(width: 110)
            Text(scanStatusText).font(.system(size: 10.5, weight: .bold, design: .monospaced)).foregroundColor(.white)
        }
        .padding(.horizontal, 12).padding(.vertical, 6).background(Color.black.opacity(0.84)).cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.layerAccent.opacity(0.5), lineWidth: 1))
    }
}

struct MiniWaveformSpark: View {
    let bins: [Float]
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            guard !bins.isEmpty else { return }
            let count = bins.count
            let stepX = size.width / CGFloat(count)
            let barW = max(1.0, stepX * 0.68)
            let midY = size.height * 0.5

            for i in 0..<count {
                let v = CGFloat(min(max(bins[i], 0.04), 1.0))
                let halfH = v * midY * 0.88
                let x = CGFloat(i) * stepX
                let rect = CGRect(x: x, y: midY - halfH, width: barW, height: max(1.5, halfH * 2))
                ctx.fill(Path(roundedRect: rect, cornerRadius: 0.7), with: .color(color))
            }
        }
    }
}