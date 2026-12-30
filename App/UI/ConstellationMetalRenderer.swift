import SwiftUI
import UIKit
import Metal
import MetalKit
import simd
import CoreMotion
import os

// MARK: - User-Facing Constellation View Style (HD Main Default | PIXEL Secondary — Metal GPU)

enum ConstellationViewStyle: String, CaseIterable, Identifiable, Sendable {
    case hd = "HD"
    case pixel = "PIXEL"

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

// MARK: - Universe Stellar Palette (Calm Sandbox-Style Stars · Wide Upper-Axis Spread · Clear BH Center)

enum UniversePalette {
    static let starRGB: [(Float, Float, Float)] = [
        (0.96, 0.98, 1.00), // Soft Star White
        (0.76, 0.87, 1.00), // Pale Ice Blue
        (1.00, 0.94, 0.84), // Warm Ivory
        (0.85, 0.95, 0.98), // Cool Mist Pearl
        (0.98, 0.88, 0.72), // Soft Champagne Gold
        (0.70, 0.83, 0.99), // Distant Sapphire
        (0.94, 0.95, 0.98)  // Silver Starlight
    ]

    /// Deterministic hash -> wider 3D Universe field with organic upper-axis population
    /// and a clear framing window around the head-on Black Hole centerpiece.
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

        // Expanded organic 3D dome (zoomed-out breathing room, not a tight box)
        let theta = nextUnit() * Double.pi * 2.0
        let radial = 0.28 + pow(nextUnit(), 0.62) * 1.98
        var x = cos(theta) * radial * 1.24
        var z = sin(theta) * radial * 0.92 - 0.18

        // Bias vertical distribution organically into the upper axis above the Black Hole
        let yRaw = nextUnit()
        var y = (pow(yRaw, 0.78) - 0.34) * 2.15 + (nextUnit() - 0.5) * 0.24

        // Clear the center face of the Black Hole on head-on view (keep ~7% subtle depth stars)
        let keepAcrossCenter = (nextUnit() < 0.07)
        if !keepAcrossCenter {
            let bhCenterY = -0.26
            let nx = x / 0.86
            let ny = (y - bhCenterY) / 0.68
            let ellipR = hypot(nx, ny)
            if ellipR < 1.0 {
                let push = (1.06 + nextUnit() * 0.52) / max(ellipR, 0.08)
                x = nx * push * 0.86
                // Prefer arching upward above the Black Hole when pushing out of center
                let pushedY = bhCenterY + ny * push * 0.68
                y = (ny >= -0.25) ? max(pushedY, 0.34 + nextUnit() * 0.55) : pushedY
                z += (nextUnit() - 0.5) * 0.35
            }
        } else {
            // Subtle foreground depth star passing softly in front
            z = 0.35 + nextUnit() * 0.85
        }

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

