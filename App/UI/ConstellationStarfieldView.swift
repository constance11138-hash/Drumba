import SwiftUI
import UIKit
import Metal
import MetalKit
import simd
import CoreMotion
import os

// MARK: - User-Facing Constellation View Style (PIXEL Main Default | HD Secondary — Both 60 FPS Metal)

enum ConstellationViewStyle: String, CaseIterable, Identifiable, Sendable {
    case pixel = "PIXEL"
    case hd = "HD"

    var id: String { rawValue }
}

// MARK: - Milky Way Signature Palette (6 Intermingled Drum Kit Galaxy Tints)

enum MilkyWayPalette {
    static let rgb: [(Float, Float, Float)] = [
        (0.90, 0.78, 0.56), // Warm Gold-Silver
        (0.98, 0.46, 0.22), // Ember Orange
        (0.26, 0.82, 0.99), // Ice Cyan
        (0.86, 0.38, 0.98), // Violet Magenta
        (0.24, 0.90, 0.72), // Mint Teal
        (0.96, 0.50, 0.64)  // Rose Nebula
    ]

    static func tuple(for index: Int) -> (Float, Float, Float) {
        let safe = abs(index) % rgb.count
        return rgb[safe]
    }

    static func color(for index: Int) -> Color {
        let t = tuple(for: index)
        return Color(red: Double(t.0), green: Double(t.1), blue: Double(t.2))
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

// MARK: - 3D Camera Rig & Shared Projected Item Cache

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

private struct ProjectedKitNode {
    let index: Int          // kit index in macro view, or channelIndex (0..15) in inspect view
    let screenPt: CGPoint
    let depth: Double
    let scale: Double
    let isActive: Bool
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
    var pulseStartTime: TimeInterval = 0
    var pulseTargetIndex: Int? = nil

    var lastTickTime: TimeInterval = 0
    var lastEdgeAuditionTime: TimeInterval = 0

    var lastProjectedStars: [ProjectedStar] = []
    var lastProjectedKitNodes: [ProjectedKitNode] = []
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

    /// Drum Kit view opens straight into an intimate "inside a galaxy" 3D cluster (no sections, no Sun)
    func configureDrumKitGoal(isInspecting: Bool, resetAngles: Bool = true, immediate: Bool = false) {
        goalTargetX = 0.0
        goalTargetY = 0.0
        goalTargetZ = 0.0
        goalCamDist = isInspecting ? 1.38 : 1.24
        goalInflation = 1.0
        if resetAngles {
            goalYaw = 0.0
            goalPitch = isInspecting ? 0.30 : 0.24
        }
        panOffset = .zero
        if immediate {
            targetX = goalTargetX; targetY = goalTargetY; targetZ = goalTargetZ
            yaw = goalYaw; pitch = goalPitch; camDist = goalCamDist
            galaxyInflation = goalInflation
            isAnimatingCamera = false
        } else {
            isAnimatingCamera = true
        }
    }

    func step(now: TimeInterval, zoomNorm: Double, isDraggingReticle: Bool, reticleNorm: CGPoint, canvasSize: CGSize) -> Bool {
        let dt = lastTickTime > 0 ? min(max(now - lastTickTime, 0.001), 0.1) : 0.016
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
            let dolly = camDist * (1.0 - 0.55 * zoomNorm)
            let focal = baseFocal * (1.0 + 0.95 * zoomNorm)
            return (focal, max(0.24, dolly))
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

    /// Maps each SavedKitSummary cleanly into a unified 3D radial galaxy cluster
    static func clusterPosition3D(for kit: SavedKitSummary) -> (x: Double, y: Double, z: Double) {
        (
            x: Double(kit.posX) * 0.44,
            y: Double(kit.posY) * 0.52,
            z: Double(kit.posZ) * 0.46
        )
    }

    /// Deterministic 16-channel spiral-arm star coordinates inside an inspected Milky Way drum kit
    static func inspectChannelPosition3D(channelIndex: Int) -> (x: Double, y: Double, z: Double) {
        let arm = channelIndex % 2
        let step = Double(channelIndex / 2) / 7.0
        let r = 0.17 + step * 0.54
        let angle = Double(arm) * Double.pi + step * 2.35 + 0.35
        let x = cos(angle) * r
        let z = sin(angle) * r
        let y = sin(Double(channelIndex) * 1.7) * 0.09
        return (x, y, z)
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

    func projectDrumKits(
        kits: [SavedKitSummary],
        inspectedKit: SavedKitSummary?,
        effYaw: Double,
        effPitch: Double,
        zoomNorm: Double,
        size: CGSize
    ) {
        lastEffYaw = effYaw
        lastEffPitch = effPitch
        let (focal, effDist) = effectiveFocalAndDist(zoomNorm: zoomNorm, size: size)

        var nodes: [ProjectedKitNode] = []

        if let kit = inspectedKit {
            nodes.reserveCapacity(DrumbaConstants.channelCount)
            for chIdx in 0..<DrumbaConstants.channelCount {
                let w = Self.inspectChannelPosition3D(channelIndex: chIdx)
                guard let p = project(wx: w.x, wy: w.y, wz: w.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: size) else { continue }
                if p.pt.x < -48 || p.pt.x > size.width + 48 || p.pt.y < -48 || p.pt.y > size.height + 48 { continue }
                let hasAudio = chIdx < kit.channelHasAudio.count ? kit.channelHasAudio[chIdx] : false
                nodes.append(ProjectedKitNode(index: chIdx, screenPt: p.pt, depth: p.depth, scale: p.scale, isActive: hasAudio))
            }
        } else {
            nodes.reserveCapacity(kits.count)
            for idx in 0..<kits.count {
                let kit = kits[idx]
                let w = Self.clusterPosition3D(for: kit)
                guard let p = project(wx: w.x, wy: w.y, wz: w.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: size) else { continue }
                if p.pt.x < -64 || p.pt.x > size.width + 64 || p.pt.y < -64 || p.pt.y > size.height + 64 { continue }
                nodes.append(ProjectedKitNode(index: idx, screenPt: p.pt, depth: p.depth, scale: p.scale, isActive: true))
            }
        }

        nodes.sort { $0.depth > $1.depth }
        lastProjectedKitNodes = nodes
        lastSunProj = nil
    }
}

// MARK: - Shared 60 FPS Metal GPU Shader (Stars + Nebulae + Sun + Milky Way Drift + Interstellar Black Hole)

private struct MetalPointVertex {
    var positionNDC: SIMD2<Float>
    var pointSizePx: Float
    var styleKind: Float    // 0 = star/dust, 1 = nebula, 2 = sun, 3 = Milky Way w/ color drift, 4 = Interstellar Black Hole
    var color: SIMD4<Float>
    var extra: SIMD4<Float> // style 0: (whiteMix, halo, glint, 0) | style 3: (tilt, flatness, sel, driftTime) | style 4: (tilt, 0, 0, driftTime)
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

    // 4: Interstellar Gargantua Black Hole (Static geometry + slow relativistic color-phase drift)
    if (in.styleKind > 3.5) {
        float ca = cos(in.extra.x);
        float sa = sin(in.extra.x);
        float2 rot = float2(d.x * ca - d.y * sa, d.x * sa + d.y * ca);
        float rr = length(rot);
        float drift = in.extra.w;
        float angle = atan2(rot.y, rot.x);

        // Pitch-black circular event horizon core
        float eventR = 0.285;
        float outsideVoid = smoothstep(eventR - 0.012, eventR + 0.018, rr);
        float insideVoid = 1.0 - smoothstep(eventR - 0.014, eventR + 0.008, rr);

        // Razor-bright inner photon ring hugging the shadow
        float pDist = (rr - (eventR + 0.014)) / 0.020;
        float photonRing = exp(-pDist * pDist) * 1.15 * outsideVoid;

        // Bent upper & lower gravitational lensing halo arches
        float archR = length(float2(rot.x * 0.96, rot.y * 1.05));
        float uDist = (archR - 0.395) / 0.095;
        float lDist = (archR - 0.375) / 0.082;
        float upperArch = exp(-uDist * uDist) * smoothstep(0.14, -0.28, rot.y) * outsideVoid;
        float lowerArch = exp(-lDist * lDist) * smoothstep(-0.14, 0.30, rot.y) * 0.84 * outsideVoid;

        // Subtle spiral-band luminance drift across the bent halo (fakes relativistic plasma flow via color only)
        float archStriations = 0.78 + 0.22 * sin(archR * 34.0 - drift * 1.1 + cos(angle * 2.0) * 1.4);
        float lensingGlow = (upperArch + lowerArch) * archStriations;

        // Wide horizontal accretion disk cutting across the FRONT equator of the black void
        float curveOffset = 0.038 * (1.0 - clamp(rot.x * rot.x * 1.35, 0.0, 1.0));
        float diskY = rot.y - curveOffset;
        float diskThick = 0.050 + 0.032 * abs(rot.x);
        float dRatio = diskY / diskThick;
        float diskMask = exp(-dRatio * dRatio) * smoothstep(1.0, 0.22, abs(rot.x));
        float diskRings = 0.72 + 0.28 * sin(abs(rot.x) * 26.0 - drift * 1.45 + rot.y * 10.0);
        float frontDisk = diskMask * diskRings * 1.12;

        // Soft outer amber corona
        float outerHalo = exp(-rr * rr * 4.4) * 0.22 * outsideVoid;

        // Relativistic temperature / color-phase palette shift (pale gold <-> warm amber <-> deep burnt orange)
        float tempPhase = 0.5 + 0.5 * sin(angle * 2.0 - drift * 0.85 + rr * 5.0);
        float doppler = clamp(0.55 - rot.x * 0.28, 0.25, 0.85);
        float heat = clamp(tempPhase * 0.45 + doppler * 0.55, 0.0, 1.0);

        float3 deepOrange = float3(0.76, 0.27, 0.07);
        float3 warmAmber  = float3(0.98, 0.62, 0.21);
        float3 paleGold   = float3(1.00, 0.88, 0.56);
        float3 hotWhite   = float3(1.00, 0.98, 0.91);

        float3 ringCol = mix(deepOrange, warmAmber, clamp(heat * 1.3, 0.0, 1.0));
        ringCol = mix(ringCol, paleGold, clamp((lensingGlow + frontDisk) * 0.68, 0.0, 1.0));
        ringCol = mix(ringCol, hotWhite, clamp(photonRing * 0.82 + frontDisk * 0.36, 0.0, 1.0));

        float lightIntensity = clamp(photonRing + lensingGlow * 0.96 + frontDisk + outerHalo, 0.0, 1.0);
        float totalAlpha = clamp(max(insideVoid * 0.98, lightIntensity) * in.color.a, 0.0, 1.0);

        // Keep event horizon pitch black except where front equatorial disk crosses in front
        float3 voidBlack = float3(0.008, 0.009, 0.014);
        float3 finalCol = mix(voidBlack, ringCol, clamp(lightIntensity, 0.0, 1.0));
        return float4(finalCol * totalAlpha, totalAlpha);
    }

    // 3: Spiced-Up Milky Way Spiral Galaxy (Static arms + slow outward color-drift clouds + dark dust lanes)
    if (in.styleKind > 2.5) {
        float ca = cos(in.extra.x);
        float sa = sin(in.extra.x);
        float2 rot = float2(d.x * ca - d.y * sa, d.x * sa + d.y * ca);
        float2 disk = float2(rot.x, rot.y / max(in.extra.y, 0.34));
        float dr = length(disk);
        if (dr > 1.0) { discard_fragment(); }

        // Static spiral arm geometry (never rotates CPU/GPU geometry — pure color-drift shader)
        float angle = atan2(disk.y, disk.x);
        float twist = log(max(dr, 0.05)) * 4.1;
        float primaryWave = cos(angle * 2.0 - twist);
        float arms = pow(clamp(primaryWave * 0.5 + 0.5, 0.0, 1.0), 1.9);

        // Dark interstellar dust lanes tucked behind the bright arms for rich depth contrast
        float dustWave = cos(angle * 2.0 - twist + 0.85);
        float dustLane = smoothstep(0.35, 0.95, dustWave) * smoothstep(0.18, 0.68, dr) * 0.48;

        // Fine secondary outer wisps
        float subWave = cos(angle * 4.0 - twist * 1.28 + 1.1);
        float subArms = pow(clamp(subWave * 0.5 + 0.5, 0.0, 1.0), 2.8) * 0.44;

        // Slow outward color/luminance drift along the spiral clouds (zero geometry movement)
        float driftPhase = in.extra.w;
        float cloudDrift = 0.5 + 0.5 * sin(dr * 9.5 - angle * 2.0 - driftPhase);
        float cloudShimmer = 0.80 + 0.28 * cloudDrift;

        // Embedded star-cluster sparkles along the spiral arms
        float dustNoise = fract(sin(dot(floor(disk * 24.0), float2(12.9898, 78.233))) * 43758.5453);
        float sparkles = smoothstep(0.84, 0.99, dustNoise) * smoothstep(0.95, 0.14, dr) * (0.42 + 0.58 * arms);

        float radialFade = exp(-dr * dr * 2.75) * smoothstep(1.0, 0.58, dr);
        float armIntensity = max(0.0, (arms * 0.84 + subArms + 0.12) * cloudShimmer - dustLane) * radialFade;
        float coreBulge = exp(-dr * dr * 13.5);
        float innerCore = exp(-dr * dr * 42.0);

        // Multi-tone color spice: primary galaxy tint <-> complementary nebula shift <-> warm gold core
        float3 accentShift = float3(in.color.b * 0.88 + 0.12, in.color.r * 0.72 + 0.22, in.color.g * 0.92 + 0.08);
        float3 warmGold = float3(1.00, 0.90, 0.64);
        float3 hotWhite = float3(1.00, 0.99, 0.95);

        float3 armCol = mix(in.color.rgb, accentShift, cloudDrift * 0.44 * smoothstep(0.15, 0.82, dr));
        float3 baseCol = mix(armCol, warmGold, clamp(coreBulge * 1.18, 0.0, 1.0));
        baseCol = mix(baseCol, hotWhite, clamp(innerCore * 0.96 + sparkles * 0.76, 0.0, 1.0));

        float selBoost = 1.0 + in.extra.z * 0.30;
        float a = clamp((armIntensity * 0.98 + coreBulge * 0.92 + innerCore * 0.58 + sparkles * 0.46) * selBoost, 0.0, 1.0) * in.color.a;
        return float4(baseCol * a, a);
    }

    // 2: Central Sun
    if (in.styleKind > 1.5 && in.styleKind < 2.5) {
        float core = smoothstep(0.42, 0.15, r);
        float corona = exp(-r * r * 4.0) * 0.68;
        float3 col = mix(in.color.rgb, float3(1.0, 0.99, 0.93), core);
        float a = clamp(core + corona, 0.0, 1.0) * in.color.a;
        return float4(col * a, a);
    }

    // 1: Interstellar Nebula Gas Cloud
    if (in.styleKind > 0.5 && in.styleKind < 1.5) {
        float cloud = exp(-r * r * 3.8);
        float a = cloud * in.color.a;
        return float4(in.color.rgb * a, a);
    }

    // 0: Crisp Star + Halo + Optional 4-Point Glint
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

private func configureMetalDrawableScale(_ uiView: MTKView, viewStyle: ConstellationViewStyle) {
    let thermal = ProcessInfo.processInfo.thermalState
    let isHot = (thermal == .serious || thermal == .critical)

    let scale: CGFloat
    if viewStyle == .pixel || isHot {
        scale = 0.42
        uiView.layer.magnificationFilter = .nearest
        uiView.layer.minificationFilter = .nearest
    } else {
        let mem = ProcessInfo.processInfo.physicalMemory
        scale = mem >= 7_500_000_000 ? UIScreen.main.scale : max(1.0, UIScreen.main.scale * 0.72)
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

private func buildDrumbaMetalPipeline(device: MTLDevice, pixelFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
    guard let library = try? device.makeLibrary(source: drumbaMetalShaderSource, options: nil),
          let vFunc = library.makeFunction(name: "drumbaStarVertex"),
          let fFunc = library.makeFunction(name: "drumbaStarFragment") else {
        return nil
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
    return try? device.makeRenderPipelineState(descriptor: desc)
}

// MARK: - One-Shots Metal GPU Renderer (Includes Dead-Center Background Interstellar Black Hole)

private struct ConstellationMetalCanvas: UIViewRepresentable {
    let camera: StarfieldCameraRig
    let gyro: GyroParallaxSensor
    let samples: [SampleItem]
    let selectedSampleID: UUID?
    let focusedGalaxy: SampleGalaxy?
    let viewStyle: ConstellationViewStyle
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
        c.viewStyle = viewStyle
        c.zoomNorm = zoomNorm
        c.isDraggingReticle = isDraggingReticle
        c.reticleNorm = reticleNorm
        c.onAuditionSample = onAuditionSample
        configureMetalDrawableScale(uiView, viewStyle: viewStyle)
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        let camera: StarfieldCameraRig
        let gyro: GyroParallaxSensor
        var samples: [SampleItem] = []
        var selectedSampleID: UUID? = nil
        var focusedGalaxy: SampleGalaxy? = nil
        var viewStyle: ConstellationViewStyle = .pixel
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
            if let ps = buildDrumbaMetalPipeline(device: device, pixelFormat: pixelFormat) {
                self.pipelineState = ps
            } else {
                DispatchQueue.main.async { self.onMetalFailed() }
            }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            let viewSize = view.bounds.size
            guard viewSize.width > 1, viewSize.height > 1 else { return }

            // Frame-1 drawable sizing fix (prevents jet-black canvas before first touch)
            configureMetalDrawableScale(view, viewStyle: viewStyle)
            guard view.drawableSize.width >= 1, view.drawableSize.height >= 1 else { return }

            guard let device = device,
                  let queue = commandQueue,
                  let pipeline = pipelineState,
                  let drawable = view.currentDrawable,
                  let passDesc = view.currentRenderPassDescriptor else { return }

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
            let isPixel = (viewStyle == .pixel)

            // 1. Deep-space background dust stars
            for dust in camera.dustStars {
                if let dp = camera.project(
                    wx: dust.x, wy: dust.y, wz: dust.z,
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal * 0.72, effDist: effDist + 1.2,
                    size: viewSize
                ) {
                    if dp.pt.x < -10 || dp.pt.x > viewSize.width + 10 || dp.pt.y < -10 || dp.pt.y > viewSize.height + 10 { continue }
                    let px = max(isPixel ? 1.5 : 2.0, Float(dust.radius * 3.0) * drawableScale)
                    vertices.append(MetalPointVertex(
                        positionNDC: toNDC(dp.pt),
                        pointSizePx: px,
                        styleKind: 0,
                        color: SIMD4<Float>(1, 1, 1, Float(dust.alpha)),
                        extra: SIMD4<Float>(0.9, 0.0, 0.0, 0)
                    ))
                }
            }

            // 2. Interstellar Black Hole — dead center at 0° furthest in the back behind everything (visual preview)
            if let bhProj = camera.project(
                wx: 0.0, wy: -0.95, wz: -1.55,
                effYaw: effYaw, effPitch: effPitch,
                focal: focal, effDist: effDist,
                size: viewSize
            ) {
                let bhBasePts = Float(min(max(bhProj.scale * 1.15, 115.0), 230.0))
                let bhPx = min(bhBasePts * 2.0 * drawableScale, 500.0)
                let bhAlpha: Float = isShipView ? 0.34 : 0.86
                let bhDrift = Float(now.truncatingRemainder(dividingBy: 628.0) * 0.55)
                vertices.append(MetalPointVertex(
                    positionNDC: toNDC(bhProj.pt),
                    pointSizePx: max(bhPx, 36.0),
                    styleKind: 4,
                    color: SIMD4<Float>(1.0, 0.72, 0.32, bhAlpha),
                    extra: SIMD4<Float>(-0.05, 0.0, 0.0, bhDrift)
                ))
            }

            // 3. Galaxy Nebula Gas Clouds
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

                if !isPixel {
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

            // 4. Depth-Sorted Stars & Central Sun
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
                    if !isDimmed && !isPixel && p.sampleIndex % 17 == 0 && glintWave > 0.78 {
                        return Float((glintWave - 0.78) / 0.22) * 0.82
                    }
                    return 0.0
                }()

                let spriteRadiusPts = isSelected ? 15.0 : (glintStrength > 0.01 ? max(dotR * 3.2, 8.5) : dotR * 2.6)
                let spritePx = min(max(spriteRadiusPts * 2.0 * drawableScale, isPixel ? 2.0 : 3.0), min(drawableW * 0.25, 160.0))
                let whiteMix: Float = isSelected ? 0.95 : (dotR >= 2.2 && !isDimmed ? 0.65 : 0.15)
                let haloAmt: Float = isSelected ? 0.62 : (isPixel ? 0.18 : 0.28)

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
                    UserDefaults.standard.set(0, forKey: "drumba.crash_sentinel.metal_fail_count")
                }
            }
        }
    }
}

// MARK: - Drum Kits Compact Milky Way Cluster + 16-Channel Inspect Metal GPU Renderer (No Sections, No Sun)

private struct DrumKitMetalCanvas: UIViewRepresentable {
    let camera: StarfieldCameraRig
    let gyro: GyroParallaxSensor
    let kits: [SavedKitSummary]
    let selectedKitName: String?
    let inspectedKit: SavedKitSummary?
    let selectedInspectChannel: Int
    let viewStyle: ConstellationViewStyle
    let zoomNorm: Double
    let isDraggingReticle: Bool
    let reticleNorm: CGPoint
    let onHoverKit: (SavedKitSummary) -> Void
    let onHoverChannel: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(camera: camera, gyro: gyro, onHoverKit: onHoverKit, onHoverChannel: onHoverChannel)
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

        if let device = MTLCreateSystemDefaultDevice() {
            view.device = device
            context.coordinator.setupMetal(device: device, pixelFormat: view.colorPixelFormat)
        }
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        let c = context.coordinator
        c.kits = kits
        c.selectedKitName = selectedKitName
        c.inspectedKit = inspectedKit
        c.selectedInspectChannel = selectedInspectChannel
        c.viewStyle = viewStyle
        c.zoomNorm = zoomNorm
        c.isDraggingReticle = isDraggingReticle
        c.reticleNorm = reticleNorm
        c.onHoverKit = onHoverKit
        c.onHoverChannel = onHoverChannel
        configureMetalDrawableScale(uiView, viewStyle: viewStyle)
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        let camera: StarfieldCameraRig
        let gyro: GyroParallaxSensor
        var kits: [SavedKitSummary] = []
        var selectedKitName: String? = nil
        var inspectedKit: SavedKitSummary? = nil
        var selectedInspectChannel: Int = 0
        var viewStyle: ConstellationViewStyle = .pixel
        var zoomNorm: Double = 0
        var isDraggingReticle: Bool = false
        var reticleNorm: CGPoint = CGPoint(x: 0.48, y: 0.52)
        var onHoverKit: (SavedKitSummary) -> Void
        var onHoverChannel: (Int) -> Void

        private var device: MTLDevice?
        private var commandQueue: MTLCommandQueue?
        private var pipelineState: MTLRenderPipelineState?
        private var vertexBuffer: MTLBuffer?
        private var vertexCapacity: Int = 0
        private var vertices: [MetalPointVertex] = []

        init(
            camera: StarfieldCameraRig,
            gyro: GyroParallaxSensor,
            onHoverKit: @escaping (SavedKitSummary) -> Void,
            onHoverChannel: @escaping (Int) -> Void
        ) {
            self.camera = camera
            self.gyro = gyro
            self.onHoverKit = onHoverKit
            self.onHoverChannel = onHoverChannel
            super.init()
        }

        func setupMetal(device: MTLDevice, pixelFormat: MTLPixelFormat) {
            self.device = device
            self.commandQueue = device.makeCommandQueue()
            self.pipelineState = buildDrumbaMetalPipeline(device: device, pixelFormat: pixelFormat)
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            let viewSize = view.bounds.size
            guard viewSize.width > 1, viewSize.height > 1 else { return }

            // Frame-1 drawable sizing fix (prevents jet-black screen when first switching to Drum Kits)
            configureMetalDrawableScale(view, viewStyle: viewStyle)
            guard view.drawableSize.width >= 1, view.drawableSize.height >= 1 else { return }

            guard let device = device,
                  let queue = commandQueue,
                  let pipeline = pipelineState,
                  let drawable = view.currentDrawable,
                  let passDesc = view.currentRenderPassDescriptor else { return }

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

            camera.projectDrumKits(
                kits: kits,
                inspectedKit: inspectedKit,
                effYaw: effYaw,
                effPitch: effPitch,
                zoomNorm: zoomNorm,
                size: viewSize
            )

            if didEdgePan && isDraggingReticle && (now - camera.lastEdgeAuditionTime >= 0.08) {
                let probe = CGPoint(x: reticleNorm.x * viewSize.width, y: reticleNorm.y * viewSize.height)
                let maxDist: CGFloat = 46
                var bestNode: ProjectedKitNode? = nil
                var bestDistSq = maxDist * maxDist
                for n in camera.lastProjectedKitNodes {
                    let dx = n.screenPt.x - probe.x
                    let dy = n.screenPt.y - probe.y
                    let dSq = dx * dx + dy * dy
                    if dSq < bestDistSq {
                        bestDistSq = dSq
                        bestNode = n
                    }
                }
                if let hit = bestNode {
                    if inspectedKit != nil {
                        if hit.index != selectedInspectChannel {
                            camera.lastEdgeAuditionTime = now
                            DispatchQueue.main.async { self.onHoverChannel(hit.index) }
                        }
                    } else if hit.index < kits.count, kits[hit.index].name != selectedKitName {
                        camera.lastEdgeAuditionTime = now
                        let picked = kits[hit.index]
                        DispatchQueue.main.async { self.onHoverKit(picked) }
                    }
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
            let isPixel = (viewStyle == .pixel)
            let slowDrift = Float(now.truncatingRemainder(dividingBy: 628.0) * 0.42)

            // 1. Deep-space background dust stars
            for dust in camera.dustStars {
                if let dp = camera.project(
                    wx: dust.x, wy: dust.y, wz: dust.z,
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal * 0.72, effDist: effDist + 1.2,
                    size: viewSize
                ) {
                    if dp.pt.x < -10 || dp.pt.x > viewSize.width + 10 || dp.pt.y < -10 || dp.pt.y > viewSize.height + 10 { continue }
                    let px = max(isPixel ? 1.5 : 2.0, Float(dust.radius * 3.0) * drawableScale)
                    vertices.append(MetalPointVertex(
                        positionNDC: toNDC(dp.pt),
                        pointSizePx: px,
                        styleKind: 0,
                        color: SIMD4<Float>(1, 1, 1, Float(dust.alpha)),
                        extra: SIMD4<Float>(0.9, 0.0, 0.0, 0)
                    ))
                }
            }

            // 2. Soft Ambient Galaxy-Cluster Nebula Gas (Matches One-Shots "Inside a Galaxy" Atmosphere)
            let clusterClouds: [(Double, Double, Double, Float, Float, Float)] = [
                (-0.22,  0.04,  0.14, 0.92, 0.56, 0.24),
                ( 0.26, -0.05, -0.18, 0.24, 0.62, 0.94),
                ( 0.02,  0.02,  0.00, 0.68, 0.34, 0.88)
            ]
            for cloud in clusterClouds {
                if let cp = camera.project(
                    wx: cloud.0, wy: cloud.1, wz: cloud.2,
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal, effDist: effDist,
                    size: viewSize
                ) {
                    let nebR = min(max(Float(cp.scale * 0.52), 72.0), 210.0)
                    vertices.append(MetalPointVertex(
                        positionNDC: toNDC(cp.pt),
                        pointSizePx: min(nebR * 2.0 * drawableScale, 420.0),
                        styleKind: 1,
                        color: SIMD4<Float>(cloud.3, cloud.4, cloud.5, isPixel ? 0.075 : 0.095),
                        extra: .zero
                    ))
                }
            }

            if let kit = inspectedKit {
                // 3A. INSPECT MODE: Subtle Milky Way backdrop + 16 Channel Stars (No Sun)
                let kitTint = MilkyWayPalette.tuple(for: kit.colorIndex)
                if let centerProj = camera.project(wx: 0, wy: 0, wz: 0, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: viewSize) {
                    let backdropPx = min(max(Float(centerProj.scale * 1.15) * drawableScale, 90.0), 420.0)
                    vertices.append(MetalPointVertex(
                        positionNDC: toNDC(centerProj.pt),
                        pointSizePx: backdropPx,
                        styleKind: 3,
                        color: SIMD4<Float>(kitTint.0, kitTint.1, kitTint.2, 0.28),
                        extra: SIMD4<Float>(kit.tiltAngle * 0.5, 0.54, 0.0, slowDrift + Float(kit.colorIndex))
                    ))
                }

                for node in camera.lastProjectedKitNodes {
                    let chIdx = node.index
                    let isSelected = (chIdx == selectedInspectChannel)
                    let hasAudio = node.isActive
                    let depthRatio = Float(min(max(1.38 / node.depth, 0.55), 1.75))

                    let rgb: (Float, Float, Float) = {
                        if isSelected { return (1.0, 0.78, 0.30) }
                        if !hasAudio { return (0.45, 0.48, 0.54) }
                        return chIdx < 8 ? kitTint : MilkyWayPalette.tuple(for: kit.colorIndex + 2)
                    }()

                    let alpha: Float = isSelected ? 1.0 : (hasAudio ? 0.92 : 0.32)
                    let radiusPts: Float = isSelected ? 18.0 : (hasAudio ? 10.5 * depthRatio : 5.5 * depthRatio)
                    let px = min(max(radiusPts * 2.0 * drawableScale, isPixel ? 4.0 : 6.0), 140.0)
                    let glint: Float = isSelected ? 0.95 : (hasAudio && !isPixel ? 0.38 : 0.0)
                    let halo: Float = isSelected ? 0.72 : (hasAudio ? 0.36 : 0.08)

                    vertices.append(MetalPointVertex(
                        positionNDC: toNDC(node.screenPt),
                        pointSizePx: px,
                        styleKind: 0,
                        color: SIMD4<Float>(rgb.0, rgb.1, rgb.2, alpha),
                        extra: SIMD4<Float>(hasAudio ? 0.92 : 0.25, halo, glint, 0)
                    ))
                }
            } else {
                // 3B. MACRO CLUSTER VIEW: Compact Star+ Size Milky Ways with Slow Color-Drift Clouds (No Sun, No Sections)
                for node in camera.lastProjectedKitNodes {
                    guard node.index < kits.count else { continue }
                    let kit = kits[node.index]
                    let isSelected = (kit.name == selectedKitName)
                    let rgb = MilkyWayPalette.tuple(for: kit.colorIndex)

                    let depthAlpha = Float(min(max(0.45 + 0.55 * (1.28 / node.depth), 0.44), 1.0))
                    let baseRadiusPts = Float(node.scale * (isSelected ? 0.048 : 0.036))
                    let clampedRadiusPts = min(max(baseRadiusPts, isSelected ? 15.5 : 11.5), isSelected ? 34.0 : 25.0)
                    let px = min(clampedRadiusPts * 2.0 * drawableScale, 150.0)
                    let flatness = Float(min(max(0.44 + abs(effPitch) * 0.22, 0.40), 0.70))
                    let phase = slowDrift + Float(kit.colorIndex) * 1.41 + kit.tiltAngle * 2.0

                    vertices.append(MetalPointVertex(
                        positionNDC: toNDC(node.screenPt),
                        pointSizePx: max(px, isPixel ? 9.0 : 12.0),
                        styleKind: 3,
                        color: SIMD4<Float>(rgb.0, rgb.1, rgb.2, isSelected ? 1.0 : depthAlpha),
                        extra: SIMD4<Float>(kit.tiltAngle, flatness, isSelected ? 1.0 : 0.0, phase)
                    ))
                }
            }

            guard let cmdBuf = queue.makeCommandBuffer(),
                  let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) else { return }

            if !vertices.isEmpty {
                let needed = vertices.count
                if vertexBuffer == nil || vertexCapacity < needed {
                    let allocCount = max(needed, 512)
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
        }
    }
}

// MARK: - Shared UI Subcomponents (VIEW Switcher, Compass Arc, Pan-Handle Reticle, Zoom Rail)

private struct ConstellationViewStyleSwitcher: View {
    @Binding var viewStyle: ConstellationViewStyle
    let theme: DrumbaThemePalette

    var body: some View {
        VStack(spacing: 3) {
            Text("VIEW")
                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                .tracking(1.4)
                .foregroundColor(.white.opacity(0.55))

            HStack(spacing: 3) {
                styleButton(.pixel, activeColor: theme.layerAccent)
                styleButton(.hd, activeColor: theme.allAccent)
            }
            .padding(3)
            .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.90))
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.18), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.45), radius: 8)
        }
    }

    private func styleButton(_ style: ConstellationViewStyle, activeColor: Color) -> some View {
        let isActive = (viewStyle == style)
        return Button {
            viewStyle = style
        } label: {
            Text(style.rawValue)
                .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                .foregroundColor(isActive ? .black : .white.opacity(0.74))
                .frame(minWidth: 52, minHeight: 27)
                .padding(.horizontal, 6)
                .background(isActive ? activeColor : Color.white.opacity(0.05))
                .cornerRadius(6)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(isActive ? activeColor : Color.white.opacity(0.08), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

private func drawCompassHorizonArc(in ctx: inout GraphicsContext, canvasSize: CGSize, yawRad: Double, accentColor: Color) {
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

    let yawDeg = yawRad * 180.0 / Double.pi
    let normYaw = min(max((yawDeg + 90.0) / 180.0, 0.0), 1.0)
    let pipX = Double(ox + 10) + normYaw * Double(arcW - 20)
    let pipLift = 4.0 * normYaw * (1.0 - normYaw) * Double(arcH * 0.55)
    let pipY = Double(oy + arcH - 4) - pipLift
    ctx.fill(Path(ellipseIn: CGRect(x: pipX - 3.2, y: pipY - 3.2, width: 6.4, height: 6.4)), with: .color(accentColor))

    let labelY = oy + arcH + 4
    let leftLbl = Text("-90°").font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundColor(.white.opacity(0.38))
    let midText = abs(yawDeg) < 2.0 ? "0°" : String(format: "%+.0f°", yawDeg)
    let midLbl = Text(midText).font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundColor(abs(yawDeg) < 2.0 ? .white.opacity(0.52) : accentColor)
    let rightLbl = Text("+90°").font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundColor(.white.opacity(0.38))

    ctx.draw(ctx.resolve(leftLbl), at: CGPoint(x: ox + 36, y: labelY), anchor: .center)
    ctx.draw(ctx.resolve(midLbl), at: CGPoint(x: ox + arcW * 0.5, y: labelY), anchor: .center)
    ctx.draw(ctx.resolve(rightLbl), at: CGPoint(x: ox + arcW - 36, y: labelY), anchor: .center)
}

// MARK: - One-Shots 3D Constellation Starfield (60 FPS Metal PIXEL/HD Default + Silent Emergency Canvas Fallback)

struct ConstellationStarfieldView: View {
    let samples: [SampleItem]
    let libraryRevision: Int
    let selectedSample: SampleItem?
    @Binding var focusedGalaxy: SampleGalaxy?
    @Binding var viewStyle: ConstellationViewStyle
    let gyroEnabled: Bool
    let sunPulseTrigger: UUID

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
    @State private var useEmergencyCanvasFallback: Bool = false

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

                if !useEmergencyCanvasFallback {
                    ConstellationMetalCanvas(
                        camera: camera,
                        gyro: gyro,
                        samples: samples,
                        selectedSampleID: selectedSample?.id,
                        focusedGalaxy: focusedGalaxy,
                        viewStyle: viewStyle,
                        zoomNorm: zoomNorm,
                        isDraggingReticle: isDraggingReticle,
                        reticleNorm: reticleNorm,
                        onAuditionSample: onAuditionSample,
                        onMetalFailed: {
                            DrumbaCrashReporter.shared.recordSentinelEvent(
                                category: "Metal Fallback",
                                details: "Metal pipeline unavailable on this device. Switched silently to emergency Canvas fallback."
                            )
                            useEmergencyCanvasFallback = true
                        }
                    )
                    .allowsHitTesting(false)

                    TimelineView(.periodic(from: .now, by: 1.0 / 20.0)) { timeline in
                        let now = timeline.date.timeIntervalSinceReferenceDate
                        ZStack {
                            metalHudCanvas(size: size, time: now)
                            floatingSampleOverlay(size: size)
                        }
                    }
                    .allowsHitTesting(false)
                } else {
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

                        ZStack {
                            emergencyCanvasStarfield(
                                size: size,
                                time: now,
                                effYaw: effYaw,
                                effPitch: effPitch,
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

                VStack(spacing: 4) {
                    HStack(alignment: .top, spacing: 8) {
                        Spacer(minLength: 48)
                        galaxyPickerBar
                        Spacer(minLength: 8)
                        ConstellationViewStyleSwitcher(viewStyle: $viewStyle, theme: theme)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)

                    if isScanning {
                        scanBanner
                    }
                    Spacer()
                }

                HStack {
                    zoomSliderRail
                        .padding(.leading, 10)
                    Spacer()
                }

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
            checkGraphicsCrashSentinel()
            rebuildGalaxyCounts()
            camera.configureGoal(for: focusedGalaxy, resetAngles: true)
            gyro.setEnabled(gyroEnabled)
        }
        .onDisappear { gyro.stop() }
        .onChange(of: gyroEnabled) { _, enabled in gyro.setEnabled(enabled) }
        .onChange(of: libraryRevision) { _, _ in rebuildGalaxyCounts() }
        .onChange(of: samples.count) { _, _ in rebuildGalaxyCounts() }
    }

    private func checkGraphicsCrashSentinel() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "drumba.crash_sentinel.metal_init_active") {
            defaults.set(false, forKey: "drumba.crash_sentinel.metal_init_active")
            let failCount = defaults.integer(forKey: "drumba.crash_sentinel.metal_fail_count") + 1
            defaults.set(failCount, forKey: "drumba.crash_sentinel.metal_fail_count")

            if failCount >= 2 {
                useEmergencyCanvasFallback = true
                DrumbaCrashReporter.shared.recordSentinelEvent(
                    category: "Graphics Safe Mode",
                    details: "Detected repeated GPU startup interruption. Switched to safe Canvas fallback to prevent crash loop."
                )
            } else {
                viewStyle = .pixel
                DrumbaCrashReporter.shared.recordSentinelEvent(
                    category: "Graphics Reset to PIXEL",
                    details: "Detected previous GPU interruption. Reset Constellation view to ultra-light PIXEL mode."
                )
            }
        }
    }

    private func rebuildGalaxyCounts() {
        var counts: [SampleGalaxy: Int] = [:]
        for item in samples {
            counts[item.galaxy, default: 0] += 1
        }
        galaxyCounts = counts
    }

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

    private func emergencyCanvasStarfield(
        size: CGSize,
        time: TimeInterval,
        effYaw: Double,
        effPitch: Double,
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

        return Canvas { ctx, canvasSize in
            for dust in camera.dustStars {
                if let dp = camera.project(wx: dust.x, wy: dust.y, wz: dust.z, effYaw: effYaw, effPitch: effPitch, focal: focal * 0.72, effDist: effDist + 1.2, size: canvasSize) {
                    if dp.pt.x < -8 || dp.pt.x > canvasSize.width + 8 || dp.pt.y < -8 || dp.pt.y > canvasSize.height + 8 { continue }
                    let d = dust.radius * 2.0
                    ctx.fill(Path(CGRect(x: dp.pt.x - dust.radius, y: dp.pt.y - dust.radius, width: d, height: d)), with: .color(Color.white.opacity(dust.alpha)))
                }
            }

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
                let dotR = min(max(isSelected ? 4.2 : ((isShipView ? 2.15 : 1.65) * CGFloat(depthRatio) * densityScale), 1.0), 4.6)

                let w = item.traditionalWildScore
                let starTint = w < 0.35 ? item.galaxy.coreColor : (w < 0.70 ? item.galaxy.midColor : item.galaxy.outerColor)
                let diam = dotR * 2.0
                ctx.fill(Path(CGRect(x: p.screenPt.x - dotR, y: p.screenPt.y - dotR, width: diam, height: diam)), with: .color(starTint.opacity(depthAlpha)))
            }

            if !sunDrawn, let sp = sunProj {
                drawCentralSun(in: &ctx, center: sp.pt, scale: sp.scale, time: time, isShipView: isShipView)
            }

            drawSharedHudElements(in: &ctx, canvasSize: canvasSize, time: time, focal: focal, effDist: effDist, effYaw: effYaw, effPitch: effPitch)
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

        // 2. Galaxy Labels ("SNARES / CLAPS")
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
            if lp.pt.x < 40 || lp.pt.x > canvasSize.width - 40 || lp.pt.y < 54 || lp.pt.y > canvasSize.height - 32 { continue }

            let labelText = Text("\(galaxy.displayTitle)\(count > 0 && !isShipView ? " · \(count)" : "")")
                .font(.system(size: isShipView ? 8.5 : 10.5, weight: .heavy, design: .rounded))
                .foregroundColor(galaxy.midColor.opacity(isShipView ? 0.42 : (count > 0 ? 0.92 : 0.35)))
            ctx.draw(ctx.resolve(labelText), at: lp.pt, anchor: .center)
        }

        // 3. Bottom Subtle 180° Compass Horizon Arc
        drawCompassHorizonArc(in: &ctx, canvasSize: canvasSize, yawRad: camera.yaw, accentColor: theme.layerAccent)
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
                    Color.clear
                ]),
                center: center,
                startRadius: coreR * 0.3,
                endRadius: coronaR
            )
        )
        ctx.fill(
            Path(ellipseIn: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)),
            with: .color(Color(red: 1.0, green: 0.94, blue: 0.72))
        )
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
                .padding(.horizontal, 10)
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
        let targetY = placeAbove ? max(cardH * 0.5 + 56, anchor.y - cardH * 0.5 - 24) : min(canvasSize.height - cardH * 0.5 - 32, anchor.y + cardH * 0.5 + 32)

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
            Text("Adjust TAGS to show more stars.").font(.system(size: 11)).foregroundColor(.gray)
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

