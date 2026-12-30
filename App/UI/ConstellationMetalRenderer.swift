import SwiftUI
import UIKit
import Metal
import MetalKit
import simd
import CoreMotion
import os

// MARK: - User-Facing Constellation View Style (PIXEL Main Default | HD Secondary — Metal GPU)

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

// MARK: - Universe Stellar Palette (Distinct from Cluster Reds/Purples — Twinkly High-Contrast Stars)

enum UniversePalette {
    static let starRGB: [(Float, Float, Float)] = [
        (0.97, 0.99, 1.00), // Diamond White
        (0.58, 0.82, 1.00), // Glacier Sapphire
        (1.00, 0.95, 0.82), // Champagne Ivory
        (0.74, 0.98, 0.91), // Seafoam Pearl
        (0.76, 0.86, 1.00), // Periwinkle Ice
        (1.00, 0.87, 0.64), // Warm Honey Gold
        (0.46, 0.74, 0.99)  // Deep Ice Blue
    ]

    /// Deterministic hash -> stable 3D Universe coordinate & distinct star color per SampleItem UUID
    static func traits(for id: UUID) -> (x: Double, y: Double, z: Double, rgb: (Float, Float, Float), twinkleSeed: Int) {
        var b = id.uuid
        let h1: UInt64 = withUnsafeBytes(of: &b) { raw in
            var acc: UInt64 = 14695981039346656037
            for byte in raw {
                acc ^= UInt64(byte)
                acc = acc &* 1099511628211
            }
            return acc
        }
        var s = h1 ^ 0x9E3779B97F4A7C15
        @inline(__always)
        func nextUnit() -> Double {
            s = s &* 6364136223846793005 &+ 1442695040888963407
            return Double((s >> 11) & 0x1FFFFF) / Double(0x1FFFFF)
        }

        let angle = nextUnit() * Double.pi * 2.0
        let radius = 0.14 + sqrt(nextUnit()) * 1.12
        let x = cos(angle) * radius * 1.12
        let z = sin(angle) * radius * 0.88
        let y = (nextUnit() - 0.5) * 0.82
        let colorIdx = Int((s >> 24) % UInt64(starRGB.count))
        let twinkleSeed = Int((s >> 40) & 0xFF)
        return (x, y, z, starRGB[colorIdx], twinkleSeed)
    }
}

// MARK: - Core Motion Gyro Parallax Sensor (20 Hz Lock-Free)

final class GyroParallaxSensor: @unchecked Sendable {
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

struct BackgroundDustStar {
    let x: Double
    let y: Double
    let z: Double
    let radius: CGFloat
    let alpha: Double
}

struct ProjectedStar {
    let sampleIndex: Int
    let screenPt: CGPoint
    let depth: Double
    let scale: Double
    let isInteractive: Bool
}

struct ProjectedKitNode {
    let index: Int
    let screenPt: CGPoint
    let depth: Double
    let scale: Double
    let isActive: Bool
}

final class StarfieldCameraRig {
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

    // 300ms GPU Warp Transition state (Cluster <-> Universe toward the Black Hole)
    var universeBlend: Double = 0.0
    var warpStartTime: TimeInterval = 0
    var warpFromBlend: Double = 0.0
    var warpToBlend: Double = 0.0
    var warpIntensity: Double = 0.0
    var warpDirection: Float = 1.0
    var isWarping: Bool = false
    private let warpDuration: TimeInterval = 0.30

    var flareStartTime: TimeInterval = 0
    var flareTargetSampleID: UUID? = nil
    var pulseStartTime: TimeInterval = 0
    var pulseTargetIndex: Int? = nil

    var lastTickTime: TimeInterval = 0
    var lastEdgeAuditionTime: TimeInterval = 0

    var lastProjectedStars: [ProjectedStar] = []
    var lastProjectedKitNodes: [ProjectedKitNode] = []
    var lastSunProj: (pt: CGPoint, depth: Double, scale: Double)? = nil
    var lastBlackHoleScreenPt: CGPoint = .zero
    var lastEffYaw: Double = 0
    var lastEffPitch: Double = 0.56

    private var universeTraitsCache: [UUID: (x: Double, y: Double, z: Double, rgb: (Float, Float, Float), twinkleSeed: Int)] = [:]

    var lastSunScreenPt: CGPoint? { lastSunProj?.pt }

