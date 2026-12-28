import SwiftUI
import CoreMotion
import os

// MARK: - Lightweight Lock-Free 20 Hz Gyroscope Tilt Parallax (AUv3-Safe, Zero SwiftUI Redraw Churn)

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

    func setEnabled(_ enabled: Bool) {
        if enabled { start() } else { stop() }
    }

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
            // Soft ±5.2° yaw / ±4.0° pitch porthole nudge from resting iPad posture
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

// MARK: - 3D Camera Rig & Projected Star Cache (No State Mutations During View Updates)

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
    // Current animated camera state
    var targetX: Double = 0
    var targetY: Double = 0
    var targetZ: Double = 0
    var yaw: Double = 0               // -pi/2 ... +pi/2
    var pitch: Double = 0.56          // ~32 deg Hubble tilt
    var camDist: Double = 2.25
    var galaxyInflation: Double = 0.0 // 0 = sleek Hubble disk, 1 = deep 3D Ship cloud
    var panOffset: CGSize = .zero

    // Transition interpolation goals
    var goalTargetX: Double = 0
    var goalTargetY: Double = 0
    var goalTargetZ: Double = 0
    var goalYaw: Double = 0
    var goalPitch: Double = 0.56
    var goalCamDist: Double = 2.25
    var goalInflation: Double = 0.0
    var isAnimatingCamera: Bool = false

    // Sun randomizer flare beam animation
    var flareStartTime: TimeInterval = 0
    var flareTargetSampleID: UUID? = nil

    // Last tick timestamp for frame-rate-independent smooth animation & edge-cruise
    var lastTickTime: TimeInterval = 0
    var lastEdgeAuditionTime: TimeInterval = 0

    // Latest projected points for instant touch hit-testing
    var lastProjectedStars: [ProjectedStar] = []
    var lastSunScreenPt: CGPoint? = nil

    // 110 deterministic faint static deep-space dust stars
    let dustStars: [BackgroundDustStar] = {
        var list: [BackgroundDustStar] = []
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func nextUnit() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double((seed >> 11) & 0x1FFFFF) / Double(0x1FFFFF)
        }
        for _ in 0..<115 {
            let theta = nextUnit() * Double.pi * 2.0
            let phi = (nextUnit() - 0.5) * Double.pi * 0.85
            let r = 2.6 + nextUnit() * 1.9
            list.append(BackgroundDustStar(
                x: cos(theta) * cos(phi) * r,
                y: sin(phi) * r * 0.72,
                z: sin(theta) * cos(phi) * r,
                radius: CGFloat(0.75 + nextUnit() * 1.15),
                alpha: 0.14 + nextUnit() * 0.30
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
                goalPitch = 0.24 // ~14 deg Ship horizon view
            }
        } else {
            goalTargetX = 0.0
            goalTargetY = 0.0
            goalTargetZ = 0.0
            goalCamDist = 2.25
            goalInflation = 0.0
            if resetAngles {
                goalYaw = 0.0
                goalPitch = 0.56 // ~32 deg Hubble overview
            }
        }
        panOffset = .zero
        isAnimatingCamera = true
    }

    func step(
        now: TimeInterval,
        zoomNorm: Double,
        isDraggingReticle: Bool,
        reticleNorm: CGPoint,
        canvasSize: CGSize
    ) -> Bool {
        let dt = lastTickTime > 0 ? min(max(now - lastTickTime, 0.001), 0.1) : 0.041
        lastTickTime = now

        // 1. Smooth exponential warp glide between Hubble ALL & Ship single-galaxy views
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

        // 2. Moderate-speed zoomed edge-scanning when dragging reticle into outer 14% margin
        var didPan = false
        if isDraggingReticle && zoomNorm > 0.015 && canvasSize.width > 1 && canvasSize.height > 1 {
            let margin: CGFloat = 0.14
            var vx: CGFloat = 0
            var vy: CGFloat = 0

            if reticleNorm.x < margin {
                vx = (margin - reticleNorm.x) / margin
            } else if reticleNorm.x > (1.0 - margin) {
                vx = -((reticleNorm.x - (1.0 - margin)) / margin)
            }
            if reticleNorm.y < margin {
                vy = (margin - reticleNorm.y) / margin
            } else if reticleNorm.y > (1.0 - margin) {
                vy = -((reticleNorm.y - (1.0 - margin)) / margin)
            }

            if vx != 0 || vy != 0 {
                // Controlled moderate cruise speed (~185 pt/sec at full edge press)
                let maxSpeed: CGFloat = 185.0
                let proposed = CGSize(
                    width: panOffset.width + vx * maxSpeed * CGFloat(dt),
                    height: panOffset.height + vy * maxSpeed * CGFloat(dt)
                )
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
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }

    func effectiveFocalAndDist(zoomNorm: Double, size: CGSize) -> (focal: Double, dist: Double) {
        let baseFocal = Double(size.width) * 0.60
        if galaxyInflation > 0.5 {
            // Ship View: physical forward dolly + gentle focal boost
            let dolly = camDist * (1.0 - 0.62 * zoomNorm)
            let focal = baseFocal * (1.0 + 0.95 * zoomNorm)
            return (focal, max(0.22, dolly))
        } else {
            // Hubble View: smooth logarithmic zoom (1x -> 6x) + slight 3D approach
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

    func project(
        wx: Double, wy: Double, wz: Double,
        effYaw: Double, effPitch: Double,
        focal: Double, effDist: Double,
        size: CGSize
    ) -> (pt: CGPoint, depth: Double, scale: Double)? {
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
}

// MARK: - Two-View 3D Constellation Starfield (Hubble ALL + Ship 180° Galaxy Dive-In + Sun Randomizer)

struct ConstellationStarfieldView: View {
    let samples: [SampleItem]
    let selectedSample: SampleItem?
    @Binding var focusedGalaxy: SampleGalaxy?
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

    /// Relative logarithmic zoom slider position in 0...1 (maps to 1.0x ... 6.0x)
    @State private var zoomNorm: Double = 0.0
    @State private var pinchBaseNorm: Double = 0.0

    /// Reticle position in viewport-normalized 0...1 coordinates
    @State private var reticleNorm: CGPoint = CGPoint(x: 0.34, y: 0.58)
    @State private var isDraggingReticle: Bool = false
    @State private var reticleDragStartNorm: CGPoint = .zero
    @State private var lastScrubAuditionTime: TimeInterval = 0

    /// Camera orbit drag tracking
    @State private var isOrbitingCamera: Bool = false
    @State private var orbitStartYaw: Double = 0
    @State private var orbitStartPitch: Double = 0
    @State private var liveCompassYawDeg: Double = 0

    private let maxZoomFactor: Double = 6.0
    private let handleOffset = CGSize(width: 28, height: 28)

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    private var displayedZoomFactor: Double {
        pow(maxZoomFactor, zoomNorm)
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let reticlePt = CGPoint(
                x: reticleNorm.x * size.width,
                y: reticleNorm.y * size.height
            )

            ZStack {
                // Deep pitch-space backdrop
                LinearGradient(
                    colors: [
                        Color(red: 0.02, green: 0.022, blue: 0.032),
                        Color(red: 0.032, green: 0.036, blue: 0.052),
                        Color(red: 0.018, green: 0.02, blue: 0.03)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // 24 FPS 3D Starfield, Deep-Space Dust, Central Sun & White Glints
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

                    starfield3DCanvas(
                        size: size,
                        time: now,
                        effYaw: effYaw,
                        effPitch: effPitch,
                        didEdgePan: didEdgePan
                    )
                }
                .allowsHitTesting(false)

                // Empty State Callouts
                if !hasLinkedFolders && !isScanning {
                    emptyLibraryOverlay
                } else if samples.isEmpty && !isScanning {
                    noMatchesOverlay
                }

                // Compact Floating Sample Card (positioned near locked star)
                if let active = selectedSample,
                   let match = camera.lastProjectedStars.first(where: {
                       $0.sampleIndex < samples.count && samples[$0.sampleIndex].id == active.id
                   }) {
                    floatingSampleCard(sample: active, anchor: match.screenPt, canvasSize: size)
                }

                // Off-Center Pan-Handle Reticle Cursor
                if !samples.isEmpty {
                    panHandleReticle(at: reticlePt, size: size)
                }

                // Top Floating Galaxy Picker Bar (ALL | KICKS | SNARES | HI-HATS | PERCUSSION | FX)
                VStack {
                    galaxyPickerBar
                        .padding(.top, 9)
                    if isScanning {
                        scanBanner
                            .padding(.top, 4)
                    }
                    Spacer()
                }

                // Left-Edge Vertical Relative Logarithmic Zoom Rail (1x -> 6x)
                HStack {
                    zoomSliderRail
                        .padding(.leading, 10)
                    Spacer()
                }

                // Bottom Subtle 180° Compass Horizon Arc (-90° · 0° · +90°)
                VStack {
                    Spacer()
                    compassArcStrip
                        .padding(.bottom, 5)
                }
            }
            .contentShape(Rectangle())
            // Tap: Sun randomizer OR nearest star lock & audition
            .simultaneousGesture(
                SpatialTapGesture()
                    .onEnded { value in
                        let pt = value.location

                        // 1. Check Central Sun Randomizer hit
                        if let sunPt = camera.lastSunScreenPt,
                           hypot(pt.x - sunPt.x, pt.y - sunPt.y) <= 32,
                           !samples.isEmpty {
                            onTriggerSunRandom()
                            return
                        }

                        // 2. Otherwise snap reticle to nearest interactive 3D star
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
            // Double-tap empty space to smoothly re-center 180° camera & pan
            .simultaneousGesture(
                TapGesture(count: 2)
                    .onEnded {
                        resetCameraOrientation()
                    }
            )
            // 1-Finger Drag on Empty Space: Smooth 180° Orbital Sweep (-90° to +90°) + Pitch Tilt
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
                        liveCompassYawDeg = clampedYaw * 180.0 / Double.pi
                    }
                    .onEnded { _ in
                        isOrbitingCamera = false
                    }
            )
            // Damped Logarithmic Pinch-to-Zoom (Relative to Current View)
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        let deltaNorm = log(max(Double(value), 0.1)) / log(maxZoomFactor) * 0.65
                        let next = min(max(pinchBaseNorm + deltaNorm, 0.0), 1.0)
                        zoomNorm = next
                        camera.panOffset = camera.clampedPan(camera.panOffset, zoomNorm: next, size: size)
                    }
                    .onEnded { _ in
                        pinchBaseNorm = zoomNorm
                    }
            )
            .onChange(of: focusedGalaxy) { _, newGalaxy in
                zoomNorm = 0.0
                pinchBaseNorm = 0.0
                liveCompassYawDeg = 0
                camera.configureGoal(for: newGalaxy, resetAngles: true)
            }
            .onChange(of: sunPulseTrigger) { _, _ in
                camera.flareStartTime = Date().timeIntervalSinceReferenceDate
                camera.flareTargetSampleID = selectedSample?.id
                if let active = selectedSample,
                   let match = camera.lastProjectedStars.first(where: {
                       $0.sampleIndex < samples.count && samples[$0.sampleIndex].id == active.id
                   }) {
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
                      let match = camera.lastProjectedStars.first(where: {
                          $0.sampleIndex < samples.count && samples[$0.sampleIndex].id == id
                      }) else { return }
                reticleNorm = CGPoint(
                    x: min(max(match.screenPt.x / max(size.width, 1), 0.06), 0.94),
                    y: min(max(match.screenPt.y / max(size.height, 1), 0.08), 0.92)
                )
            }
        }
        .clipped()
        .onAppear {
            camera.configureGoal(for: focusedGalaxy, resetAngles: true)
            gyro.setEnabled(gyroEnabled)
        }
        .onDisappear {
            gyro.stop()
        }
        .onChange(of: gyroEnabled) { _, enabled in
            gyro.setEnabled(enabled)
        }
    }

    // MARK: - 3D Projection & Depth-Cued Optics Canvas

    private func starfield3DCanvas(
        size: CGSize,
        time: TimeInterval,
        effYaw: Double,
        effPitch: Double,
        didEdgePan: Bool
    ) -> some View {
        let (focal, effDist) = camera.effectiveFocalAndDist(zoomNorm: zoomNorm, size: size)

        // Pre-project stars back-to-front so painter's algorithm & hit-testing share exact points
        var projected: [ProjectedStar] = []
        projected.reserveCapacity(samples.count)

        for idx in 0..<samples.count {
            let item = samples[idx]
            let w = camera.worldPosition(for: item, focusedGalaxy: focusedGalaxy)
            guard let p = camera.project(
                wx: w.x, wy: w.y, wz: w.z,
                effYaw: effYaw, effPitch: effPitch,
                focal: focal, effDist: effDist,
                size: size
            ) else { continue }

            // Cull stars well outside screen bounds
            if p.pt.x < -36 || p.pt.x > size.width + 36 || p.pt.y < -36 || p.pt.y > size.height + 36 {
                continue
            }

            let isInteractive = (focusedGalaxy == nil) || (focusedGalaxy == item.galaxy)
            projected.append(ProjectedStar(
                sampleIndex: idx,
                screenPt: p.pt,
                depth: p.depth,
                scale: p.scale,
                isInteractive: isInteractive
            ))
        }

        // Back-to-front depth sort (largest depth drawn first)
        projected.sort { $0.depth > $1.depth }
        camera.lastProjectedStars = projected

        let sunProj = camera.project(
            wx: 0, wy: 0, wz: 0,
            effYaw: effYaw, effPitch: effPitch,
            focal: focal, effDist: effDist,
            size: size
        )
        camera.lastSunScreenPt = sunProj?.pt

        // If zoomed edge-cruise moved new stars under the reticle, smoothly audition asynchronously
        if didEdgePan && isDraggingReticle && (time - camera.lastEdgeAuditionTime >= 0.075) {
            let probe = CGPoint(x: reticleNorm.x * size.width, y: reticleNorm.y * size.height)
            if let hit = findNearestProjectedSample(to: probe, maxDist: 38) {
                let candidate = samples[hit.sampleIndex]
                if candidate.id != selectedSample?.id {
                    camera.lastEdgeAuditionTime = time
                    DispatchQueue.main.async {
                        onAuditionSample(candidate, false)
                    }
                }
            }
        }

        // Density-aware star sizing so 2,000+ samples remain crisp pinpoint dots (never blown out)
        let activeCount = focusedGalaxy == nil
            ? samples.count
            : samples.filter { $0.galaxy == focusedGalaxy }.count
        let densityScale: CGFloat = activeCount > 1200 ? 0.72 : (activeCount > 500 ? 0.85 : 1.0)
        let selectedID = selectedSample?.id
        let isShipView = (focusedGalaxy != nil)

        return Canvas { ctx, canvasSize in
            // 1. Deep-Space Static Dust Layer (subtle 3D background parallax)
            for dust in camera.dustStars {
                if let dp = camera.project(
                    wx: dust.x, wy: dust.y, wz: dust.z,
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal * 0.72, effDist: effDist + 1.2,
                    size: canvasSize
                ) {
                    if dp.pt.x < -10 || dp.pt.x > canvasSize.width + 10 || dp.pt.y < -10 || dp.pt.y > canvasSize.height + 10 {
                        continue
                    }
                    let r = dust.radius
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: dp.pt.x - r, y: dp.pt.y - r, width: r * 2, height: r * 2)),
                        with: .color(Color.white.opacity(dust.alpha))
                    )
                }
            }

            // 2. Subtle Restrained Ambient Nebula Mist Behind Each Galaxy (NO blinding additive whiteout)
            for galaxy in SampleGalaxy.allCases {
                let a = galaxy.anchor3D
                guard let gp = camera.project(
                    wx: Double(a.x), wy: Double(a.y), wz: Double(a.z),
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal, effDist: effDist,
                    size: canvasSize
                ) else { continue }

                let isDimmed = isShipView && (focusedGalaxy != galaxy)
                let nebR = min(max(CGFloat(gp.scale * 0.34), 48), 240)
                let rect = CGRect(x: gp.pt.x - nebR, y: gp.pt.y - nebR, width: nebR * 2, height: nebR * 2)
                ctx.fill(
                    Path(ellipseIn: rect),
                    with: .radialGradient(
                        Gradient(colors: [
                            galaxy.midColor.opacity(isDimmed ? 0.025 : 0.085),
                            galaxy.outerColor.opacity(isDimmed ? 0.01 : 0.03),
                            Color.clear
                        ]),
                        center: gp.pt,
                        startRadius: 0,
                        endRadius: nebR
                    )
                )
            }

            // 3. Draw Back-to-Front 3D Stars + Central Sun Interleaved at True 3D Depth
            let sunDepth = sunProj?.depth ?? -999.0
            var sunDrawn = false

            for p in projected {
                if !sunDrawn, let sp = sunProj, p.depth < sunDepth {
                    drawCentralSun(in: &ctx, center: sp.pt, scale: sp.scale, time: time, isShipView: isShipView)
                    sunDrawn = true
                }

                let item = samples[p.sampleIndex]
                let isSelected = (item.id == selectedID)
                let isDimmed = !p.isInteractive

                // Depth cueing: foreground stars are larger & sharper; distant stars shrink & soften
                let refDepth = isShipView ? 0.72 : 2.20
                let depthRatio = min(max(refDepth / p.depth, 0.45), 1.85)
                let depthAlpha = min(max(0.32 + 0.68 * (refDepth / p.depth), 0.25), 1.0) * (isDimmed ? 0.30 : 1.0)

                let baseDot: CGFloat = isSelected
                    ? 4.2
                    : ((isShipView ? 2.15 : 1.65) * CGFloat(depthRatio) * densityScale)
                let dotR = min(max(baseDot, 1.0), isSelected ? 4.6 : 4.2)

                let w = item.traditionalWildScore
                let starTint = w < 0.35
                    ? item.galaxy.coreColor
                    : (w < 0.70 ? item.galaxy.midColor : item.galaxy.outerColor)

                // Restrained tight glow halo (normal alpha — NEVER additive blowout!)
                if isSelected || (!isDimmed && (activeCount <= 600 || p.sampleIndex % 2 == 0)) {
                    let haloR: CGFloat = isSelected ? 18.0 : (dotR * 2.5)
                    let haloAlpha = isSelected ? 0.58 : (0.20 * depthAlpha)
                    let hRect = CGRect(x: p.screenPt.x - haloR, y: p.screenPt.y - haloR, width: haloR * 2, height: haloR * 2)
                    ctx.fill(
                        Path(ellipseIn: hRect),
                        with: .radialGradient(
                            Gradient(colors: [
                                item.galaxy.coreColor.opacity(haloAlpha),
                                starTint.opacity(haloAlpha * 0.45),
                                Color.clear
                            ]),
                            center: p.screenPt,
                            startRadius: 0,
                            endRadius: haloR
                        )
                    )
                }

                // Crisp individual star body
                let cRect = CGRect(x: p.screenPt.x - dotR, y: p.screenPt.y - dotR, width: dotR * 2, height: dotR * 2)
                ctx.fill(Path(ellipseIn: cRect), with: .color(starTint.opacity(depthAlpha)))

                // Tiny bright white inner pinpoint on foreground / bright stars
                if isSelected || (!isDimmed && dotR >= 1.7) {
                    let innerR = dotR * (isSelected ? 0.62 : 0.45)
                    let iRect = CGRect(x: p.screenPt.x - innerR, y: p.screenPt.y - innerR, width: innerR * 2, height: innerR * 2)
                    ctx.fill(Path(ellipseIn: iRect), with: .color(Color.white.opacity(isSelected ? 1.0 : 0.78 * depthAlpha)))
                }

                // Crisp 4-point white glint sparkle on rotating handful of stars + active star
                let glintWave = sin(time * 2.5 + Double(p.sampleIndex) * 2.17)
                if isSelected || (!isDimmed && p.sampleIndex % 17 == 0 && glintWave > 0.78) {
                    let strength: CGFloat = isSelected ? 1.0 : CGFloat((glintWave - 0.78) / 0.22)
                    let arm: CGFloat = isSelected ? 11.0 : (4.0 + strength * 4.5)
                    drawFourPointGlint(in: &ctx, center: p.screenPt, armLength: arm, opacity: Double(0.50 + strength * 0.48))
                }
            }

            if !sunDrawn, let sp = sunProj {
                drawCentralSun(in: &ctx, center: sp.pt, scale: sp.scale, time: time, isShipView: isShipView)
            }

            // 4. Sun Randomizer Flare Pulse Beam (0.55s ease-out beam from Sun -> randomly picked star)
            let flareAge = time - camera.flareStartTime
            if flareAge >= 0 && flareAge < 0.58,
               let sp = sunProj,
               let targetID = camera.flareTargetSampleID,
               let targetStar = projected.first(where: { samples[$0.sampleIndex].id == targetID }) {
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

            // 5. Galaxy Labels (Hubble Overview shows all 5; Ship View shows subtle horizon hints for others)
            for galaxy in SampleGalaxy.allCases {
                let a = galaxy.anchor3D
                let count = samples.filter { $0.galaxy == galaxy }.count
                let labelYOffset: Double = (focusedGalaxy == galaxy) ? 0.30 : 0.24
                guard let lp = camera.project(
                    wx: Double(a.x), wy: Double(a.y) + labelYOffset, wz: Double(a.z),
                    effYaw: effYaw, effPitch: effPitch,
                    focal: focal, effDist: effDist,
                    size: canvasSize
                ) else { continue }

                if lp.pt.x < 40 || lp.pt.x > canvasSize.width - 40 || lp.pt.y < 46 || lp.pt.y > canvasSize.height - 28 {
                    continue
                }
                if focusedGalaxy == galaxy { continue } // Already highlighted in top Galaxy Picker bar

                let isDimmed = isShipView
                let labelText = Text("\(galaxy.rawValue)\(count > 0 && !isDimmed ? " · \(count)" : "")")
                    .font(.system(size: isDimmed ? 8.5 : 10.5, weight: .heavy, design: .rounded))
                    .foregroundColor(galaxy.midColor.opacity(isDimmed ? 0.42 : (count > 0 ? 0.92 : 0.35)))
                ctx.draw(ctx.resolve(labelText), at: lp.pt, anchor: .center)
            }
        }
    }

    private func drawCentralSun(
        in ctx: inout GraphicsContext,
        center: CGPoint,
        scale: Double,
        time: TimeInterval,
        isShipView: Bool
    ) {
        let pulse = 1.0 + 0.045 * sin(time * 1.9)
        let coreR = min(max(CGFloat(scale * 0.068) * CGFloat(pulse), isShipView ? 9.0 : 14.0), 24.0)
        let coronaR = coreR * 2.5

        let coronaRect = CGRect(x: center.x - coronaR, y: center.y - coronaR, width: coronaR * 2, height: coronaR * 2)
        ctx.fill(
            Path(ellipseIn: coronaRect),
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

        let coreRect = CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)
        ctx.fill(
            Path(ellipseIn: coreRect),
            with: .radialGradient(
                Gradient(colors: [
                    Color.white,
                    Color(red: 1.0, green: 0.94, blue: 0.72),
                    Color(red: 1.0, green: 0.76, blue: 0.34)
                ]),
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

    // MARK: - Top Floating Galaxy Picker Bar (Hubble ALL <-> Ship Single-Galaxy Dive-In)

    private var galaxyPickerBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                galaxyPill(title: "ALL", color: theme.layerAccent, isActive: focusedGalaxy == nil) {
                    focusedGalaxy = nil
                }

                ForEach(SampleGalaxy.allCases) { galaxy in
                    galaxyPill(
                        title: galaxy.shortPickerLabel,
                        color: galaxy.midColor,
                        isActive: focusedGalaxy == galaxy
                    ) {
                        focusedGalaxy = galaxy
                    }
                }
            }
            .padding(4)
        }
        .fixedSize(horizontal: true, vertical: false)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.84))
        .cornerRadius(9)
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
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
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isActive ? color.opacity(0.85) : Color.clear, lineWidth: 1.1)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bottom Subtle 180° Compass Horizon Arc (-90° · 0° · +90°)

    private var compassArcStrip: some View {
        Button {
            resetCameraOrientation()
        } label: {
            ZStack {
                Canvas { ctx, sz in
                    let w = sz.width
                    let h = sz.height
                    let midX = w * 0.5

                    // Gentle curved horizon arc
                    var arc = Path()
                    arc.move(to: CGPoint(x: 10, y: h - 4))
                    arc.addQuadCurve(to: CGPoint(x: w - 10, y: h - 4), control: CGPoint(x: midX, y: -6))
                    ctx.stroke(arc, with: .color(Color.white.opacity(0.18)), lineWidth: 1.0)

                    // Calibrated angle ticks every 15 deg from -90 to +90
                    for step in -6...6 {
                        let t = Double(step + 6) / 12.0
                        let x = 10.0 + t * Double(w - 20)
                        let curveLift = 4.0 * t * (1.0 - t) * Double(h * 0.55)
                        let baseY = Double(h - 4) - curveLift
                        let tickH: Double = (step % 3 == 0) ? 6.0 : 3.2
                        var tick = Path()
                        tick.move(to: CGPoint(x: x, y: baseY))
                        tick.addLine(to: CGPoint(x: x, y: baseY + tickH))
                        ctx.stroke(tick, with: .color(Color.white.opacity(step == 0 ? 0.55 : 0.22)), lineWidth: 1.0)
                    }

                    // Active yaw angle indicator pip
                    let normYaw = min(max((liveCompassYawDeg + 90.0) / 180.0, 0.0), 1.0)
                    let pipX = 10.0 + normYaw * Double(w - 20)
                    let pipLift = 4.0 * normYaw * (1.0 - normYaw) * Double(h * 0.55)
                    let pipY = Double(h - 4) - pipLift
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: pipX - 3.2, y: pipY - 3.2, width: 6.4, height: 6.4)),
                        with: .color(theme.layerAccent)
                    )
                }
                .frame(width: 310, height: 22)

                HStack {
                    Text("-90°")
                    Spacer()
                    Text(abs(liveCompassYawDeg) < 2.0 ? "0°" : String(format: "%+.0f°", liveCompassYawDeg))
                        .foregroundColor(abs(liveCompassYawDeg) < 2.0 ? .white.opacity(0.52) : theme.layerAccent)
                    Spacer()
                    Text("+90°")
                }
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.38))
                .frame(width: 240)
                .offset(y: 7)
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Hit-Testing Against Projected 3D Stars (Prefers Closest Foreground Star)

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
        liveCompassYawDeg = 0
        camera.configureGoal(for: focusedGalaxy, resetAngles: true)
    }

    // MARK: - Off-Center Pan-Handle Reticle Cursor

    private func panHandleReticle(at reticlePt: CGPoint, size: CGSize) -> some View {
        let handleEnd = CGPoint(
            x: reticlePt.x + handleOffset.width,
            y: reticlePt.y + handleOffset.height
        )

        return ZStack {
            Canvas { ctx, _ in
                let r: CGFloat = 16.0
                let ringRect = CGRect(x: reticlePt.x - r, y: reticlePt.y - r, width: r * 2, height: r * 2)
                ctx.stroke(Path(ellipseIn: ringRect), with: .color(Color.white.opacity(0.86)), lineWidth: 1.4)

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

                let stemStart = CGPoint(x: reticlePt.x + 11.5, y: reticlePt.y + 11.5)
                var stem = Path()
                stem.move(to: stemStart)
                stem.addLine(to: handleEnd)
                ctx.stroke(stem, with: .color(Color.white.opacity(0.9)), style: StrokeStyle(lineWidth: 5.0, lineCap: .round))
                ctx.stroke(stem, with: .color(theme.layerAccent), style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
            }
            .allowsHitTesting(false)

            Circle()
                .fill(isDraggingReticle ? theme.layerAccent.opacity(0.28) : Color.white.opacity(0.11))
                .frame(width: 44, height: 44)
                .overlay(
                    Circle()
                        .stroke(isDraggingReticle ? theme.layerAccent : Color.white.opacity(0.55), lineWidth: 1.4)
                )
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
                            reticleNorm = CGPoint(
                                x: min(max(nx, 0.04), 0.96),
                                y: min(max(ny, 0.06), 0.94)
                            )

                            let probePt = CGPoint(
                                x: reticleNorm.x * size.width,
                                y: reticleNorm.y * size.height
                            )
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
                            let probePt = CGPoint(
                                x: reticleNorm.x * size.width,
                                y: reticleNorm.y * size.height
                            )
                            if let nearest = findNearestProjectedSample(to: probePt, maxDist: 48) {
                                withAnimation(.easeOut(duration: 0.12)) {
                                    reticleNorm = CGPoint(
                                        x: min(max(nearest.screenPt.x / max(size.width, 1), 0.05), 0.95),
                                        y: min(max(nearest.screenPt.y / max(size.height, 1), 0.07), 0.93)
                                    )
                                }
                                let chosen = samples[nearest.sampleIndex]
                                if chosen.id != selectedSample?.id {
                                    onAuditionSample(chosen, false)
                                }
                            }
                        }
                )
        }
    }

    // MARK: - Compact Floating Sample Card

    private func floatingSampleCard(sample: SampleItem, anchor: CGPoint, canvasSize: CGSize) -> some View {
        let cardW: CGFloat = 216
        let cardH: CGFloat = 56
        let placeLeft = anchor.x > canvasSize.width * 0.62
        let placeAbove = anchor.y > canvasSize.height * 0.66

        let targetX = placeLeft
            ? max(cardW * 0.5 + 54, anchor.x - cardW * 0.5 - 30)
            : min(canvasSize.width - cardW * 0.5 - 12, anchor.x + cardW * 0.5 + 46)
        let targetY = placeAbove
            ? max(cardH * 0.5 + 48, anchor.y - cardH * 0.5 - 24)
            : min(canvasSize.height - cardH * 0.5 - 28, anchor.y + cardH * 0.5 + 32)

        return HStack(spacing: 8) {
            MiniWaveformSpark(bins: sample.waveformBins, color: sample.galaxy.midColor)
                .frame(width: 40, height: 32)
                .background(Color.black.opacity(0.45))
                .cornerRadius(4)

            VStack(alignment: .leading, spacing: 2) {
                Text(sample.fileName)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Text(sample.formattedInfo)
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.gray)
                    .lineLimit(1)

                Text(sample.allTagLabels.prefix(3).joined(separator: " · "))
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(sample.galaxy.midColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(width: cardW, height: cardH)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(sample.galaxy.midColor.opacity(0.6), lineWidth: 1.1)
        )
        .shadow(color: Color.black.opacity(0.55), radius: 8)
        .position(x: targetX, y: targetY)
        .allowsHitTesting(false)
    }

    // MARK: - Smooth Relative Logarithmic Vertical Zoom Rail (1x to 6x)

    private var zoomSliderRail: some View {
        VStack(spacing: 5) {
            Text("ZOOM")
                .font(.system(size: 8, weight: .heavy, design: .monospaced))
                .foregroundColor(.gray)

            Text("6x")
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.65))

            GeometryReader { railGeo in
                let h = max(1, railGeo.size.height)
                let thumbY = (1.0 - CGFloat(zoomNorm)) * h

                ZStack {
                    Capsule()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 5)

                    VStack {
                        Spacer(minLength: 0)
                        Capsule()
                            .fill(theme.layerAccent)
                            .frame(width: 5, height: max(4, CGFloat(zoomNorm) * h))
                    }

                    Circle()
                        .fill(Color.white)
                        .frame(width: 16, height: 16)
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
                            if t <= 0.01 {
                                camera.panOffset = .zero
                            }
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

    // MARK: - Empty & Scanning Overlays

    private var emptyLibraryOverlay: some View {
        VStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 28, weight: .semibold))
                .foregroundColor(theme.layerAccent)

            Text("Link a Sample Folder to Light Up the Constellation")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(.white)

            Text("Drumba reads your iPad folders natively without duplicating WAVs.")
                .font(.system(size: 11.5))
                .foregroundColor(.gray)

            Button(action: onRequestLinkFolder) {
                HStack(spacing: 6) {
                    Image(systemName: "folder.badge.plus")
                    Text("+ Link Folder")
                        .font(.system(size: 12, weight: .bold))
                }
                .foregroundColor(.black)
                .padding(.horizontal, 18)
                .frame(height: 36)
                .background(theme.layerAccent)
                .cornerRadius(8)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(22)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92))
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(theme.layerAccent.opacity(0.45), lineWidth: 1.2))
    }

    private var noMatchesOverlay: some View {
        VStack(spacing: 6) {
            Text("No One-Shots Match Current Filters")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.white)
            Text("Adjust TAGS or TRAD ↔ WILD to show more stars.")
                .font(.system(size: 11))
                .foregroundColor(.gray)
        }
        .padding(16)
        .background(Color.black.opacity(0.75))
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.15), lineWidth: 1))
    }

    private var scanBanner: some View {
        HStack(spacing: 10) {
            ProgressView(value: scanProgress)
                .progressViewStyle(.linear)
                .tint(theme.layerAccent)
                .frame(width: 110)

            Text(scanStatusText)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.84))
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.layerAccent.opacity(0.5), lineWidth: 1))
    }
}

// MARK: - Reusable Mini Waveform Spark View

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