// MARK: - Drum Kits "Milky Way" Clustered Galaxy + 16-Channel Inspect View (Compact Scale, Dodging Pillbox, No Sun)

struct DrumKitConstellationView: View {
    let kits: [SavedKitSummary]
    let totalSavedKitCount: Int
    let selectedKit: SavedKitSummary?
    let inspectedKit: SavedKitSummary?
    let inspectedKitState: KitState?
    let selectedInspectChannel: Int
    @Binding var viewStyle: ConstellationViewStyle
    let gyroEnabled: Bool
    let randomPulseTrigger: UUID

    let onSelectKit: (SavedKitSummary) -> Void
    let onEnterInspect: (SavedKitSummary) -> Void
    let onExitInspect: () -> Void
    let onSelectAndAuditionChannel: (Int) -> Void
    let onRequestSaveKit: () -> Void

    @State private var camera = StarfieldCameraRig()
    @State private var gyro = GyroParallaxSensor()

    @State private var zoomNorm: Double = 0.0
    @State private var pinchBaseNorm: Double = 0.0

    @State private var reticleNorm: CGPoint = CGPoint(x: 0.48, y: 0.52)
    @State private var isDraggingReticle: Bool = false
    @State private var reticleDragStartNorm: CGPoint = .zero
    @State private var lastScrubTime: TimeInterval = 0