    let dustStars: [BackgroundDustStar] = {
        var list: [BackgroundDustStar] = []
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func nextUnit() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 11) & 0x1FFFFF) / Double(0x1FFFFF)
        }
        for _ in 0..<125 {
            let theta = nextUnit() * Double.pi * 2.0
            let phi = (nextUnit() - 0.5) * Double.pi * 0.85
            let r = 2.6 + nextUnit() * 1.9
            list.append(BackgroundDustStar(
                x: cos(theta) * cos(phi) * r,
                y: sin(phi) * r * 0.72,
                z: sin(theta) * cos(phi) * r,
                radius: CGFloat(0.75 + nextUnit() * 1.1),
                alpha: 0.14 + nextUnit() * 0.30
            ))
        }
        return list
    }()

    func universeTraits(for item: SampleItem) -> (x: Double, y: Double, z: Double, rgb: (Float, Float, Float), twinkleSeed: Int) {
        if let cached = universeTraitsCache[item.id] {
            return cached
        }
        let computed = UniversePalette.traits(for: item.id)
        universeTraitsCache[item.id] = computed
        return computed
    }

    func configureGoal(for galaxy: SampleGalaxy?, isUniverse: Bool = false, resetAngles: Bool = true) {
        if isUniverse {
            goalTargetX = 0.0
            goalTargetY = 0.0
            goalTargetZ = 0.0
            goalCamDist = 1.95
            goalInflation = 0.0
            if resetAngles {
                goalYaw = 0.0
                goalPitch = 0.32
            }
        } else if let g = galaxy {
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

    func beginUniverseWarp(toUniverse: Bool, focusedGalaxy: SampleGalaxy?) {
        let now = Date().timeIntervalSinceReferenceDate
        warpStartTime = now
        warpFromBlend = universeBlend
        warpToBlend = toUniverse ? 1.0 : 0.0
        warpDirection = toUniverse ? 1.0 : -1.0
        isWarping = true
        configureGoal(for: toUniverse ? nil : focusedGalaxy, isUniverse: toUniverse, resetAngles: true)
    }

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

        if isWarping {
            let rawT = min(max((now - warpStartTime) / warpDuration, 0.0), 1.0)
            let smooth = rawT * rawT * (3.0 - 2.0 * rawT)
            universeBlend = warpFromBlend + (warpToBlend - warpFromBlend) * smooth
            warpIntensity = sin(rawT * Double.pi)
            if rawT >= 1.0 {
                universeBlend = warpToBlend
                warpIntensity = 0.0
                isWarping = false
            }
        } else {
            warpIntensity = 0.0
        }

        if isAnimatingCamera {
            let speed = isWarping ? 13.5 : 8.2
            let k = 1.0 - exp(-dt * speed)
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
        let warpFOVBoost = 1.0 + warpIntensity * 0.24
        if galaxyInflation > 0.5 && universeBlend < 0.5 {
            let dolly = camDist * (1.0 - 0.55 * zoomNorm)
            let focal = baseFocal * (1.0 + 0.95 * zoomNorm) * warpFOVBoost
            return (focal, max(0.24, dolly))
        } else {
            let dist = camDist * (1.0 - 0.24 * zoomNorm)
            let focal = baseFocal * pow(4.6, zoomNorm) * warpFOVBoost
            return (focal, max(0.65, dist))
        }
    }

    /// Exact world-space camera position matching `project(...)` for grazing-angle fade calculations
    @inline(__always)
    func cameraWorldPosition(effYaw: Double, effPitch: Double, effDist: Double) -> SIMD3<Double> {
        let cosP = cos(effPitch)
        let sinP = sin(effPitch)
        let cosY = cos(effYaw)
        let sinY = sin(effYaw)
        return SIMD3<Double>(
            targetX - effDist * sinY * cosP,
            targetY + effDist * sinP,
            targetZ + effDist * cosY * cosP
        )
    }

    func worldPosition(for item: SampleItem, focusedGalaxy: SampleGalaxy?) -> (x: Double, y: Double, z: Double) {
        let anchor = item.galaxy.anchor3D
        let isFocused = (focusedGalaxy == item.galaxy)
        let xzRadius: Double = isFocused ? (0.28 + 0.06 * galaxyInflation) : 0.27
        let ySpread: Double = isFocused ? (0.06 + 0.15 * galaxyInflation) : 0.065

        let cx = Double(anchor.x) + Double(item.normalizedX) * xzRadius
        let cy = Double(anchor.y) + Double(item.normalizedY) * ySpread
        let cz = Double(anchor.z) + Double(item.normalizedZ) * xzRadius

        let ub = universeBlend
        if ub <= 0.0005 {
            return (cx, cy, cz)
        }

        let ut = universeTraits(for: item)
        if ub >= 0.9995 {
            return (ut.x, ut.y, ut.z)
        }

        let rush = warpIntensity * 0.42 * Double(warpDirection)
        let ix = cx + (ut.x - cx) * ub
        let iy = cy + (ut.y - cy) * ub
        let iz = cz + (ut.z - cz) * ub + rush
        return (ix, iy, iz)
    }

    func blackHoleWorldAnchor() -> (x: Double, y: Double, z: Double) {
        let ub = universeBlend
        let y = -0.95 + (-0.74 - (-0.95)) * ub
        let z = -1.55 + (-1.78 - (-1.55)) * ub
        return (0.0, y, z)
    }

    static func clusterPosition3D(for kit: SavedKitSummary) -> (x: Double, y: Double, z: Double) {
        (
            x: Double(kit.posX) * 0.44,
            y: Double(kit.posY) * 0.52,
            z: Double(kit.posZ) * 0.46
        )
    }

    static func inspectChannelPosition3D(channelIndex: Int) -> (x: Double, y: Double, z: Double) {
        let arm = channelIndex % 2
        let step = Double(channelIndex / 2) / 7.0
        let r = 0.22 + step * 0.50
        let angle = Double(arm) * Double.pi + step * 2.35 + 0.35
        let x = cos(angle) * r
        let z = sin(angle) * r
        let y = sin(Double(channelIndex) * 1.7) * 0.09
        return (x, y, z)
    }

    @inline(__always)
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
        let inUniverse = universeBlend > 0.5

        var projected: [ProjectedStar] = []
        projected.reserveCapacity(samples.count)

        for idx in 0..<samples.count {
            let item = samples[idx]
            let w = worldPosition(for: item, focusedGalaxy: focusedGalaxy)
            guard let p = project(wx: w.x, wy: w.y, wz: w.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: size) else { continue }
            if p.pt.x < -36 || p.pt.x > size.width + 36 || p.pt.y < -36 || p.pt.y > size.height + 36 { continue }
            let isInteractive = inUniverse || (focusedGalaxy == nil) || (focusedGalaxy == item.galaxy)
            projected.append(ProjectedStar(sampleIndex: idx, screenPt: p.pt, depth: p.depth, scale: p.scale, isInteractive: isInteractive))
        }

        projected.sort { $0.depth > $1.depth }
        lastProjectedStars = projected
        lastSunProj = project(wx: 0, wy: 0, wz: 0, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: size)

        let bhW = blackHoleWorldAnchor()
        if let bhP = project(wx: bhW.x, wy: bhW.y, wz: bhW.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: size) {
            lastBlackHoleScreenPt = bhP.pt
        } else {
            lastBlackHoleScreenPt = CGPoint(x: size.width * 0.5, y: size.height * 0.58)
        }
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

// MARK: - Metal Vertex Layouts & Dual-Pipeline Shaders (Points + Lightweight 3D Multi-Plane Quads)

private struct MetalPointVertex {
    var positionNDC: SIMD2<Float>
    var pointSizePx: Float
    var styleKind: Float    // 0=star, 1=cluster nebula, 2=sun, 3=Milky Way, 4=Gargantua BH, 5=N64 Curved BH, 7=Warp Streak
    var color: SIMD4<Float>
    var extra: SIMD4<Float>
}

/// 16-byte aligned quad vertex for the 4-line 3D cross-hatch UNIVERSE nebula (exact Swift/Metal layout match)
private struct MetalNebulaQuadVertex {
    var clipPos: SIMD4<Float>      // (ndcX * depth, ndcY * depth, 0.0, depth) -> true perspective-correct UVs
    var uvParams: SIMD4<Float>     // (u, v, seedOffset, uvAngle)
    var styleParams: SIMD4<Float>  // (tintMix, dustCut, precomputedPlaneAlpha, octaves)
}

private let drumbaMetalShaderSource = """
#include <metal_stdlib>
using namespace metal;

// -------------------------------------------------------------------------
// 1. Point Sprite Pipeline (Stars, Cluster Nebulae, Sun, Milky Way, Black Holes, Warp Streaks)
// -------------------------------------------------------------------------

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

    // 7: 300ms GPU Warp-Speed Streak
    if (in.styleKind > 6.5) {
        float ang = in.extra.x;
        float warp = in.extra.y;
        float whiteMix = in.extra.z;
        float dirSign = in.extra.w;

        float ca = cos(-ang);
        float sa = sin(-ang);
        float2 local = float2(d.x * ca - d.y * sa, d.x * sa + d.y * ca);

        float beamWidth = mix(0.24, 0.065, warp);
        float across = exp(-(local.y * local.y) / (beamWidth * beamWidth));
        float alongShift = local.x * dirSign;
        float head = exp(-pow((alongShift - 0.36 * warp) / 0.24, 2.0));
        float tail = smoothstep(-0.98, 0.45, alongShift) * smoothstep(0.98, 0.32, alongShift);
        float intensity = clamp(across * (tail * 0.85 + head * 1.15), 0.0, 1.0);

        float3 col = mix(in.color.rgb, float3(1.0, 0.99, 0.97), clamp(head * 0.85 + whiteMix * 0.35, 0.0, 1.0));
        float a = intensity * in.color.a;
        return float4(col * a, a);
    }

    // 5: N64/PS1 Camera-Facing Curved-Rim Hollow Spherical Black Hole (Drum Kits Inspect Centerpiece)
    if (in.styleKind > 4.5) {
        float yaw = in.extra.x;
        float pitch = in.extra.y;
        float drift = in.extra.z;

        float r2 = dot(d, d);
        float z = sqrt(max(0.0, 1.0 - r2));
        float3 N = normalize(float3(d.x, d.y, z * 0.68));

        float3 L = normalize(float3(sin(yaw * 1.65) * 0.92, -sin(pitch * 1.45) * 0.76 + 0.22, 0.48));
        float ndotl = clamp(dot(N, L), 0.0, 1.0);
        float backCrescent = clamp(dot(N, -L), 0.0, 1.0) * 0.35;

        float voidRadius = 0.62;
        float insideVoid = 1.0 - smoothstep(voidRadius - 0.025, voidRadius + 0.015, r);
        float outsideVoid = smoothstep(voidRadius - 0.015, voidRadius + 0.028, r);

        float rimBand = exp(-pow((r - 0.655) / 0.085, 2.0));
        float fresnel = pow(1.0 - z, 2.4) * smoothstep(1.0, 0.70, r);
        float angle = atan2(d.y, d.x);
        float plasmaRipple = 0.86 + 0.14 * sin(angle * 3.0 - drift * 0.9 + r * 12.0);

        float innerLip = exp(-pow((r - 0.628) / 0.022, 2.0)) * (0.68 + 0.48 * ndotl);
        float hollowRim = smoothstep(0.36, 0.61, r) * insideVoid * (0.12 + 0.18 * ndotl);

        float outerGlow = (rimBand * (0.64 + 0.66 * ndotl + backCrescent) + fresnel * (0.45 + 0.55 * ndotl)) * plasmaRipple * outsideVoid;
        float corona = exp(-pow((r - 0.66) / 0.22, 2.0)) * 0.34 * outsideVoid;

        float3 kitTint = in.color.rgb;
        float3 warmEdge = float3(1.00, 0.93, 0.76);
        float3 hotCore = float3(1.00, 0.99, 0.96);

        float3 rimCol = mix(kitTint, warmEdge, clamp(innerLip * 0.75 + ndotl * 0.32, 0.0, 1.0));
        rimCol = mix(rimCol, hotCore, clamp(innerLip * 0.85 * (0.55 + 0.45 * ndotl), 0.0, 1.0));

        float lightEnergy = clamp(innerLip + outerGlow * 0.92 + corona + hollowRim, 0.0, 1.0);
        float totalAlpha = clamp(max(insideVoid * 0.985, lightEnergy) * in.color.a, 0.0, 1.0);

        float3 voidBlack = float3(0.006, 0.007, 0.012);
        float3 finalCol = mix(voidBlack, rimCol, clamp(lightEnergy, 0.0, 1.0));
        return float4(finalCol * totalAlpha, totalAlpha);
    }

    // 4: Interstellar Gargantua Black Hole (Background centerpiece)
    if (in.styleKind > 3.5) {
        float ca = cos(in.extra.x);
        float sa = sin(in.extra.x);
        float2 rot = float2(d.x * ca - d.y * sa, d.x * sa + d.y * ca);
        float rr = length(rot);
        float closeness = in.extra.y;
        float warpFlash = in.extra.z;
        float drift = in.extra.w;
        float angle = atan2(rot.y, rot.x);

        float eventR = 0.285;
        float outsideVoid = smoothstep(eventR - 0.012, eventR + 0.018, rr);
        float insideVoid = 1.0 - smoothstep(eventR - 0.014, eventR + 0.008, rr);

        float pWidth = mix(0.020, 0.017, closeness);
        float pDist = (rr - (eventR + 0.014)) / pWidth;
        float photonRing = exp(-pDist * pDist) * (1.15 + 0.16 * closeness + 0.22 * warpFlash) * outsideVoid;

        float archR = length(float2(rot.x * 0.96, rot.y * 1.05));
        float uDist = (archR - 0.395) / 0.095;
        float lDist = (archR - 0.375) / 0.082;
        float upperArch = exp(-uDist * uDist) * smoothstep(0.14, -0.28, rot.y) * outsideVoid;
        float lowerArch = exp(-lDist * lDist) * smoothstep(-0.14, 0.30, rot.y) * 0.84 * outsideVoid;

        float archFreq = mix(34.0, 44.0, closeness);
        float archStriations = 0.78 + 0.22 * sin(archR * archFreq - drift * 1.1 + cos(angle * 2.0) * 1.4);
        float lensingGlow = (upperArch + lowerArch) * archStriations;

        float curveOffset = 0.038 * (1.0 - clamp(rot.x * rot.x * 1.35, 0.0, 1.0));
        float diskY = rot.y - curveOffset;
        float diskThick = 0.050 + 0.032 * abs(rot.x);
        float dRatio = diskY / diskThick;
        float diskMask = exp(-dRatio * dRatio) * smoothstep(1.0, 0.22, abs(rot.x));
        float ringFreq = mix(26.0, 36.0, closeness);
        float diskRings = 0.72 + 0.28 * sin(abs(rot.x) * ringFreq - drift * 1.45 + rot.y * 10.0);
        float frontDisk = diskMask * diskRings * (1.12 + 0.12 * closeness);

        float outerHalo = exp(-rr * rr * 4.2) * (0.22 + 0.08 * closeness + 0.14 * warpFlash) * outsideVoid;

        float tempPhase = 0.5 + 0.5 * sin(angle * 2.0 - drift * 0.85 + rr * 5.0);
        float doppler = clamp(0.55 - rot.x * 0.28, 0.25, 0.85);
        float heat = clamp(tempPhase * 0.45 + doppler * 0.55, 0.0, 1.0);

        float3 deepOrange = float3(0.76, 0.27, 0.07);
        float3 warmAmber  = float3(0.98, 0.62, 0.21);
        float3 paleGold   = float3(1.00, 0.88, 0.56);
        float3 hotWhite   = float3(1.00, 0.98, 0.91);

        float3 ringCol = mix(deepOrange, warmAmber, clamp(heat * 1.3, 0.0, 1.0));
        ringCol = mix(ringCol, paleGold, clamp((lensingGlow + frontDisk) * 0.68, 0.0, 1.0));
        ringCol = mix(ringCol, hotWhite, clamp(photonRing * 0.82 + frontDisk * 0.36 + warpFlash * 0.25, 0.0, 1.0));

        float lightIntensity = clamp(photonRing + lensingGlow * 0.96 + frontDisk + outerHalo, 0.0, 1.0);
        float totalAlpha = clamp(max(insideVoid * 0.98, lightIntensity) * in.color.a, 0.0, 1.0);

        float3 voidBlack = float3(0.008, 0.009, 0.014);
        float3 finalCol = mix(voidBlack, ringCol, clamp(lightIntensity, 0.0, 1.0));
        return float4(finalCol * totalAlpha, totalAlpha);
    }

    // 3: Milky Way Spiral Galaxy (Drum Kits Macro View)
    if (in.styleKind > 2.5) {
        float ca = cos(in.extra.x);
        float sa = sin(in.extra.x);
        float2 rot = float2(d.x * ca - d.y * sa, d.x * sa + d.y * ca);
        float2 disk = float2(rot.x, rot.y / max(in.extra.y, 0.34));
        float dr = length(disk);
        if (dr > 1.0) { discard_fragment(); }

        float angle = atan2(disk.y, disk.x);
        float twist = log(max(dr, 0.05)) * 4.1;
        float primaryWave = cos(angle * 2.0 - twist);
        float arms = pow(clamp(primaryWave * 0.5 + 0.5, 0.0, 1.0), 1.9);

        float dustWave = cos(angle * 2.0 - twist + 0.85);
        float dustLane = smoothstep(0.35, 0.95, dustWave) * smoothstep(0.18, 0.68, dr) * 0.48;

        float subWave = cos(angle * 4.0 - twist * 1.28 + 1.1);
        float subArms = pow(clamp(subWave * 0.5 + 0.5, 0.0, 1.0), 2.8) * 0.44;

        float driftPhase = in.extra.w;
        float cloudDrift = 0.5 + 0.5 * sin(dr * 9.5 - angle * 2.0 - driftPhase);
        float cloudShimmer = 0.80 + 0.28 * cloudDrift;

        float dustNoise = fract(sin(dot(floor(disk * 24.0), float2(12.9898, 78.233))) * 43758.5453);
        float sparkles = smoothstep(0.84, 0.99, dustNoise) * smoothstep(0.95, 0.14, dr) * (0.42 + 0.58 * arms);

        float radialFade = exp(-dr * dr * 2.75) * smoothstep(1.0, 0.58, dr);
        float armIntensity = max(0.0, (arms * 0.84 + subArms + 0.12) * cloudShimmer - dustLane) * radialFade;
        float coreBulge = exp(-dr * dr * 13.5);
        float innerCore = exp(-dr * dr * 42.0);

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

    // 1: Standard Cluster Interstellar Nebula Gas Cloud
    if (in.styleKind > 0.5 && in.styleKind < 1.5) {
        float cloud = exp(-r * r * 3.8);
        float a = cloud * in.color.a;
        return float4(in.color.rgb * a, a);
    }

    // 0: Crisp Star + Halo + Optional 4-Point Diffraction Glint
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

// -------------------------------------------------------------------------
// 2. UNIVERSE 4-Line 3D Multi-Plane Nebula Quad Pipeline (Non-Whirlpool FBM + Dust Cut)
//    Optimized for weaker iPads: early radial discard, FP32 hash stability + FP16 color/blend,
//    CPU-precomputed grazing & distance fade, and adaptive 2/3-octave thermal scaling.
// -------------------------------------------------------------------------

struct NebulaQuadVertex {
    float4 clipPos;
    float4 uvParams;
    float4 styleParams;
};

struct NebulaQuadOut {
    float4 position [[position]];
    float2 uv;
    float2 seedAngle;
    half4 styleParams;
};

vertex NebulaQuadOut drumbaNebulaVertex(
    const device NebulaQuadVertex* verts [[buffer(0)]],
    uint vid [[vertex_id]]
) {
    NebulaQuadVertex v = verts[vid];
    NebulaQuadOut out;
    out.position = v.clipPos;
    out.uv = v.uvParams.xy;
    out.seedAngle = v.uvParams.zw;
    out.styleParams = half4(v.styleParams);
    return out;
}

inline float nebHash21(float2 p) {
    p = fract(p * float2(234.34, 435.345));
    p += dot(p, p + 34.23);
    return fract(p.x * p.y);
}

inline float nebVnoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = nebHash21(i);
    float b = nebHash21(i + float2(1.0, 0.0));
    float c = nebHash21(i + float2(0.0, 1.0));
    float d = nebHash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

inline float nebFbm(float2 p, half octaves) {
    float sum = 0.55 * nebVnoise(p);
    const float2x2 rot = float2x2(0.80, 0.60, -0.60, 0.80);
    p = rot * p * 2.06 + float2(11.3, 5.7);
    sum += 0.275 * nebVnoise(p);
    if (octaves > 2.5h) {
        p = rot * p * 2.06 + float2(11.3, 5.7);
        sum += 0.1375 * nebVnoise(p);
    }
    return sum;
}

inline float nebRidged2(float2 p) {
    float n0 = nebVnoise(p);
    float r0 = 1.0 - abs(n0 * 2.0 - 1.0);
    const float2x2 rot = float2x2(0.86, -0.50, 0.50, 0.86);
    float2 p1 = rot * p * 2.15 + float2(4.1, 8.9);
    float n1 = nebVnoise(p1);
    float r1 = 1.0 - abs(n1 * 2.0 - 1.0);
    return 0.60 * (r0 * r0) + 0.30 * (r1 * r1);
}

fragment half4 drumbaNebulaFragment(NebulaQuadOut in [[stage_in]]) {
    // 1. Fast early-out radial ellipse discard (skips ~25% of quad pixels before any noise)
    half2 p = half2(in.uv) * 2.0h - 1.0h;
    half r2 = dot(p, p);
    if (r2 >= 0.96h) { discard_fragment(); }
    half softEdge = 1.0h - smoothstep(0.14h, 0.98h, sqrt(r2));
    if (softEdge <= 0.01h) { discard_fragment(); }

    half tintMix = in.styleParams.x;
    half dustCut = in.styleParams.y;
    half planeAlpha = in.styleParams.z;
    half octaves = in.styleParams.w;

    float ang = in.seedAngle.y;
    float ca = cos(ang);
    float sa = sin(ang);
    float2 pf = float2(p);
    float2 rotP = float2(pf.x * ca - pf.y * sa, pf.x * sa + pf.y * ca);
    float seed = in.seedAngle.x;
    float2 uv = rotP * 1.45 + float2(seed * 0.13, seed * 0.09);

    // 2. Non-whirlpool FBM domain warp
    float2 warp = float2(
        nebFbm(uv * 1.25, octaves),
        nebFbm(uv * 1.25 + float2(5.2, 1.3), octaves)
    );
    half gas = half(nebFbm(uv * 1.65 + warp * 1.30, octaves));
    half cloudMask = smoothstep(0.24h, 0.86h, gas) * softEdge;
    if (cloudMask <= 0.008h) { discard_fragment(); }

    // 3. Dark dust lanes carved through emission clouds
    half dustRaw = half(nebRidged2(uv * 2.45 - warp * 0.90));
    half dustLane = smoothstep(dustCut, dustCut + 0.30h, dustRaw);
    half density = max(cloudMask * (1.0h - dustLane * 0.90h), 0.0h);

    half alpha = clamp(density * planeAlpha, 0.0h, 1.0h);
    if (alpha <= 0.006h) { discard_fragment(); }

    // 4. NASA-style slate-teal & warm-amber dust palette (FP16)
    half3 coolCol = mix(half3(0.05h, 0.10h, 0.26h), half3(0.12h, 0.44h, 0.58h), smoothstep(0.20h, 0.85h, density));
    half3 warmCol = mix(half3(0.22h, 0.09h, 0.17h), half3(0.88h, 0.54h, 0.28h), smoothstep(0.24h, 0.92h, density));
    half3 col = mix(coolCol, warmCol, tintMix);
    col *= mix(1.0h, 0.12h, dustLane * smoothstep(0.12h, 0.72h, cloudMask));

    return half4(col * alpha, alpha);
}
"""

private struct DrumbaMetalPipelines {
    let point: MTLRenderPipelineState
    let nebula: MTLRenderPipelineState
}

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

private func buildDrumbaMetalPipelines(device: MTLDevice, pixelFormat: MTLPixelFormat) -> DrumbaMetalPipelines? {
    guard let library = try? device.makeLibrary(source: drumbaMetalShaderSource, options: nil),
          let starV = library.makeFunction(name: "drumbaStarVertex"),
          let starF = library.makeFunction(name: "drumbaStarFragment"),
          let nebV = library.makeFunction(name: "drumbaNebulaVertex"),
          let nebF = library.makeFunction(name: "drumbaNebulaFragment") else {
        return nil
    }

    func makePremulPipeline(v: MTLFunction, f: MTLFunction) -> MTLRenderPipelineState? {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = v
        desc.fragmentFunction = f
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

    guard let pointPS = makePremulPipeline(v: starV, f: starF),
          let nebPS = makePremulPipeline(v: nebV, f: nebF) else {
        return nil
    }
    return DrumbaMetalPipelines(point: pointPS, nebula: nebPS)
}

@inline(__always)
private func cpuSmoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    let t = min(max((x - edge0) / max(edge1 - edge0, 1e-6), 0.0), 1.0)
    return t * t * (3.0 - 2.0 * t)
}

// MARK: - One-Shots Metal GPU Renderer (Cluster Galaxies + 4-Line 3D UNIVERSE Nebula + 300ms Warp + Black Hole)

struct ConstellationMetalCanvas: UIViewRepresentable {
    let camera: StarfieldCameraRig
    let gyro: GyroParallaxSensor
    let samples: [SampleItem]
    let selectedSampleID: UUID?
    let focusedGalaxy: SampleGalaxy?
    let isUniverseMode: Bool
    let viewStyle: ConstellationViewStyle
    let zoomNorm: Double
    let isDraggingReticle: Bool
    let reticleNorm: CGPoint
    let nebulaSnapshot: UniverseNebulaSnapshot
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
        c.isUniverseMode = isUniverseMode
        c.viewStyle = viewStyle
        c.zoomNorm = zoomNorm
        c.isDraggingReticle = isDraggingReticle
        c.reticleNorm = reticleNorm
        c.nebulaSnapshot = nebulaSnapshot
        c.onAuditionSample = onAuditionSample
        configureMetalDrawableScale(uiView, viewStyle: viewStyle)
        c.updateTargetFps(on: uiView)
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        private struct BuiltNebulaPlane {
            let depth: Double
            let v0: MetalNebulaQuadVertex
            let v1: MetalNebulaQuadVertex
            let v2: MetalNebulaQuadVertex
            let v3: MetalNebulaQuadVertex
        }

        let camera: StarfieldCameraRig
        let gyro: GyroParallaxSensor
        var samples: [SampleItem] = []
        var selectedSampleID: UUID? = nil
        var focusedGalaxy: SampleGalaxy? = nil
        var isUniverseMode: Bool = false
        var viewStyle: ConstellationViewStyle = .pixel
        var zoomNorm: Double = 0
        var isDraggingReticle: Bool = false
        var reticleNorm: CGPoint = CGPoint(x: 0.34, y: 0.58)
        var nebulaSnapshot: UniverseNebulaSnapshot = .defaultValue()
        var onAuditionSample: (SampleItem, Bool) -> Void
        let onMetalFailed: () -> Void

        private var device: MTLDevice?
        private var commandQueue: MTLCommandQueue?
        private var pipelines: DrumbaMetalPipelines?

        // Reusable shared Metal buffers (zero per-frame allocations)
        private var pointBuffer: MTLBuffer?
        private var pointCapacity: Int = 0
        private var bgPointVerts: [MetalPointVertex] = []
        private var starPointVerts: [MetalPointVertex] = []
        private var starDepths: [Double] = []

        private var nebulaBuffer: MTLBuffer?
        private var nebulaCapacity: Int = 0
        private var builtPlanes: [BuiltNebulaPlane] = []
        private var nebulaQuadVerts: [MetalNebulaQuadVertex] = []
        private var nebulaPlaneDepths: [Double] = []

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
            if let ps = buildDrumbaMetalPipelines(device: device, pixelFormat: pixelFormat) {
                self.pipelines = ps
            } else {
                DispatchQueue.main.async { self.onMetalFailed() }
            }
        }

        func updateTargetFps(on view: MTKView) {
            let thermal = ProcessInfo.processInfo.thermalState
            let desiredFps: Int
            if camera.isWarping {
                desiredFps = 60
            } else if isUniverseMode && nebulaSnapshot.use24FpsEco {
                desiredFps = 24
            } else if thermal == .serious || thermal == .critical {
                desiredFps = 30
            } else {
                desiredFps = 60
            }
            if view.preferredFramesPerSecond != desiredFps {
                view.preferredFramesPerSecond = desiredFps
            }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            let viewSize = view.bounds.size
            guard viewSize.width > 1, viewSize.height > 1 else { return }

            configureMetalDrawableScale(view, viewStyle: viewStyle)
            updateTargetFps(on: view)
            guard view.drawableSize.width >= 1, view.drawableSize.height >= 1 else { return }

            guard let device = device,
                  let queue = commandQueue,
                  let pipelines = pipelines,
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

            bgPointVerts.removeAll(keepingCapacity: true)
            starPointVerts.removeAll(keepingCapacity: true)
            starDepths.removeAll(keepingCapacity: true)
            builtPlanes.removeAll(keepingCapacity: true)
            nebulaQuadVerts.removeAll(keepingCapacity: true)
            nebulaPlaneDepths.removeAll(keepingCapacity: true)

            let (focal, effDist) = camera.effectiveFocalAndDist(zoomNorm: zoomNorm, size: viewSize)
            let camWorldPos = camera.cameraWorldPosition(effYaw: effYaw, effPitch: effPitch, effDist: effDist)
            let isShipView = (focusedGalaxy != nil) && (camera.universeBlend < 0.5)
            let isPixel = (viewStyle == .pixel)
            let ub = Float(camera.universeBlend)
            let warp = Float(camera.warpIntensity)
            let warpDir = camera.warpDirection
            let bhPt = camera.lastBlackHoleScreenPt
            let slowDrift = Float(now.truncatingRemainder(dividingBy: 628.0) * 0.55)

            // 1. Deep-space background dust stars
            for dust in camera.dustStars {
                if let dp = camera.project(
                    wx: dust.x, wy: dust.y, wz: dust.z,
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal * 0.72, effDist: effDist + 1.2,
                    size: viewSize
                ) {
                    if dp.pt.x < -14 || dp.pt.x > viewSize.width + 14 || dp.pt.y < -14 || dp.pt.y > viewSize.height + 14 { continue }
                    if warp > 0.04 {
                        let dx = Float(dp.pt.x - bhPt.x)
                        let dy = Float(dp.pt.y - bhPt.y)
                        let distNorm = min(hypot(dx, dy) / max(Float(viewSize.width) * 0.45, 1.0), 1.4)
                        let streakAng = atan2(dy, dx)
                        let streakPx = min(max((12.0 + 48.0 * warp * (0.45 + distNorm)) * drawableScale, 8.0), 160.0)
                        bgPointVerts.append(MetalPointVertex(
                            positionNDC: toNDC(dp.pt),
                            pointSizePx: streakPx,
                            styleKind: 7,
                            color: SIMD4<Float>(0.88, 0.94, 1.0, Float(dust.alpha) * (1.0 + warp * 0.9)),
                            extra: SIMD4<Float>(streakAng, warp, 0.75, warpDir)
                        ))
                    } else {
                        let px = max(isPixel ? 1.5 : 2.0, Float(dust.radius * 3.0) * drawableScale)
                        bgPointVerts.append(MetalPointVertex(
                            positionNDC: toNDC(dp.pt),
                            pointSizePx: px,
                            styleKind: 0,
                            color: SIMD4<Float>(1, 1, 1, Float(dust.alpha)),
                            extra: SIMD4<Float>(0.9, 0.0, 0.0, 0)
                        ))
                    }
                }
            }

            // 2. Interstellar Gargantua Black Hole — ALWAYS behind all clouds & stars
            let bhWorld = camera.blackHoleWorldAnchor()
            if let bhProj = camera.project(
                wx: bhWorld.x, wy: bhWorld.y, wz: bhWorld.z,
                effYaw: effYaw, effPitch: effPitch,
                focal: focal, effDist: effDist,
                size: viewSize
            ) {
                let clusterPts = Float(min(max(bhProj.scale * 0.88, 92.0), 106.0))
                let universePts = Float(min(max(bhProj.scale * 1.18, 124.0), 144.0))
                let bhRadiusPts = clusterPts + (universePts - clusterPts) * ub + warp * 12.0
                let bhPx = min(bhRadiusPts * 2.0 * drawableScale, 508.0)

                let clusterAlpha: Float = isShipView ? 0.34 : 0.86
                let bhAlpha: Float = clusterAlpha + (0.94 - clusterAlpha) * ub

                bgPointVerts.append(MetalPointVertex(
                    positionNDC: toNDC(bhProj.pt),
                    pointSizePx: max(bhPx, 36.0),
                    styleKind: 4,
                    color: SIMD4<Float>(1.0, 0.72, 0.32, bhAlpha),
                    extra: SIMD4<Float>(-0.05, ub, warp, slowDrift)
                ))
            }

            // 3A. Cluster Mode Galaxy Nebula Gas Clouds (unchanged for Cluster mode)
            let clusterWeight = 1.0 - ub
            if clusterWeight > 0.01 {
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

                    bgPointVerts.append(MetalPointVertex(
                        positionNDC: toNDC(gp.pt),
                        pointSizePx: min(nebR * 2.0 * drawableScale, 420.0),
                        styleKind: 1,
                        color: SIMD4<Float>(outer.0, outer.1, outer.2, (isDimmed ? 0.025 : 0.13) * clusterWeight),
                        extra: .zero
                    ))

                    if !isPixel {
                        let offPt = CGPoint(x: gp.pt.x + gp.scale * 0.05, y: gp.pt.y - gp.scale * 0.025)
                        bgPointVerts.append(MetalPointVertex(
                            positionNDC: toNDC(offPt),
                            pointSizePx: min(nebR * 1.35 * drawableScale, 360.0),
                            styleKind: 1,
                            color: SIMD4<Float>(mid.0, mid.1, mid.2, (isDimmed ? 0.02 : 0.15) * clusterWeight),
                            extra: .zero
                        ))
                    }
                }
            }

            // 3B. UNIVERSE Mode 4-Line 3D Cross-Hatch Multi-Plane Nebula Quads
            //     With CPU grazing-angle & frustum culling + live thermal/low-RAM octave & cap adaptation
            if ub > 0.01 {
                let thermal = ProcessInfo.processInfo.thermalState
                let memGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
                let isHot = (thermal == .serious || thermal == .critical)
                let isWarmOrLowMem = isHot || thermal == .fair || memGB < 3.8

                let octaves: Float = isWarmOrLowMem ? 2.0 : 3.0
                let maxAllowedPerLine = isHot ? 6 : (isPixel ? 14 : UniverseNebulaGeometry.maxPlanesPerLine)
                let planesPerLine = min(max(nebulaSnapshot.planesPerLine, 3), maxAllowedPerLine)
                let spread = nebulaSnapshot.spread
                let dustCut = Float(nebulaSnapshot.dustCut)
                let baseOpacity = nebulaSnapshot.opacity
                let cloudFade = Double(ub * (1.0 - warp * 0.55))

                for lineID in UniverseNebulaLineID.allCases {
                    let cfg = nebulaSnapshot.config(for: lineID)
                    guard cfg.visible, let slots = UniverseNebulaGeometry.slotsByLine[lineID] else { continue }

                    let dir = lineID.dir
                    let perp = lineID.perp
                    let perpJitterScale = 0.55 + cfg.depthVolume * 0.22
                    let sizeSpreadScale = 0.78 + spread * 0.25

                    for pi in 0..<planesPerLine {
                        let slot = slots[pi]
                        let sBase = planesPerLine == 1 ? 0.0 : (Double(pi) / Double(planesPerLine - 1)) * 2.0 - 1.0
                        let s = min(max(sBase + slot.jitterAlong, -1.0), 1.0)
                        let spine = UniverseNebulaGeometry.evalSpinePoint(lineID: lineID, config: cfg, s: s, spread: spread)

                        let center = SIMD3<Double>(
                            spine.x + perp.x * slot.jitterPerp * perpJitterScale,
                            spine.y + perp.y * slot.jitterPerp * perpJitterScale,
                            spine.z + slot.jitterZ * cfg.depthVolume
                        )

                        // 3D orientation (Euler Z * Y * X) matching sandbox Card Tilt + 3D U-bend depth slope
                        let curveSlope = atan(s * cfg.bend * 0.85)
                        let rx = slot.rotX * cfg.cardTilt + curveSlope * dir.y * 0.55
                        let ry = slot.rotY * cfg.cardTilt - curveSlope * dir.x * 0.55
                        let rz = slot.rotZ

                        let cx = cos(rx), sx = sin(rx)
                        let cy = cos(ry), sy = sin(ry)
                        let cz = cos(rz), sz = sin(rz)

                        let axisX = SIMD3<Double>(cy * cz, cy * sz, -sy)
                        let axisY = SIMD3<Double>(cz * sx * sy - cx * sz, cx * cz + sx * sy * sz, cy * sx)
                        let normal = SIMD3<Double>(cx * cz * sy + sx * sz, -cz * sx + cx * sy * sz, cx * cy)

                        // CPU Early-Out 1: Grazing-angle fade (skip edge-on planes completely)
                        let toCam = camWorldPos - center
                        let camDist = simd_length(toCam)
                        guard camDist > 0.16 else { continue }
                        let facing = abs(simd_dot(normal, toCam / camDist))
                        let grazingFade = cpuSmoothstep(0.08, 0.56, facing)
                        if grazingFade <= 0.01 { continue }

                        // CPU Early-Out 2: Near/Far distance fade into pure black
                        let halfW = slot.scaleX * sizeSpreadScale * 0.5
                        let halfH = slot.scaleY * sizeSpreadScale * 0.5
                        let halfDiag = hypot(halfW, halfH)
                        let nearMin = max(0.20, halfDiag * 0.55)
                        let nearFade = cpuSmoothstep(nearMin, nearMin + 0.36, camDist)
                        let farFade = 1.0 - cpuSmoothstep(6.2, 11.2, camDist)
                        let planeAlpha = grazingFade * nearFade * farFade * baseOpacity * Double(slot.alphaWeight) * cloudFade
                        if planeAlpha <= 0.008 { continue }

                        // Project 4 tilted 3D corners into perspective-correct clip coordinates
                        let offX = axisX * halfW
                        let offY = axisY * halfH
                        let c0 = center - offX - offY // UV (0, 0)
                        let c1 = center + offX - offY // UV (1, 0)
                        let c2 = center - offX + offY // UV (0, 1)
                        let c3 = center + offX + offY // UV (1, 1)

                        guard let p0 = camera.project(wx: c0.x, wy: c0.y, wz: c0.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: viewSize),
                              let p1 = camera.project(wx: c1.x, wy: c1.y, wz: c1.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: viewSize),
                              let p2 = camera.project(wx: c2.x, wy: c2.y, wz: c2.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: viewSize),
                              let p3 = camera.project(wx: c3.x, wy: c3.y, wz: c3.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: viewSize) else {
                            continue
                        }

                        // CPU Early-Out 3: Screen-space bounding-box frustum cull
                        let minX = min(min(p0.pt.x, p1.pt.x), min(p2.pt.x, p3.pt.x))
                        let maxX = max(max(p0.pt.x, p1.pt.x), max(p2.pt.x, p3.pt.x))
                        let minY = min(min(p0.pt.y, p1.pt.y), min(p2.pt.y, p3.pt.y))
                        let maxY = max(max(p0.pt.y, p1.pt.y), max(p2.pt.y, p3.pt.y))
                        if maxX < 0 || minX > viewSize.width || maxY < 0 || minY > viewSize.height {
                            continue
                        }

                        let centerDepth = (p0.depth + p1.depth + p2.depth + p3.depth) * 0.25
                        let style = SIMD4<Float>(slot.tintMix, dustCut, Float(planeAlpha), octaves)

                        @inline(__always)
                        func makeCorner(_ proj: (pt: CGPoint, depth: Double, scale: Double), _ u: Float, _ v: Float) -> MetalNebulaQuadVertex {
                            let ndc = toNDC(proj.pt)
                            let w = Float(proj.depth)
                            return MetalNebulaQuadVertex(
                                clipPos: SIMD4<Float>(ndc.x * w, ndc.y * w, 0.0, w),
                                uvParams: SIMD4<Float>(u, v, slot.seedOffset, slot.uvAngle),
                                styleParams: style
                            )
                        }

                        builtPlanes.append(BuiltNebulaPlane(
                            depth: centerDepth,
                            v0: makeCorner(p0, 0.0, 0.0),
                            v1: makeCorner(p1, 1.0, 0.0),
                            v2: makeCorner(p2, 0.0, 1.0),
                            v3: makeCorner(p3, 1.0, 1.0)
                        ))
                    }
                }

                // Back-to-front depth sort (farthest first)
                builtPlanes.sort { $0.depth > $1.depth }
                nebulaQuadVerts.reserveCapacity(builtPlanes.count * 6)
                nebulaPlaneDepths.reserveCapacity(builtPlanes.count)
                for bp in builtPlanes {
                    nebulaPlaneDepths.append(bp.depth)
                    nebulaQuadVerts.append(bp.v0)
                    nebulaQuadVerts.append(bp.v1)
                    nebulaQuadVerts.append(bp.v2)
                    nebulaQuadVerts.append(bp.v2)
                    nebulaQuadVerts.append(bp.v1)
                    nebulaQuadVerts.append(bp.v3)
                }
            }

            // 4. Depth-Sorted Sample Stars & Central Sun
            let sunProj = (clusterWeight > 0.02) ? camera.lastSunProj : nil
            let sunDepth = sunProj?.depth ?? -999.0
            var sunDrawn = false
            let densityScale: Float = samples.count > 1200 ? 0.78 : (samples.count > 500 ? 0.90 : 1.0)
            let refDepth = isShipView ? 0.72 : (2.20 - 0.25 * Double(ub))

            func appendSun(_ sp: (pt: CGPoint, depth: Double, scale: Double)) {
                let sunAlpha = clusterWeight
                guard sunAlpha > 0.01 else { return }
                if warp > 0.06 {
                    let dx = Float(sp.pt.x - bhPt.x)
                    let dy = Float(sp.pt.y - bhPt.y)
                    let streakAng = atan2(dy, dx)
                    let streakPx = min(max((44.0 + 110.0 * warp) * drawableScale, 20.0), 280.0)
                    starPointVerts.append(MetalPointVertex(
                        positionNDC: toNDC(sp.pt),
                        pointSizePx: streakPx,
                        styleKind: 7,
                        color: SIMD4<Float>(1.0, 0.86, 0.48, sunAlpha),
                        extra: SIMD4<Float>(streakAng, warp, 0.95, warpDir)
                    ))
                    starDepths.append(sp.depth)
                } else {
                    let pulse = Float(1.0 + 0.045 * sin(now * 1.9))
                    let coreR = min(max(Float(sp.scale * 0.068) * pulse, isShipView ? 9.0 : 14.0), 24.0)
                    let spritePx = min(coreR * 5.2 * drawableScale, 220.0)
                    starPointVerts.append(MetalPointVertex(
                        positionNDC: toNDC(sp.pt),
                        pointSizePx: max(spritePx, 6.0),
                        styleKind: 2,
                        color: SIMD4<Float>(1.0, 0.78, 0.34, sunAlpha),
                        extra: .zero
                    ))
                    starDepths.append(sp.depth)
                }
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
                let depthAlpha = Float(min(max(0.36 + 0.64 * (refDepth / p.depth), 0.30), 1.0)) * (isDimmed ? 0.28 : 1.0)

                let w = item.traditionalWildScore
                let cRgb = w < 0.35 ? item.galaxy.coreRGB : (w < 0.70 ? item.galaxy.midRGB : item.galaxy.outerRGB)
                let uTraits = camera.universeTraits(for: item)
                let uRgb = uTraits.rgb
                let rgb: (Float, Float, Float) = (
                    cRgb.0 + (uRgb.0 - cRgb.0) * ub,
                    cRgb.1 + (uRgb.1 - cRgb.1) * ub,
                    cRgb.2 + (uRgb.2 - cRgb.2) * ub
                )

                if warp > 0.04 {
                    let dx = Float(p.screenPt.x - bhPt.x)
                    let dy = Float(p.screenPt.y - bhPt.y)
                    let distNorm = min(hypot(dx, dy) / max(Float(viewSize.width) * 0.42, 1.0), 1.5)
                    let streakAng = atan2(dy, dx)
                    let streakPts = (14.0 + 58.0 * warp * (0.35 + distNorm)) * max(0.75, depthRatio * 0.75)
                    let streakPx = min(max(streakPts * drawableScale, 8.0), 220.0)
                    starPointVerts.append(MetalPointVertex(
                        positionNDC: toNDC(p.screenPt),
                        pointSizePx: streakPx,
                        styleKind: 7,
                        color: SIMD4<Float>(rgb.0, rgb.1, rgb.2, min(1.0, depthAlpha * (1.0 + warp * 0.5))),
                        extra: SIMD4<Float>(streakAng, warp, 0.70, warpDir)
                    ))
                    starDepths.append(p.depth)
                    continue
                }

                let baseDot: Float = isSelected
                    ? 4.4
                    : ((isShipView ? 2.2 : (1.7 + 0.35 * ub)) * depthRatio * densityScale)
                let dotR = min(max(baseDot, 1.0), isSelected ? 4.8 : 4.4)

                let glintWave = sin(now * 2.6 + Double(p.sampleIndex) * 2.17 + Double(uTraits.twinkleSeed) * 0.13)
                let glintStrength: Float = {
                    if isSelected { return 0.95 }
                    if isDimmed { return 0.0 }
                    if ub > 0.45 {
                        if uTraits.twinkleSeed % 6 == 0 {
                            let pulse = Float(0.45 + 0.55 * (glintWave * 0.5 + 0.5))
                            return pulse * (isPixel ? 0.62 : 0.92) * ub
                        }
                        if !isPixel && uTraits.twinkleSeed % 11 == 0 && glintWave > 0.35 {
                            return Float((glintWave - 0.35) / 0.65) * 0.72 * ub
                        }
                    }
                    if !isPixel && p.sampleIndex % 17 == 0 && glintWave > 0.78 {
                        return Float((glintWave - 0.78) / 0.22) * 0.82
                    }
                    return 0.0
                }()

                let spriteRadiusPts = isSelected
                    ? 15.0
                    : (glintStrength > 0.05 ? max(dotR * 3.6, 9.5 + 3.0 * ub) : dotR * 2.6)
                let spritePx = min(max(spriteRadiusPts * 2.0 * drawableScale, isPixel ? 2.0 : 3.0), min(drawableW * 0.25, 160.0))
                let whiteMix: Float = isSelected ? 0.95 : (ub > 0.5 ? 0.72 : (dotR >= 2.2 && !isDimmed ? 0.65 : 0.15))
                let haloAmt: Float = isSelected ? 0.62 : (isPixel ? 0.20 : (0.28 + 0.14 * ub))

                starPointVerts.append(MetalPointVertex(
                    positionNDC: toNDC(p.screenPt),
                    pointSizePx: spritePx,
                    styleKind: 0,
                    color: SIMD4<Float>(rgb.0, rgb.1, rgb.2, depthAlpha),
                    extra: SIMD4<Float>(whiteMix, haloAmt, glintStrength, 0)
                ))
                starDepths.append(p.depth)
            }

            if !sunDrawn, let sp = sunProj {
                appendSun(sp)
            }

            // Upload combined point buffer (bgPointVerts followed by starPointVerts)
            let bgCount = bgPointVerts.count
            let starCount = starPointVerts.count
            let totalPointCount = bgCount + starCount

            if totalPointCount > 0 {
                if pointBuffer == nil || pointCapacity < totalPointCount {
                    let allocCount = max(totalPointCount, 2048)
                    pointBuffer = device.makeBuffer(length: allocCount * MemoryLayout<MetalPointVertex>.stride, options: .storageModeShared)
                    pointCapacity = allocCount
                }
                if let pb = pointBuffer {
                    let stride = MemoryLayout<MetalPointVertex>.stride
                    if bgCount > 0 {
                        bgPointVerts.withUnsafeBytes { raw in
                            if let base = raw.baseAddress {
                                memcpy(pb.contents(), base, raw.count)
                            }
                        }
                    }
                    if starCount > 0 {
                        starPointVerts.withUnsafeBytes { raw in
                            if let base = raw.baseAddress {
                                memcpy(pb.contents().advanced(by: bgCount * stride), base, raw.count)
                            }
                        }
                    }
                }
            }

            // Upload nebula quad buffer
            let totalNebVerts = nebulaQuadVerts.count
            if totalNebVerts > 0 {
                if nebulaBuffer == nil || nebulaCapacity < totalNebVerts {
                    let allocCount = max(totalNebVerts, 512)
                    nebulaBuffer = device.makeBuffer(length: allocCount * MemoryLayout<MetalNebulaQuadVertex>.stride, options: .storageModeShared)
                    nebulaCapacity = allocCount
                }
                if let nb = nebulaBuffer {
                    nebulaQuadVerts.withUnsafeBytes { raw in
                        if let base = raw.baseAddress {
                            memcpy(nb.contents(), base, raw.count)
                        }
                    }
                }
            }

            guard let cmdBuf = queue.makeCommandBuffer(),
                  let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) else { return }

            // Pass A: Background dust, Gargantua Black Hole, and Cluster mode soft clouds
            if bgCount > 0, let pb = pointBuffer {
                encoder.setRenderPipelineState(pipelines.point)
                encoder.setVertexBuffer(pb, offset: 0, index: 0)
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: bgCount)
            }

            // Pass B: True 3D depth-interleaved Sample Stars & 4-Line UNIVERSE Nebula Quads
            //         Bucketed into up to 6 depth slices so clouds physically pass in front of / behind
            //         stars as you adjust Front/Back & 3D U-Bend with minimal pipeline switches.
            let planeCount = nebulaPlaneDepths.count
            if planeCount == 0 {
                if starCount > 0, let pb = pointBuffer {
                    encoder.setRenderPipelineState(pipelines.point)
                    encoder.setVertexBuffer(pb, offset: 0, index: 0)
                    encoder.drawPrimitives(type: .point, vertexStart: bgCount, vertexCount: starCount)
                }
            } else if let nb = nebulaBuffer {
                let sliceCount = min(6, planeCount)
                var starCursor = 0
                var planeCursor = 0

                for slice in 0..<sliceCount {
                    let nextPlaneEnd = (slice == sliceCount - 1)
                        ? planeCount
                        : ((slice + 1) * planeCount) / sliceCount
                    guard nextPlaneEnd > planeCursor else { continue }

                    let thresholdDepth = nebulaPlaneDepths[planeCursor]

                    // Draw stars deeper than this nebula slice
                    let starBatchStart = starCursor
                    while starCursor < starCount && starDepths[starCursor] >= thresholdDepth {
                        starCursor += 1
                    }
                    let starBatchLen = starCursor - starBatchStart
                    if starBatchLen > 0, let pb = pointBuffer {
                        encoder.setRenderPipelineState(pipelines.point)
                        encoder.setVertexBuffer(pb, offset: 0, index: 0)
                        encoder.drawPrimitives(type: .point, vertexStart: bgCount + starBatchStart, vertexCount: starBatchLen)
                    }

                    // Draw this back-to-front nebula quad slice
                    let planeBatchLen = nextPlaneEnd - planeCursor
                    encoder.setRenderPipelineState(pipelines.nebula)
                    encoder.setVertexBuffer(nb, offset: 0, index: 0)
                    encoder.drawPrimitives(type: .triangle, vertexStart: planeCursor * 6, vertexCount: planeBatchLen * 6)
                    planeCursor = nextPlaneEnd
                }

                // Draw remaining foreground stars closer than all nebula planes
                if starCursor < starCount, let pb = pointBuffer {
                    encoder.setRenderPipelineState(pipelines.point)
                    encoder.setVertexBuffer(pb, offset: 0, index: 0)
                    encoder.drawPrimitives(type: .point, vertexStart: bgCount + starCursor, vertexCount: starCount - starCursor)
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

// MARK: - Drum Kits Compact Milky Way Cluster + 16-Channel Inspect (With N64/PS1 Curved-Rim Spherical Black Hole Centerpiece)

struct DrumKitMetalCanvas: UIViewRepresentable {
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
            self.pipelineState = buildDrumbaMetalPipelines(device: device, pixelFormat: pixelFormat)?.point
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            let viewSize = view.bounds.size
            guard viewSize.width > 1, viewSize.height > 1 else { return }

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

            // 2. Soft Ambient Galaxy-Cluster Nebula Gas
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
                // 3A. INSPECT MODE: Curved-Rim Spherical Black Hole at (0,0,0) + 16 Spiral Channel Stars
                let kitTint = MilkyWayPalette.tuple(for: kit.colorIndex)
                let centerProj = camera.project(wx: 0, wy: 0, wz: 0, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: viewSize)
                let centerDepth = centerProj?.depth ?? -999.0
                var coreDrawn = false

                func appendInspectBlackHole(_ cp: (pt: CGPoint, depth: Double, scale: Double)) {
                    let radiusPts = min(max(Float(cp.scale * 0.145), 34.0), 76.0)
                    let px = min(max(radiusPts * 2.0 * drawableScale, isPixel ? 26.0 : 48.0), 320.0)
                    vertices.append(MetalPointVertex(
                        positionNDC: toNDC(cp.pt),
                        pointSizePx: px,
                        styleKind: 5,
                        color: SIMD4<Float>(kitTint.0, kitTint.1, kitTint.2, 0.96),
                        extra: SIMD4<Float>(Float(effYaw), Float(effPitch), slowDrift, 0.0)
                    ))
                }

                for node in camera.lastProjectedKitNodes {
                    if !coreDrawn, let cp = centerProj, node.depth < centerDepth {
                        appendInspectBlackHole(cp)
                        coreDrawn = true
                    }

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

                if !coreDrawn, let cp = centerProj {
                    appendInspectBlackHole(cp)
                }
            } else {
                // 3B. MACRO CLUSTER VIEW: Compact Milky Ways with Slow Color-Drift Clouds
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