    // Single continuous zoom state (prevents zoom jumps/snaps during pinch & slider interaction)
    var smoothedZoomNorm: Double = 0.0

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
    var lastBlackHoleRadiusPts: Double = 140.0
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
        for _ in 0..<135 {
            let theta = nextUnit() * Double.pi * 2.0
            let phi = (nextUnit() - 0.5) * Double.pi * 0.85
            let r = 3.2 + nextUnit() * 2.4
            list.append(BackgroundDustStar(
                x: cos(theta) * cos(phi) * r,
                y: sin(phi) * r * 0.78,
                z: sin(theta) * cos(phi) * r,
                radius: CGFloat(0.65 + nextUnit() * 0.95),
                alpha: 0.12 + nextUnit() * 0.24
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

    func snapZoom(_ value: Double) {
        smoothedZoomNorm = min(max(value, 0.0), 1.0)
    }

    func configureGoal(for galaxy: SampleGalaxy?, isUniverse: Bool = false, resetAngles: Bool = true) {
        if isUniverse {
            // Zoomed-out, head-on Interstellar framing with comfortable starfield breathing room
            goalTargetX = 0.0
            goalTargetY = 0.16
            goalTargetZ = 0.0
            goalCamDist = 3.05
            goalInflation = 0.0
            if resetAngles {
                goalYaw = 0.0
                goalPitch = 0.06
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
        let dt = lastTickTime > 0 ? min(max(now - lastTickTime, 0.001), 0.08) : 0.016
        lastTickTime = now

        // Continuous damped zoom prevents pinching / slider snaps
        let clampedGoalZoom = min(max(zoomNorm, 0.0), 1.0)
        let zoomK = 1.0 - exp(-dt * 18.0)
        smoothedZoomNorm += (clampedGoalZoom - smoothedZoomNorm) * zoomK
        if abs(clampedGoalZoom - smoothedZoomNorm) < 0.0004 {
            smoothedZoomNorm = clampedGoalZoom
        }
        panOffset = clampedPan(panOffset, zoomNorm: smoothedZoomNorm, size: canvasSize)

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

            let rem = abs(goalTargetX - targetX) + abs(goalTargetY - targetY) + abs(goalTargetZ - targetZ)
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
        if isDraggingReticle && smoothedZoomNorm > 0.015 && canvasSize.width > 1 && canvasSize.height > 1 {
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
                let clamped = clampedPan(proposed, zoomNorm: smoothedZoomNorm, size: canvasSize)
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
        let z = smoothedZoomNorm
        let baseFocal = Double(size.width) * 0.58
        let warpFOVBoost = 1.0 + warpIntensity * 0.24
        if galaxyInflation > 0.5 && universeBlend < 0.5 {
            let dolly = camDist * (1.0 - 0.55 * z)
            let focal = baseFocal * (1.0 + 0.95 * z) * warpFOVBoost
            return (focal, max(0.24, dolly))
        } else {
            let dist = camDist * (1.0 - 0.22 * z)
            let focal = baseFocal * pow(4.2, z) * warpFOVBoost
            return (focal, max(0.75, dist))
        }
    }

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

    /// Separate Cluster BH anchor (untouched) vs. UNIVERSE Gargantua centerpiece anchor
    func clusterBlackHoleWorldAnchor() -> (x: Double, y: Double, z: Double) {
        (0.0, -0.95, -1.55)
    }

    func universeBlackHoleWorldAnchor() -> (x: Double, y: Double, z: Double) {
        // Calibrated to heightTopPeek = 1.35 & depthZ = -2.40 so BH sits centered with top peeking cleanly
        let bhY = -0.34 + (UniverseBlackHoleBaseline.heightTopPeek - 1.35) * 0.45
        return (0.0, bhY, UniverseBlackHoleBaseline.depthZ)
    }

    func blackHoleWorldAnchor() -> (x: Double, y: Double, z: Double) {
        let c = clusterBlackHoleWorldAnchor()
        let u = universeBlackHoleWorldAnchor()
        let ub = universeBlend
        return (
            c.x + (u.x - c.x) * ub,
            c.y + (u.y - c.y) * ub,
            c.z + (u.z - c.z) * ub
        )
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

    /// Projection-time depth-weighted opposite-side gravitational stretch + horizon lens bend (UNIVERSE stars only).
    /// Foreground stars near the user stay grounded; distant stars behind/near the Black Hole warp smoothly.
    @inline(__always)
    func applyUniverseGravityStretch(
        screenPt: CGPoint,
        depth: Double,
        bhPt: CGPoint,
        bhRadiusPts: Double,
        effYaw: Double,
        viewSize: CGSize,
        blend: Double
    ) -> CGPoint {
        guard blend > 0.01, !isWarping, viewSize.width > 1, viewSize.height > 1 else { return screenPt }

        // 1. Depth weight: close foreground stars (~1.2–2.0) barely move; deep stars (~3.5–6.0) bend strongly
        let depthNorm = min(max((depth - 1.75) / 3.45, 0.0), 1.0)
        let depthWeight = pow(depthNorm, UniverseBlackHoleBaseline.depthFalloff) * blend
        if depthWeight <= 0.002 { return screenPt }

        let vx = Double(screenPt.x - bhPt.x)
        let vy = Double(screenPt.y - bhPt.y)
        let dist = hypot(vx, vy)
        let invDist = 1.0 / max(dist, 1.0)

        // 2. Opposite-side tidal stretch proportional to viewing angle yaw
        let yawSignal = sin(effYaw)
        let sideSign: Double = (yawSignal >= 0.0) ? -1.0 : 1.0
        let relX = (Double(screenPt.x) - Double(viewSize.width) * 0.5) / max(Double(viewSize.width) * 0.5, 1.0)
        let sideAffinity = min(max(0.5 + 0.5 * relX * sideSign, 0.0), 1.0)
        let pullMag = abs(yawSignal) * UniverseBlackHoleBaseline.oppositeSidePull * depthWeight * (0.28 + 0.72 * sideAffinity)
        let radialStretch = pullMag * Double(viewSize.width) * 0.12

        // 3. Horizon Einstein-ring deflection around the Black Hole silhouette
        let lensZone = max(bhRadiusPts * 1.95, 60.0)
        var lensPush: Double = 0.0
        if dist < lensZone * 2.4 {
            let rNorm = max(dist / lensZone, 0.22)
            lensPush = (UniverseBlackHoleBaseline.horizonLensBend * bhRadiusPts * 0.34 * depthWeight) / (rNorm * rNorm + 0.35)
        }

        let totalRadial = radialStretch + lensPush
        let nx = Double(screenPt.x) + vx * invDist * totalRadial
        let ny = Double(screenPt.y) + vy * invDist * (totalRadial * 0.86)
        return CGPoint(x: nx, y: ny)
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
        let ub = universeBlend
        let inUniverse = ub > 0.5

        // Project Black Hole first so depth-weighted star lensing shares its exact screen anchor
        let bhW = blackHoleWorldAnchor()
        if let bhP = project(wx: bhW.x, wy: bhW.y, wz: bhW.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: size) {
            lastBlackHoleScreenPt = bhP.pt
            lastBlackHoleRadiusPts = min(max(bhP.scale * Double(UniverseBlackHoleBaseline.scaleSize) * 1.18, 95.0), Double(max(size.width, size.height)) * 0.82)
        } else {
            lastBlackHoleScreenPt = CGPoint(x: size.width * 0.5, y: size.height * 0.56)
            lastBlackHoleRadiusPts = Double(min(size.width, size.height)) * 0.36
        }

        var projected: [ProjectedStar] = []
        projected.reserveCapacity(samples.count)

        for idx in 0..<samples.count {
            let item = samples[idx]
            let w = worldPosition(for: item, focusedGalaxy: focusedGalaxy)
            guard let p = project(wx: w.x, wy: w.y, wz: w.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: size) else { continue }

            let finalPt = (ub > 0.01)
                ? applyUniverseGravityStretch(
                    screenPt: p.pt,
                    depth: p.depth,
                    bhPt: lastBlackHoleScreenPt,
                    bhRadiusPts: lastBlackHoleRadiusPts,
                    effYaw: effYaw,
                    viewSize: size,
                    blend: ub
                )
                : p.pt

            if finalPt.x < -36 || finalPt.x > size.width + 36 || finalPt.y < -36 || finalPt.y > size.height + 36 { continue }
            let isInteractive = inUniverse || (focusedGalaxy == nil) || (focusedGalaxy == item.galaxy)
            projected.append(ProjectedStar(sampleIndex: idx, screenPt: finalPt, depth: p.depth, scale: p.scale, isInteractive: isInteractive))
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

// MARK: - Metal Vertex Layouts, Uniforms & Shaders
// (Point Sprites + Far E/W Nebula Quads + Offscreen Soft Analytic Gargantua BH + Optical Bloom Composite)

struct MetalPointVertex {
    var positionNDC: SIMD2<Float>
    var pointSizePx: Float
    var styleKind: Float    // 0=star, 1=cluster nebula, 2=sun, 3=Milky Way, 4=Cluster Gargantua BH, 5=N64 Curved BH, 7=Warp Streak
    var color: SIMD4<Float>
    var extra: SIMD4<Float>
}

struct MetalNebulaQuadVertex {
    var clipPos: SIMD4<Float>      // (ndcX * depth, ndcY * depth, 0.0, depth)
    var uvParams: SIMD4<Float>     // (u, v, seedOffset, uvAngle)
    var styleParams: SIMD4<Float>  // (tintMix, dustCut, precomputedPlaneAlpha, octaves)
}

/// Strictly 16-byte aligned uniform block shared by Swift and MSL
struct MetalGargantuaUniforms {
    var centerRadiusAspect: SIMD4<Float> // (bhCenterNDC.x, bhCenterNDC.y, bhRadiusNDC_Y, aspect)
    var anglesTimeOpacity: SIMD4<Float>  // (effYaw, effPitch, time, opacity)
    var styleParams: SIMD4<Float>        // (diskTilt, plasmaIntensity, gasBreakup, warpFlash)
    var compositeParams: SIMD4<Float>    // (bloomStrength, texelSizeX, texelSizeY, grainPhase)
}

private let drumbaMetalShaderSource = """
#include <metal_stdlib>
using namespace metal;

// -------------------------------------------------------------------------
// 1. Point Sprite Pipeline (Stars, Cluster Nebulae, Sun, Milky Way, Cluster BH, N64 BH, Warp Streaks)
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

    // 5: N64/PS1 Camera-Facing Curved-Rim Hollow Spherical Black Hole (Drum Kits Inspect)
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

    // 4: Cluster Mode Background Gargantua Black Hole (Preserved Untouched)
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

    // 0: Calm, Crisp Sandbox-Character Star + Soft Halo + Restrained Optional Glint
    float halo = exp(-r * r * 7.6) * in.extra.y;
    float body = smoothstep(0.35, 0.14, r);
    float innerWhite = smoothstep(0.22, 0.04, r) * in.extra.x;

    float glint = 0.0;
    if (in.extra.z > 0.01) {
        float ax = exp(-abs(d.y) * 18.0) * smoothstep(1.0, 0.08, abs(d.x));
        float ay = exp(-abs(d.x) * 18.0) * smoothstep(1.0, 0.08, abs(d.y));
        glint = max(ax, ay) * in.extra.z;
    }

    float3 col = mix(in.color.rgb, float3(1.0, 1.0, 1.0), clamp(innerWhite + glint * 0.85, 0.0, 1.0));
    float a = clamp(max(body, halo) + glint * 0.72, 0.0, 1.0) * in.color.a;
    return float4(col * a, a);
}

// -------------------------------------------------------------------------
// 2. Shared Noise Helpers + Far-Background E/W Nebula Quad Pipeline
// -------------------------------------------------------------------------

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

fragment half4 drumbaNebulaFragment(NebulaQuadOut in [[stage_in]]) {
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

    float2 warp = float2(
        nebFbm(uv * 1.25, octaves),
        nebFbm(uv * 1.25 + float2(5.2, 1.3), octaves)
    );
    half gas = half(nebFbm(uv * 1.65 + warp * 1.30, octaves));
    half cloudMask = smoothstep(0.24h, 0.86h, gas) * softEdge;
    if (cloudMask <= 0.008h) { discard_fragment(); }

    half dustRaw = half(nebRidged2(uv * 2.45 - warp * 0.90));
    half dustLane = smoothstep(dustCut, dustCut + 0.30h, dustRaw);
    half density = max(cloudMask * (1.0h - dustLane * 0.90h), 0.0h);

    half alpha = clamp(density * planeAlpha, 0.0h, 1.0h);
    if (alpha <= 0.006h) { discard_fragment(); }

    half3 coolCol = mix(half3(0.04h, 0.09h, 0.24h), half3(0.10h, 0.38h, 0.52h), smoothstep(0.20h, 0.85h, density));
    half3 warmCol = mix(half3(0.20h, 0.08h, 0.15h), half3(0.78h, 0.46h, 0.24h), smoothstep(0.24h, 0.92h, density));
    half3 col = mix(coolCol, warmCol, tintMix);
    col *= mix(1.0h, 0.14h, dustLane * smoothstep(0.12h, 0.72h, cloudMask));

    return half4(col * alpha, alpha);
}

// -------------------------------------------------------------------------
// 3. UNIVERSE Offscreen Soft Analytic Gargantua Black Hole (0 Loops, Full-Screen Tri)
//    Renders into a soft-scaled MTLTexture (0.73 Tier 2 / 0.56 Tier 1 / 0.40 Tier 0),
//    avoiding the 511px point-size shrink bug while keeping the filmic smoky look.
// -------------------------------------------------------------------------

struct GargantuaUniforms {
    float4 centerRadiusAspect; // (centerNDC.x, centerNDC.y, radiusNDC_Y, aspect)
    float4 anglesTimeOpacity;  // (effYaw, effPitch, time, opacity)
    float4 styleParams;        // (diskTilt, plasmaIntensity, gasBreakup, warpFlash)
    float4 compositeParams;    // (bloomStrength, texelSizeX, texelSizeY, grainPhase)
};

struct FullscreenOut {
    float4 position [[position]];
    float2 uv;
};

vertex FullscreenOut drumbaFullscreenTriVertex(uint vid [[vertex_id]]) {
    FullscreenOut out;
    float2 pos = float2((vid == 1) ? 3.0 : -1.0, (vid == 2) ? 3.0 : -1.0);
    out.position = float4(pos, 0.0, 1.0);
    out.uv = float2((pos.x + 1.0) * 0.5, (1.0 - pos.y) * 0.5);
    return out;
}

fragment float4 drumbaGargantuaFragment(
    FullscreenOut in [[stage_in]],
    constant GargantuaUniforms& u [[buffer(0)]]
) {
    float2 ndc = float2(in.uv.x * 2.0 - 1.0, 1.0 - in.uv.y * 2.0);
    float2 rel = ndc - u.centerRadiusAspect.xy;
    float radiusY = max(u.centerRadiusAspect.z, 0.04);
    float aspect = u.centerRadiusAspect.w;

    float2 p = float2(rel.x * aspect, rel.y) / radiusY;
    float r = length(p);
    if (r > 2.45) { discard_fragment(); }

    float yaw = u.anglesTimeOpacity.x;
    float pitch = u.anglesTimeOpacity.y;
    float t = u.anglesTimeOpacity.z;
    float masterOpacity = u.anglesTimeOpacity.w;

    float diskTilt = u.styleParams.x;
    float plasmaInt = u.styleParams.y;
    float gasBreakup = u.styleParams.z;
    float warpFlash = u.styleParams.w;

    // Subtle 3D roll & plane perspective coupled to user orbit angle
    float roll = -0.045 - yaw * 0.11;
    float cr = cos(roll), sr = sin(roll);
    float2 q = float2(p.x * cr - p.y * sr, p.x * sr + p.y * cr);
    float rq = length(q);
    float ang = atan2(q.y, q.x);

    // Event Horizon shadow
    float rH = 0.415;
    float shadow = 1.0 - smoothstep(rH - 0.014, rH + 0.018, rq);
    float outsideVoid = 1.0 - shadow;

    // Smoky domain-warped Keplerian plasma turbulence (loop-free 2-octave FBM)
    float shear = log(max(rq, 0.18)) * 4.4;
    float2 archNoiseUV = float2(ang * 1.9 - t * 0.38 - shear * 0.35, rq * 5.8 - t * 0.22);
    float n1 = nebFbm(archNoiseUV, 2.0h);
    float n2 = nebVnoise(archNoiseUV * 2.15 + float2(n1 * 1.4, -t * 0.45));
    float smokyMod = mix(1.0, 0.52 + 0.86 * (n1 * 0.65 + n2 * 0.35), gasBreakup);
    float dustRift = smoothstep(0.56, 0.88, n2) * gasBreakup * 0.42;

    // Subtle pulsing flow along both inner arches and tapering side arms
    float sidePulse = 0.88 + 0.12 * sin(rq * 9.0 - t * 1.65 - abs(q.x) * 3.2 + n1 * 2.4);

    // 1. Blazing inner photon ring hugging the black void
    float pDist = (rq - (rH + 0.022)) / 0.027;
    float photonRing = exp(-pDist * pDist) * (1.28 + 0.24 * warpFlash) * outsideVoid;

    // 2. Seamless upper & lower gravitational lensing arches (Interstellar silhouette)
    float effTilt = clamp(diskTilt + pitch * 0.36, -0.52, 0.52);
    float archEllip = length(float2(q.x * 0.90, q.y * (1.02 - 0.08 * abs(effTilt))));

    // Upper arch rises gracefully over top; lower arch wraps tighter underneath
    float uWidth = 0.115 + 0.035 * smoothstep(0.0, 0.65, q.y);
    float uArch = exp(-pow((archEllip - (rH + 0.165)) / uWidth, 2.0)) * smoothstep(-0.22, 0.26, q.y);
    float lWidth = 0.092 + 0.028 * smoothstep(0.0, 0.65, -q.y);
    float lArch = exp(-pow((archEllip - (rH + 0.145)) / lWidth, 2.0)) * smoothstep(0.22, -0.26, q.y) * 0.88;

    float archStriations = 0.78 + 0.22 * sin(archEllip * 28.0 - t * 1.05 + n1 * 3.1);
    float lensingArches = (uArch + lArch) * archStriations * smokyMod * sidePulse * (1.0 - dustRift) * outsideVoid;

    // 3. 3D-tilted front accretion disk crossing in front of shadow & tapering into side arms
    float frontBow = -effTilt * 0.22 * sqrt(max(0.0, 1.0 - clamp((q.x / 1.45) * (q.x / 1.45), 0.0, 1.0)));
    float diskY = q.y - frontBow;

    // Pinch smoothly where the arches meet the horizontal wings
    float wingSpread = smoothstep(0.35, 1.55, abs(q.x));
    float diskThick = mix(0.044, 0.095, wingSpread) + 0.018 * abs(effTilt);
    float dRatio = diskY / diskThick;
    float diskXFade = smoothstep(2.28, 0.42, abs(q.x));

    float2 diskNoiseUV = float2(q.x * 2.1 - t * 0.42, diskY * 11.5 + sin(q.x * 2.6 - t * 0.55) * 0.45);
    float dn = nebFbm(diskNoiseUV, 2.0h);
    float diskBreakup = mix(1.0, 0.48 + 0.92 * dn, gasBreakup);
    float diskRibs = 0.76 + 0.24 * sin(abs(q.x) * 16.0 - t * 1.35 + dn * 2.8);

    // Subtle dark equatorial dust lane across the foreground belt for 3D thickness
    float frontDustCut = 1.0 - 0.34 * exp(-pow((diskY - 0.012) / 0.018, 2.0)) * smoothstep(0.95, 0.15, abs(q.x)) * gasBreakup;
    float frontDisk = exp(-dRatio * dRatio) * diskXFade * diskBreakup * diskRibs * sidePulse * frontDustCut * 1.18;

    // 4. Velvety outer atmospheric haze (eroded softly by noise so edges feel organic)
    float outerHaze = exp(-rq * rq * 1.85) * mix(1.0, 0.72 + 0.45 * n1, gasBreakup * 0.75) * (0.24 + 0.12 * warpFlash) * outsideVoid;
    float boundaryFade = smoothstep(2.42, 1.45, rq);

    // 5. Relativistic Doppler beaming (approaching left glows hotter; receding right tapers warmer ember)
    float dopplerAxis = clamp(0.56 - (q.x + yaw * 0.28) * 0.34, 0.18, 0.96);
    float energy = (photonRing + lensingArches * 0.94 + frontDisk + outerHaze) * plasmaInt * boundaryFade;
    float heat = clamp(dopplerAxis * 0.58 + energy * 0.42, 0.0, 1.0);

    float3 deepEmber = float3(0.58, 0.16, 0.03);
    float3 warmAmber = float3(0.98, 0.52, 0.13);
    float3 paleGold  = float3(1.00, 0.85, 0.48);
    float3 hotIvory  = float3(1.00, 0.97, 0.89);

    float3 plasmaCol = mix(deepEmber, warmAmber, smoothstep(0.05, 0.55, heat));
    plasmaCol = mix(plasmaCol, paleGold, smoothstep(0.45, 0.88, energy * 0.78 + dopplerAxis * 0.25));
    plasmaCol = mix(plasmaCol, hotIvory, clamp(photonRing * 0.82 + frontDisk * 0.32 * dopplerAxis + warpFlash * 0.22, 0.0, 1.0));

    // Composite front disk over shadow cleanly; keep pure black event horizon core intact
    float lightAlpha = clamp(energy, 0.0, 1.0);
    float shadowMask = shadow * (1.0 - clamp(frontDisk * 0.92, 0.0, 0.96));
    float totalAlpha = clamp(max(shadowMask * 0.985, lightAlpha) * masterOpacity, 0.0, 1.0);

    float3 voidBlack = float3(0.006, 0.007, 0.011);
    float3 finalCol = mix(voidBlack, plasmaCol, clamp(lightAlpha / max(totalAlpha / max(masterOpacity, 0.001), 0.001), 0.0, 1.0));
    // Re-darken pure shadow interior where front disk is absent
    finalCol = mix(finalCol, voidBlack, shadowMask * 0.92);

    return float4(finalCol * totalAlpha, totalAlpha);
}

// -------------------------------------------------------------------------
// 4. Soft Black Hole Optical Bloom + Micro Film Grain Composite Pass
//    Single-pass hardware bilinear upscale; 0 extra blur taps on Tier 0 Legacy!
// -------------------------------------------------------------------------

fragment float4 drumbaBHCompositeFragment(
    FullscreenOut in [[stage_in]],
    texture2d<float, access::sample> bhTex [[texture(0)]],
    constant GargantuaUniforms& u [[buffer(0)]]
) {
    constexpr sampler linSamp(coord::normalized, address::clamp_to_edge, filter::linear);

    float2 uv = in.uv;
    float4 base = bhTex.sample(linSamp, uv);
    float bloomAmt = u.compositeParams.x;

    if (bloomAmt <= 0.01) {
        if (base.a <= 0.002) { discard_fragment(); }
        return base;
    }

    float2 px = u.compositeParams.yz;

    // Tight 4-tap diagonal core softening
    float2 o1 = px * 2.2;
    float4 bTight = (
        bhTex.sample(linSamp, uv + float2( o1.x,  o1.y)) +
        bhTex.sample(linSamp, uv + float2(-o1.x,  o1.y)) +
        bhTex.sample(linSamp, uv + float2( o1.x, -o1.y)) +
        bhTex.sample(linSamp, uv + float2(-o1.x, -o1.y))
    ) * 0.25;

    // Wider 4-tap slightly anamorphic optical haze (horizontal reach > vertical)
    float2 o2 = float2(px.x * 7.5, px.y * 5.2);
    float4 bWide = (
        bhTex.sample(linSamp, uv + float2( o2.x,  0.0)) +
        bhTex.sample(linSamp, uv + float2(-o2.x,  0.0)) +
        bhTex.sample(linSamp, uv + float2( 0.0,  o2.y)) +
        bhTex.sample(linSamp, uv + float2( 0.0, -o2.y))
    ) * 0.25;

    // Subtle filmic bloom lift (only bright plasma blooms, preserving pure black shadow)
    float3 bloomRGB = (bTight.rgb * 0.55 + bWide.rgb * 0.45) * bloomAmt * 0.58;
    float bloomA = clamp((bTight.a * 0.45 + bWide.a * 0.35) * bloomAmt * 0.42, 0.0, 1.0);

    float3 outRGB = base.rgb + bloomRGB * (1.0 - base.a * 0.35);
    float outA = clamp(max(base.a, bloomA), 0.0, 1.0);
    if (outA <= 0.002) { discard_fragment(); }

    // Micro 70mm film grain prevents 8-bit orange gradient banding
    float grain = (nebHash21(floor(in.position.xy) + float2(u.compositeParams.w * 17.0, 3.1)) - 0.5) * 0.014;
    outRGB = max(float3(0.0), outRGB + grain * outA);

    return float4(outRGB, outA);
}
"""

struct DrumbaMetalPipelines {
    let point: MTLRenderPipelineState
    let nebula: MTLRenderPipelineState
    let gargantua: MTLRenderPipelineState
    let bhComposite: MTLRenderPipelineState
}

func configureMetalDrawableScale(_ uiView: MTKView, viewStyle: ConstellationViewStyle) {
    let thermal = ProcessInfo.processInfo.thermalState
    let isHot = (thermal == .serious || thermal == .critical)

    let scale: CGFloat
    if viewStyle == .pixel {
        scale = 0.42
        uiView.layer.magnificationFilter = .nearest
        uiView.layer.minificationFilter = .nearest
    } else if isHot {
        // Thermal relief stays smooth linear in HD rather than jarring into pixel blocks
        scale = max(1.0, UIScreen.main.scale * 0.62)
        uiView.layer.magnificationFilter = .linear
        uiView.layer.minificationFilter = .linear
    } else {
        let tier = DrumbaDeviceTierDetector.baseTier
        switch tier {
        case .tier0Legacy:
            scale = max(1.0, UIScreen.main.scale * 0.65)
        case .tier1Mid:
            scale = max(1.0, UIScreen.main.scale * 0.80)
        case .tier2Modern:
            scale = UIScreen.main.scale
        }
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

func buildDrumbaMetalPipelines(device: MTLDevice, pixelFormat: MTLPixelFormat) -> DrumbaMetalPipelines? {
    guard let library = try? device.makeLibrary(source: drumbaMetalShaderSource, options: nil),
          let starV = library.makeFunction(name: "drumbaStarVertex"),
          let starF = library.makeFunction(name: "drumbaStarFragment"),
          let nebV = library.makeFunction(name: "drumbaNebulaVertex"),
          let nebF = library.makeFunction(name: "drumbaNebulaFragment"),
          let fsTriV = library.makeFunction(name: "drumbaFullscreenTriVertex"),
          let gargF = library.makeFunction(name: "drumbaGargantuaFragment"),
          let compF = library.makeFunction(name: "drumbaBHCompositeFragment") else {
        return nil
    }

    func makePremulPipeline(v: MTLFunction, f: MTLFunction, blending: Bool = true) -> MTLRenderPipelineState? {
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = v
        desc.fragmentFunction = f
        desc.colorAttachments[0].pixelFormat = pixelFormat
        desc.colorAttachments[0].isBlendingEnabled = blending
        if blending {
            desc.colorAttachments[0].rgbBlendOperation = .add
            desc.colorAttachments[0].alphaBlendOperation = .add
            desc.colorAttachments[0].sourceRGBBlendFactor = .one
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            desc.colorAttachments[0].sourceAlphaBlendFactor = .one
            desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        return try? device.makeRenderPipelineState(descriptor: desc)
    }

    guard let pointPS = makePremulPipeline(v: starV, f: starF, blending: true),
          let nebPS = makePremulPipeline(v: nebV, f: nebF, blending: true),
          let gargPS = makePremulPipeline(v: fsTriV, f: gargF, blending: false),
          let compPS = makePremulPipeline(v: fsTriV, f: compF, blending: true) else {
        return nil
    }
    return DrumbaMetalPipelines(point: pointPS, nebula: nebPS, gargantua: gargPS, bhComposite: compPS)
}

@inline(__always)
func cpuSmoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
    let t = min(max((x - edge0) / max(edge1 - edge0, 1e-6), 0.0), 1.0)
    return t * t * (3.0 - 2.0 * t)
}
// MARK: - One-Shots Metal GPU Renderer
// (Cluster Galaxies + Far E/W UNIVERSE Nebulae + Offscreen Soft Gargantua BH + Calm Sandbox Stars)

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
        view.preferredFramesPerSecond = 24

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
        var viewStyle: ConstellationViewStyle = .hd
        var zoomNorm: Double = 0
        var isDraggingReticle: Bool = false
        var reticleNorm: CGPoint = CGPoint(x: 0.34, y: 0.58)
        var nebulaSnapshot: UniverseNebulaSnapshot = .defaultValue()
        var onAuditionSample: (SampleItem, Bool) -> Void
        let onMetalFailed: () -> Void

        private var device: MTLDevice?
        private var commandQueue: MTLCommandQueue?
        private var pipelines: DrumbaMetalPipelines?

        // Offscreen soft-scaled texture for UNIVERSE Gargantua Black Hole (hardware bilinear upscaled)
        private var bhOffscreenTexture: MTLTexture?
        private var bhTexWidth: Int = 0
        private var bhTexHeight: Int = 0

        // Reusable shared Metal buffers (zero per-frame allocations)
        private var pointBuffer: MTLBuffer?
        private var pointCapacity: Int = 0
        private var bgPointVerts: [MetalPointVertex] = []
        private var starPointVerts: [MetalPointVertex] = []

        private var nebulaBuffer: MTLBuffer?
        private var nebulaCapacity: Int = 0
        private var builtPlanes: [BuiltNebulaPlane] = []
        private var nebulaQuadVerts: [MetalNebulaQuadVertex] = []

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

        private func ensureBHOffscreenTexture(device: MTLDevice, pixelFormat: MTLPixelFormat, width: Int, height: Int) -> MTLTexture? {
            let safeW = max(64, width)
            let safeH = max(64, height)
            if let existing = bhOffscreenTexture, bhTexWidth == safeW, bhTexHeight == safeH {
                return existing
            }
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: pixelFormat,
                width: safeW,
                height: safeH,
                mipmapped: false
            )
            desc.usage = [.renderTarget, .shaderRead]
            desc.storageMode = .private
            let tex = device.makeTexture(descriptor: desc)
            bhOffscreenTexture = tex
            bhTexWidth = safeW
            bhTexHeight = safeH
            return tex
        }

        func updateTargetFps(on view: MTKView) {
            let profile = DrumbaDeviceTierDetector.effectiveProfile(
                requestedEco24Fps: nebulaSnapshot.use24FpsEco,
                requestedPlanesPerSide: nebulaSnapshot.planesPerSide
            )
            let thermal = ProcessInfo.processInfo.thermalState
            let desiredFps: Int
            if camera.isWarping {
                desiredFps = (profile.tier == .tier0Legacy) ? 30 : 60
            } else if isUniverseMode || camera.universeBlend > 0.05 {
                desiredFps = profile.targetFPS
            } else if profile.tier == .tier0Legacy || thermal == .serious || thermal == .critical {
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

            let profile = DrumbaDeviceTierDetector.effectiveProfile(
                requestedEco24Fps: nebulaSnapshot.use24FpsEco,
                requestedPlanesPerSide: nebulaSnapshot.planesPerSide
            )

            let drawableW = Float(view.drawableSize.width)
            let drawableH = Float(view.drawableSize.height)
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
            builtPlanes.removeAll(keepingCapacity: true)
            nebulaQuadVerts.removeAll(keepingCapacity: true)

            let (focal, effDist) = camera.effectiveFocalAndDist(zoomNorm: zoomNorm, size: viewSize)
            let isShipView = (focusedGalaxy != nil) && (camera.universeBlend < 0.5)
            let isPixel = (viewStyle == .pixel)
            let ub = Float(camera.universeBlend)
            let clusterWeight = 1.0 - ub
            let warp = Float(camera.warpIntensity)
            let warpDir = camera.warpDirection
            let bhPt = camera.lastBlackHoleScreenPt
            let slowDrift = Float(now.truncatingRemainder(dividingBy: 628.0) * 0.55)

            // 1. Deep-space background dust stars (calm & subtly stretched in UNIVERSE)
            for dust in camera.dustStars {
                if let dp = camera.project(
                    wx: dust.x, wy: dust.y, wz: dust.z,
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal * 0.72, effDist: effDist + 1.2,
                    size: viewSize
                ) {
                    let dustPt = (ub > 0.01 && warp <= 0.04)
                        ? camera.applyUniverseGravityStretch(
                            screenPt: dp.pt,
                            depth: dp.depth + 0.8,
                            bhPt: bhPt,
                            bhRadiusPts: camera.lastBlackHoleRadiusPts,
                            effYaw: effYaw,
                            viewSize: viewSize,
                            blend: Double(ub) * 0.55
                        )
                        : dp.pt

                    if dustPt.x < -14 || dustPt.x > viewSize.width + 14 || dustPt.y < -14 || dustPt.y > viewSize.height + 14 { continue }
                    if warp > 0.04 {
                        let dx = Float(dustPt.x - bhPt.x)
                        let dy = Float(dustPt.y - bhPt.y)
                        let distNorm = min(hypot(dx, dy) / max(Float(viewSize.width) * 0.45, 1.0), 1.4)
                        let streakAng = atan2(dy, dx)
                        let streakPx = min(max((12.0 + 48.0 * warp * (0.45 + distNorm)) * drawableScale, 8.0), 160.0)
                        bgPointVerts.append(MetalPointVertex(
                            positionNDC: toNDC(dustPt),
                            pointSizePx: streakPx,
                            styleKind: 7,
                            color: SIMD4<Float>(0.88, 0.94, 1.0, Float(dust.alpha) * (1.0 + warp * 0.9)),
                            extra: SIMD4<Float>(streakAng, warp, 0.75, warpDir)
                        ))
                    } else {
                        let px = max(isPixel ? 1.5 : 2.0, Float(dust.radius * 2.8) * drawableScale)
                        bgPointVerts.append(MetalPointVertex(
                            positionNDC: toNDC(dustPt),
                            pointSizePx: px,
                            styleKind: 0,
                            color: SIMD4<Float>(0.92, 0.95, 1.0, Float(dust.alpha) * (1.0 - 0.15 * ub)),
                            extra: SIMD4<Float>(0.75, 0.05, 0.0, 0)
                        ))
                    }
                }
            }

            // 2. Cluster Mode Background Gargantua Black Hole (Preserved Untouched — Fades Out Into UNIVERSE)
            if clusterWeight > 0.01 {
                let cBH = camera.clusterBlackHoleWorldAnchor()
                if let bhProj = camera.project(
                    wx: cBH.x, wy: cBH.y, wz: cBH.z,
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal, effDist: effDist,
                    size: viewSize
                ) {
                    let clusterPts = Float(min(max(bhProj.scale * 0.88, 92.0), 106.0))
                    let bhPx = min((clusterPts + warp * 10.0) * 2.0 * drawableScale, 508.0)
                    let clusterAlpha: Float = (isShipView ? 0.34 : 0.86) * clusterWeight

                    bgPointVerts.append(MetalPointVertex(
                        positionNDC: toNDC(bhProj.pt),
                        pointSizePx: max(bhPx, 36.0),
                        styleKind: 4,
                        color: SIMD4<Float>(1.0, 0.72, 0.32, clusterAlpha),
                        extra: SIMD4<Float>(-0.05, 0.0, warp, slowDrift)
                    ))
                }
            }

            // 3A. Cluster Mode Galaxy Nebula Gas Clouds (Unchanged)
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

            // 3B. UNIVERSE Far-Background East & West Flanking Nebula Clouds
            //     Strictly way in the back, clear center behind Black Hole, NEVER bent by gravity.
            if ub > 0.01 {
                let planesPerSide = profile.nebulaPlanesPerSide
                let octaves = profile.nebulaOctaves
                let dustCut = Float(nebulaSnapshot.dustCut)
                let sizeScale = nebulaSnapshot.cloudScale
                let baseOpacity = nebulaSnapshot.opacity * profile.nebulaOpacityScale
                let cloudFade = Double(ub * (1.0 - warp * 0.65))

                let cosY = cos(effYaw), sinY = sin(effYaw)
                let cosP = cos(effPitch), sinP = sin(effPitch)
                let camRight = SIMD3<Double>(cosY, 0.0, sinY)
                let camUp = SIMD3<Double>(sinY * sinP, cosP, -cosY * sinP)

                for side in UniverseNebulaSide.allCases {
                    guard nebulaSnapshot.isVisible(side),
                          let slots = UniverseNebulaGeometry.slotsBySide[side] else { continue }

                    let count = min(planesPerSide, slots.count)
                    for i in 0..<count {
                        let slot = slots[i]
                        let center = SIMD3<Double>(slot.centerX, slot.centerY, slot.centerZ)

                        let planeAlpha = baseOpacity * Double(slot.alphaWeight) * cloudFade
                        if planeAlpha <= 0.006 { continue }

                        let cr = cos(slot.rollZ), sr = sin(slot.rollZ)
                        let axisX = camRight * cr + camUp * sr
                        let axisY = camUp * cr - camRight * sr

                        let halfW = slot.width * sizeScale * 0.5
                        let halfH = slot.height * sizeScale * 0.5
                        let offX = axisX * halfW
                        let offY = axisY * halfH

                        let c0 = center - offX - offY
                        let c1 = center + offX - offY
                        let c2 = center - offX + offY
                        let c3 = center + offX + offY

                        guard let p0 = camera.project(wx: c0.x, wy: c0.y, wz: c0.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: viewSize),
                              let p1 = camera.project(wx: c1.x, wy: c1.y, wz: c1.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: viewSize),
                              let p2 = camera.project(wx: c2.x, wy: c2.y, wz: c2.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: viewSize),
                              let p3 = camera.project(wx: c3.x, wy: c3.y, wz: c3.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: viewSize) else {
                            continue
                        }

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

                builtPlanes.sort { $0.depth > $1.depth }
                nebulaQuadVerts.reserveCapacity(builtPlanes.count * 6)
                for bp in builtPlanes {
                    nebulaQuadVerts.append(bp.v0)
                    nebulaQuadVerts.append(bp.v1)
                    nebulaQuadVerts.append(bp.v2)
                    nebulaQuadVerts.append(bp.v2)
                    nebulaQuadVerts.append(bp.v1)
                    nebulaQuadVerts.append(bp.v3)
                }
            }

            // 4. Depth-Sorted Sample Stars & Central Sun (Calm Sandbox Character in UNIVERSE Mode)
            let sunProj = (clusterWeight > 0.02) ? camera.lastSunProj : nil
            let sunDepth = sunProj?.depth ?? -999.0
            var sunDrawn = false
            let densityScale: Float = samples.count > 1200 ? 0.80 : (samples.count > 500 ? 0.90 : 1.0)
            let refDepth = isShipView ? 0.72 : (2.20 + 0.85 * Double(ub))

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

                let depthRatio = Float(min(max(refDepth / p.depth, 0.48), 1.55))
                let rawDepthAlpha = Float(min(max(0.38 + 0.58 * (refDepth / p.depth), 0.30), 0.96))
                let uTraits = camera.universeTraits(for: item)

                // Slow, subtle breathing (replaces rapid firefly blinking in UNIVERSE)
                let calmBreath = Float(0.94 + 0.06 * sin(now * 0.85 + Double(uTraits.twinkleSeed) * 0.37))
                let depthAlpha = rawDepthAlpha * (isDimmed ? 0.28 : (1.0 - ub + ub * calmBreath))

                let w = item.traditionalWildScore
                let cRgb = w < 0.35 ? item.galaxy.coreRGB : (w < 0.70 ? item.galaxy.midRGB : item.galaxy.outerRGB)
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
                    continue
                }

                // Restrained, grounded star sizing matching the sandbox reference feel
                let baseDot: Float = isSelected
                    ? 4.2
                    : ((isShipView ? 2.2 : (1.70 + 0.12 * ub)) * depthRatio * densityScale)
                let dotR = min(max(baseDot, 1.05), isSelected ? 4.6 : 3.6)

                // Ultra-subtle occasional shimmer (only ~1 in 29 stars gently glints in UNIVERSE)
                let glintStrength: Float = {
                    if isSelected { return 0.88 }
                    if isDimmed { return 0.0 }
                    if ub > 0.45 {
                        if !isPixel && uTraits.twinkleSeed % 29 == 0 {
                            let slowWave = sin(now * 0.72 + Double(uTraits.twinkleSeed) * 0.41)
                            if slowWave > 0.68 {
                                return Float((slowWave - 0.68) / 0.32) * 0.34 * ub
                            }
                        }
                        return 0.0
                    }
                    let clusterWave = sin(now * 1.6 + Double(p.sampleIndex) * 2.17)
                    if !isPixel && p.sampleIndex % 23 == 0 && clusterWave > 0.82 {
                        return Float((clusterWave - 0.82) / 0.18) * 0.58 * clusterWeight
                    }
                    return 0.0
                }()

                let spriteRadiusPts = isSelected
                    ? 13.5
                    : (glintStrength > 0.04 ? max(dotR * 3.1, 7.5) : dotR * 2.35)
                let spritePx = min(max(spriteRadiusPts * 2.0 * drawableScale, isPixel ? 2.0 : 3.0), min(drawableW * 0.22, 140.0))
                let whiteMix: Float = isSelected ? 0.92 : (ub > 0.5 ? 0.62 : (dotR >= 2.2 && !isDimmed ? 0.62 : 0.18))
                let haloAmt: Float = isSelected ? 0.56 : (isPixel ? 0.16 : (ub > 0.5 ? 0.22 : 0.26))

                starPointVerts.append(MetalPointVertex(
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

            // Upload far-background E/W nebula quad buffer
            let totalNebVerts = nebulaQuadVerts.count
            if totalNebVerts > 0 {
                if nebulaBuffer == nil || nebulaCapacity < totalNebVerts {
                    let allocCount = max(totalNebVerts, 256)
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

            guard let cmdBuf = queue.makeCommandBuffer() else { return }

            // Pass 0 (UNIVERSE Only): Render Analytic Interstellar Gargantua BH into Soft-Scaled Offscreen Texture
            var renderedBHTex: MTLTexture? = nil
            var bhUniforms = MetalGargantuaUniforms(
                centerRadiusAspect: .zero,
                anglesTimeOpacity: .zero,
                styleParams: .zero,
                compositeParams: .zero
            )

            if ub > 0.01 {
                let uBH = camera.universeBlackHoleWorldAnchor()
                if let bhProj = camera.project(
                    wx: uBH.x, wy: uBH.y, wz: uBH.z,
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal, effDist: effDist,
                    size: viewSize
                ) {
                    let bhNDC = toNDC(bhProj.pt)
                    let bhRadiusPts = min(
                        max(bhProj.scale * Double(UniverseBlackHoleBaseline.scaleSize) * 1.18, 92.0),
                        Double(max(viewSize.width, viewSize.height)) * 1.85
                    )
                    let bhRadiusNDC_Y = Float(bhRadiusPts * 2.0 / max(viewSize.height, 1.0))
                    let aspect = Float(viewSize.width / max(viewSize.height, 1.0))

                    let effectiveSoftScale = isPixel ? min(profile.bhSoftScale, 0.55) : profile.bhSoftScale
                    let offW = max(64, Int(round(drawableW * effectiveSoftScale)))
                    let offH = max(64, Int(round(drawableH * effectiveSoftScale)))

                    if let offTex = ensureBHOffscreenTexture(device: device, pixelFormat: view.colorPixelFormat, width: offW, height: offH) {
                        let bhTime = Float(now.truncatingRemainder(dividingBy: 3600.0))
                        let bhOpacity = ub * 0.98
                        let bloomAmt = isPixel ? min(profile.bloomStrength, 0.35) : profile.bloomStrength

                        bhUniforms = MetalGargantuaUniforms(
                            centerRadiusAspect: SIMD4<Float>(bhNDC.x, bhNDC.y, bhRadiusNDC_Y, aspect),
                            anglesTimeOpacity: SIMD4<Float>(Float(effYaw), Float(effPitch), bhTime, bhOpacity),
                            styleParams: SIMD4<Float>(
                                UniverseBlackHoleBaseline.diskTilt3D,
                                UniverseBlackHoleBaseline.plasmaIntensity,
                                UniverseBlackHoleBaseline.gasBreakupMist,
                                warp
                            ),
                            compositeParams: SIMD4<Float>(
                                bloomAmt,
                                1.0 / Float(offW),
                                1.0 / Float(offH),
                                Float(now.truncatingRemainder(dividingBy: 100.0))
                            )
                        )

                        let offPass = MTLRenderPassDescriptor()
                        offPass.colorAttachments[0].texture = offTex
                        offPass.colorAttachments[0].loadAction = .clear
                        offPass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                        offPass.colorAttachments[0].storeAction = .store

                        if let bhEnc = cmdBuf.makeRenderCommandEncoder(descriptor: offPass) {
                            bhEnc.setRenderPipelineState(pipelines.gargantua)
                            bhEnc.setFragmentBytes(&bhUniforms, length: MemoryLayout<MetalGargantuaUniforms>.stride, index: 0)
                            bhEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                            bhEnc.endEncoding()
                            renderedBHTex = offTex
                        }
                    }
                }
            }

            // Pass 1: Main Screen Composite
            guard let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) else { return }

            // 1A. Background dust, Cluster BH, and Cluster galaxy clouds
            if bgCount > 0, let pb = pointBuffer {
                encoder.setRenderPipelineState(pipelines.point)
                encoder.setVertexBuffer(pb, offset: 0, index: 0)
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: bgCount)
            }

            // 1B. Far-Background East & West Flanking Nebulae (strictly behind BH & stars)
            if totalNebVerts > 0, let nb = nebulaBuffer {
                encoder.setRenderPipelineState(pipelines.nebula)
                encoder.setVertexBuffer(nb, offset: 0, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: totalNebVerts)
            }

            // 1C. Soft UNIVERSE Gargantua Black Hole + Optical Bloom Composite (behind all stars)
            if let bhTex = renderedBHTex {
                encoder.setRenderPipelineState(pipelines.bhComposite)
                encoder.setFragmentTexture(bhTex, index: 0)
                encoder.setFragmentBytes(&bhUniforms, length: MemoryLayout<MetalGargantuaUniforms>.stride, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }

            // 1D. Crisp Full-Resolution Sample Stars & Central Sun
            if starCount > 0, let pb = pointBuffer {
                encoder.setRenderPipelineState(pipelines.point)
                encoder.setVertexBuffer(pb, offset: 0, index: 0)
                encoder.drawPrimitives(type: .point, vertexStart: bgCount, vertexCount: starCount)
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
        var viewStyle: ConstellationViewStyle = .hd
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