    @State private var isOrbitingCamera: Bool = false
    @State private var orbitStartYaw: Double = 0
    @State private var orbitStartPitch: Double = 0

    private let maxZoomFactor: Double = 6.0
    private let handleOffset = CGSize(width: 28, height: 28)
    private var theme: DrumbaThemePalette { DrumbaTheme.current }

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

                DrumKitMetalCanvas(
                    camera: camera,
                    gyro: gyro,
                    kits: kits,
                    selectedKitName: selectedKit?.name,
                    inspectedKit: inspectedKit,
                    selectedInspectChannel: selectedInspectChannel,
                    viewStyle: viewStyle,
                    zoomNorm: zoomNorm,
                    isDraggingReticle: isDraggingReticle,
                    reticleNorm: reticleNorm,
                    onHoverKit: { kit in onSelectKit(kit) },
                    onHoverChannel: { chIdx in onSelectAndAuditionChannel(chIdx) }
                )
                .allowsHitTesting(false)

                // Non-interactive HUD canvas (labels, random pulse ring, compass arc)
                TimelineView(.periodic(from: .now, by: 1.0 / 20.0)) { timeline in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    kitHudCanvas(size: size, time: now)
                }
                .allowsHitTesting(false)

                // Live 20 FPS tracking + dodging floating card (moves seamlessly with reticle/orbit like One-Shots)
                TimelineView(.periodic(from: .now, by: 1.0 / 20.0)) { _ in
                    floatingTrackingCardOverlay(size: size)
                }

                if totalSavedKitCount == 0 {
                    emptyKitsOverlay
                } else if kits.isEmpty && inspectedKit == nil {
                    noMatchingKitsOverlay
                }

                if !kits.isEmpty || inspectedKit != nil {
                    kitPanHandleReticle(at: reticlePt, size: size)
                }

                // Top Row: Inspect Navigation Pill (when inside a kit) + Prominent "VIEW: PIXEL | HD" Switcher
                VStack(spacing: 4) {
                    HStack(alignment: .top, spacing: 8) {
                        if let activeInspect = inspectedKit {
                            HStack(spacing: 8) {
                                Button(action: onExitInspect) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "chevron.left")
                                            .font(.system(size: 10.5, weight: .heavy))
                                        Text("ALL KITS")
                                            .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                                    }
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                    .background(theme.layerAccent)
                                    .cornerRadius(7)
                                }
                                .buttonStyle(.plain)

                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(MilkyWayPalette.color(for: activeInspect.colorIndex))
                                        .frame(width: 7, height: 7)
                                    Text("INSPECTING: \(activeInspect.name)")
                                        .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 30)
                                .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.88))
                                .cornerRadius(7)
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.16), lineWidth: 1))
                            }
                        }
                        Spacer(minLength: 8)
                        ConstellationViewStyleSwitcher(viewStyle: $viewStyle, theme: theme)
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    Spacer()
                }

                HStack {
                    zoomSliderRail
                        .padding(.leading, 10)
                    Spacer()
                }

                VStack {
                    Spacer()
                    Color.clear
                        .frame(width: 260, height: 34)
                        .contentShape(Rectangle())
                        .onTapGesture { resetCamera() }
                        .padding(.bottom, 2)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(
                SpatialTapGesture()
                    .onEnded { value in
                        let pt = value.location
                        let maxDist: CGFloat = 48
                        if let hit = findNearestNode(to: pt, maxDist: maxDist) {
                            reticleNorm = CGPoint(
                                x: min(max(hit.screenPt.x / max(size.width, 1), 0.06), 0.94),
                                y: min(max(hit.screenPt.y / max(size.height, 1), 0.08), 0.92)
                            )
                            if inspectedKit != nil {
                                onSelectAndAuditionChannel(hit.index)
                            } else if hit.index < kits.count {
                                onSelectKit(kits[hit.index])
                            }
                        }
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 2).onEnded { resetCamera() }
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
                        let clampedPitch = min(max(orbitStartPitch + pitchDelta, -0.45), 0.85)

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
            .onChange(of: inspectedKit?.name) { _, newInspectName in
                zoomNorm = 0.0
                pinchBaseNorm = 0.0
                camera.configureDrumKitGoal(isInspecting: newInspectName != nil, resetAngles: true)
            }
            .onChange(of: selectedKit?.name) { _, newName in
                guard !isDraggingReticle,
                      inspectedKit == nil,
                      let name = newName,
                      let idx = kits.firstIndex(where: { $0.name == name }),
                      let match = camera.lastProjectedKitNodes.first(where: { $0.index == idx }) else { return }
                reticleNorm = CGPoint(
                    x: min(max(match.screenPt.x / max(size.width, 1), 0.06), 0.94),
                    y: min(max(match.screenPt.y / max(size.height, 1), 0.08), 0.92)
                )
            }
            .onChange(of: randomPulseTrigger) { _, _ in
                camera.pulseStartTime = Date().timeIntervalSinceReferenceDate
                if inspectedKit != nil {
                    camera.pulseTargetIndex = selectedInspectChannel
                    if let match = camera.lastProjectedKitNodes.first(where: { $0.index == selectedInspectChannel }) {
                        withAnimation(.easeOut(duration: 0.18)) {
                            reticleNorm = CGPoint(
                                x: min(max(match.screenPt.x / max(size.width, 1), 0.06), 0.94),
                                y: min(max(match.screenPt.y / max(size.height, 1), 0.08), 0.92)
                            )
                        }
                    }
                } else if let active = selectedKit,
                          let idx = kits.firstIndex(where: { $0.name == active.name }) {
                    camera.pulseTargetIndex = idx
                    if let match = camera.lastProjectedKitNodes.first(where: { $0.index == idx }) {
                        withAnimation(.easeOut(duration: 0.18)) {
                            reticleNorm = CGPoint(
                                x: min(max(match.screenPt.x / max(size.width, 1), 0.06), 0.94),
                                y: min(max(match.screenPt.y / max(size.height, 1), 0.08), 0.92)
                            )
                        }
                    }
                }
            }
        }
        .clipped()
        .onAppear {
            camera.configureDrumKitGoal(isInspecting: inspectedKit != nil, resetAngles: true, immediate: true)
            gyro.setEnabled(gyroEnabled)
        }
        .onDisappear { gyro.stop() }
        .onChange(of: gyroEnabled) { _, enabled in gyro.setEnabled(enabled) }
    }

    private func kitHudCanvas(size: CGSize, time: TimeInterval) -> some View {
        Canvas { ctx, canvasSize in
            // 1. Compact Labels for Milky Way Kits OR 16 Inspected Channel Stars
            if let kit = inspectedKit {
                for node in camera.lastProjectedKitNodes {
                    let chIdx = node.index
                    let isSel = (chIdx == selectedInspectChannel)
                    let name = chIdx < kit.channelNames.count ? kit.channelNames[chIdx] : "CH \(chIdx + 1)"
                    let hasAudio = node.isActive

                    let pt = CGPoint(x: node.screenPt.x, y: node.screenPt.y - (isSel ? 19 : 14))
                    if pt.x < 34 || pt.x > canvasSize.width - 34 || pt.y < 48 || pt.y > canvasSize.height - 34 { continue }

                    let lbl = Text("\(chIdx + 1) \(name)")
                        .font(.system(size: isSel ? 10 : 8.5, weight: isSel ? .heavy : .bold, design: .rounded))
                        .foregroundColor(isSel ? theme.layerAccent : (hasAudio ? .white.opacity(0.84) : .gray.opacity(0.42)))
                    ctx.draw(ctx.resolve(lbl), at: pt, anchor: .center)
                }
            } else {
                for node in camera.lastProjectedKitNodes {
                    guard node.index < kits.count else { continue }
                    let kit = kits[node.index]
                    let isSel = (kit.name == selectedKit?.name)
                    let labelY = node.screenPt.y - (isSel ? 24 : 18)
                    if node.screenPt.x < 40 || node.screenPt.x > canvasSize.width - 40 || labelY < 48 || labelY > canvasSize.height - 34 { continue }

                    let lbl = Text(kit.name.uppercased())
                        .font(.system(size: isSel ? 10 : 8.5, weight: isSel ? .heavy : .bold, design: .rounded))
                        .foregroundColor(isSel ? theme.layerAccent : MilkyWayPalette.color(for: kit.colorIndex).opacity(0.78))
                    ctx.draw(ctx.resolve(lbl), at: CGPoint(x: node.screenPt.x, y: labelY), anchor: .center)
                }
            }

            // 2. Random Pulse Ring
            let age = time - camera.pulseStartTime
            if age >= 0 && age < 0.55,
               let targetIdx = camera.pulseTargetIndex,
               let match = camera.lastProjectedKitNodes.first(where: { $0.index == targetIdx }) {
                let t = age / 0.55
                let fade = 1.0 - t
                let ringR = CGFloat(10.0 + t * 34.0)
                ctx.stroke(
                    Path(ellipseIn: CGRect(x: match.screenPt.x - ringR, y: match.screenPt.y - ringR, width: ringR * 2, height: ringR * 2)),
                    with: .color(theme.layerAccent.opacity(fade * 0.85)),
                    lineWidth: 1.8
                )
            }

            // 3. Bottom Compass Horizon Arc
            drawCompassHorizonArc(in: &ctx, canvasSize: canvasSize, yawRad: camera.yaw, accentColor: theme.layerAccent)
        }
    }

    /// Live-tracking pillbox that mirrors the One-Shot pillbox dodging behavior (always stays clear to the right, flips up when low)
    @ViewBuilder
    private func floatingTrackingCardOverlay(size: CGSize) -> some View {
        if let kit = inspectedKit,
           let match = camera.lastProjectedKitNodes.first(where: { $0.index == selectedInspectChannel }) {
            let chName = selectedInspectChannel < kit.channelNames.count ? kit.channelNames[selectedInspectChannel] : "CH \(selectedInspectChannel + 1)"
            let layerSummary: String = {
                if let savedCh = inspectedKitState?.channels.first(where: { $0.id == selectedInspectChannel }),
                   let mainSlot = savedCh.auditionSlots.first {
                    let activeNames = mainSlot.layers
                        .filter { $0.isEnabled && ($0.relativeSampleFile != nil || $0.syntheticStarterIndex != nil || $0.isSyntheticStarter) }
                        .map(\.sampleName)
                    if activeNames.isEmpty { return "Empty Channel" }
                    return "\(activeNames.count)L · \(activeNames[0])"
                }
                return match.isActive ? "Loaded Channel" : "Empty Channel"
            }()

            let cardW: CGFloat = 198
            let cardH: CGFloat = 46
            let pos = dodgingCardPosition(anchor: match.screenPt, cardSize: CGSize(width: cardW, height: cardH), canvasSize: size)

            VStack(alignment: .leading, spacing: 2) {
                Text("CH \(selectedInspectChannel + 1) · \(chName)")
                    .font(.system(size: 10.5, weight: .heavy))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(layerSummary)
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(match.isActive ? theme.layerAccent : .gray)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(width: cardW, height: cardH, alignment: .leading)
            .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92))
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.layerAccent.opacity(0.65), lineWidth: 1.1))
            .shadow(color: Color.black.opacity(0.55), radius: 8)
            .position(pos)
            .allowsHitTesting(false)
        } else if inspectedKit == nil,
                  let activeKit = selectedKit,
                  let matchIdx = kits.firstIndex(where: { $0.name == activeKit.name }),
                  let matchNode = camera.lastProjectedKitNodes.first(where: { $0.index == matchIdx }) {
            let cardW: CGFloat = 212
            let cardH: CGFloat = 52
            let pos = dodgingCardPosition(anchor: matchNode.screenPt, cardSize: CGSize(width: cardW, height: cardH), canvasSize: size)
            let tagLine = activeKit.userTags.isEmpty
                ? "\(activeKit.activeChannelCount) Active Channels"
                : "\(activeKit.activeChannelCount) CH · \(activeKit.userTags.prefix(2).joined(separator: " · "))"

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(activeKit.name)
                        .font(.system(size: 10.5, weight: .heavy))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(tagLine)
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(MilkyWayPalette.color(for: activeKit.colorIndex))
                        .lineLimit(1)
                }

                Spacer(minLength: 2)

                Button {
                    onEnterInspect(activeKit)
                } label: {
                    Text("INSPECT")
                        .font(.system(size: 9, weight: .heavy, design: .rounded))
                        .foregroundColor(.black)
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(theme.layerAccent)
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .frame(width: cardW, height: cardH)
            .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92))
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(MilkyWayPalette.color(for: activeKit.colorIndex).opacity(0.68), lineWidth: 1.1))
            .shadow(color: Color.black.opacity(0.55), radius: 8)
            .position(pos)
        }
    }

    /// Mirrors One-Shots pillbox dodging: stays right of the reticle, hops up-right when low, down-right when higher
    private func dodgingCardPosition(anchor: CGPoint, cardSize: CGSize, canvasSize: CGSize) -> CGPoint {
        let placeLeft = anchor.x > canvasSize.width * 0.66
        let placeAbove = anchor.y > canvasSize.height * 0.56

        let targetX = placeLeft
            ? max(cardSize.width * 0.5 + 54, anchor.x - cardSize.width * 0.5 - 30)
            : min(canvasSize.width - cardSize.width * 0.5 - 12, anchor.x + cardSize.width * 0.5 + 48)
        let targetY = placeAbove
            ? max(cardSize.height * 0.5 + 54, anchor.y - cardSize.height * 0.5 - 24)
            : min(canvasSize.height - cardSize.height * 0.5 - 34, anchor.y + cardSize.height * 0.5 + 32)
        return CGPoint(x: targetX, y: targetY)
    }

    private func findNearestNode(to pt: CGPoint, maxDist: CGFloat) -> ProjectedKitNode? {
        var best: ProjectedKitNode? = nil
        var bestDistSq = maxDist * maxDist
        for n in camera.lastProjectedKitNodes {
            let dx = n.screenPt.x - pt.x
            let dy = n.screenPt.y - pt.y
            let dSq = dx * dx + dy * dy
            if dSq < bestDistSq {
                bestDistSq = dSq
                best = n
            }
        }
        return best
    }

    private func resetCamera() {
        camera.configureDrumKitGoal(isInspecting: inspectedKit != nil, resetAngles: true)
    }

    private func kitPanHandleReticle(at reticlePt: CGPoint, size: CGSize) -> some View {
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
                            if let hit = findNearestNode(to: probePt, maxDist: 44) {
                                let now = Date().timeIntervalSinceReferenceDate
                                if inspectedKit != nil {
                                    if hit.index != selectedInspectChannel && (now - lastScrubTime >= 0.075) {
                                        lastScrubTime = now
                                        onSelectAndAuditionChannel(hit.index)
                                    }
                                } else if hit.index < kits.count, kits[hit.index].name != selectedKit?.name {
                                    lastScrubTime = now
                                    onSelectKit(kits[hit.index])
                                }
                            }
                        }
                        .onEnded { _ in
                            isDraggingReticle = false
                            let probePt = CGPoint(x: reticleNorm.x * size.width, y: reticleNorm.y * size.height)
                            if let hit = findNearestNode(to: probePt, maxDist: 52) {
                                withAnimation(.easeOut(duration: 0.12)) {
                                    reticleNorm = CGPoint(
                                        x: min(max(hit.screenPt.x / max(size.width, 1), 0.05), 0.95),
                                        y: min(max(hit.screenPt.y / max(size.height, 1), 0.07), 0.93)
                                    )
                                }
                                if inspectedKit != nil {
                                    if hit.index != selectedInspectChannel {
                                        onSelectAndAuditionChannel(hit.index)
                                    }
                                } else if hit.index < kits.count, kits[hit.index].name != selectedKit?.name {
                                    onSelectKit(kits[hit.index])
                                }
                            }
                        }
                )
        }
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

    private var emptyKitsOverlay: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles").font(.system(size: 28, weight: .semibold)).foregroundColor(theme.layerAccent)
            Text("No Saved Drum Kits Yet").font(.system(size: 14, weight: .bold)).foregroundColor(.white)
            Text("Save your current kit to launch your first Milky Way galaxy.").font(.system(size: 11.5)).foregroundColor(.gray)

            Button(action: onRequestSaveKit) {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.down")
                    Text("Save Current Kit").font(.system(size: 12, weight: .bold))
                }
                .foregroundColor(.black).padding(.horizontal, 18).frame(height: 36).background(theme.layerAccent).cornerRadius(8)
            }
            .buttonStyle(.plain).padding(.top, 4)
        }
        .padding(22).background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92)).cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.layerAccent.opacity(0.45), lineWidth: 1.2))
    }

    private var noMatchingKitsOverlay: some View {
        VStack(spacing: 6) {
            Text("No Drum Kits Match Selected Tags").font(.system(size: 13, weight: .bold)).foregroundColor(.white)
            Text("Clear or adjust your Kit Tags to show all Milky Way galaxies.").font(.system(size: 11)).foregroundColor(.gray)
        }
        .padding(16).background(Color.black.opacity(0.75)).cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.15), lineWidth: 1))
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