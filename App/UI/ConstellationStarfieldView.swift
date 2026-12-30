import SwiftUI
import UIKit

// MARK: - Shared UI Subcomponents (VIEW Switcher, Compass Arc)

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

// MARK: - One-Shots 3D Constellation Starfield (Clusters + UNIVERSE + 4-Line Nebula + 300ms Warp)

struct ConstellationStarfieldView: View {
    let samples: [SampleItem]
    let libraryRevision: Int
    let selectedSample: SampleItem?
    @Binding var focusedGalaxy: SampleGalaxy?
    @Binding var isUniverseMode: Bool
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

    @ObservedObject private var nebulaSettings = UniverseNebulaSettings.shared

    @State private var camera = StarfieldCameraRig()
    @State private var gyro = GyroParallaxSensor()
    @State private var galaxyCounts: [SampleGalaxy: Int] = [:]
    @State private var useEmergencyCanvasFallback: Bool = false

    @State private var zoomNorm: Double = 0.0
    @State private var pinchBaseNorm: Double = 0.0

    // Independent magnifier memory for Cluster view vs UNIVERSE view
    @State private var reticleNorm: CGPoint = CGPoint(x: 0.34, y: 0.58)
    @State private var savedClusterReticleNorm: CGPoint = CGPoint(x: 0.34, y: 0.58)
    @State private var savedUniverseReticleNorm: CGPoint = CGPoint(x: 0.54, y: 0.48)
    @State private var isDraggingReticle: Bool = false
    @State private var reticleDragStartNorm: CGPoint = .zero
    @State private var lastScrubAuditionTime: TimeInterval = 0

    // Clean open: floating pillbox stays hidden until the magnifier hovers/taps a sample or Random triggers
    @State private var isPillboxRevealed: Bool = false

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
                        selectedSampleID: isPillboxRevealed ? selectedSample?.id : nil,
                        focusedGalaxy: focusedGalaxy,
                        isUniverseMode: isUniverseMode,
                        viewStyle: viewStyle,
                        zoomNorm: zoomNorm,
                        isDraggingReticle: isDraggingReticle,
                        reticleNorm: reticleNorm,
                        nebulaSnapshot: nebulaSettings.snapshot,
                        onAuditionSample: { sample, force in
                            isPillboxRevealed = true
                            onAuditionSample(sample, force)
                        },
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

                // Top Constellation HUD Row: Top-Left UNIVERSE Pill · Dead-Center Cluster Picker · Top-Right VIEW Switcher
                VStack(spacing: 4) {
                    ZStack(alignment: .top) {
                        HStack(alignment: .top) {
                            universeToggleButton
                            Spacer()
                            ConstellationViewStyleSwitcher(viewStyle: $viewStyle, theme: theme)
                        }

                        galaxyPickerBar
                            .padding(.top, 2)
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

                        if !isUniverseMode,
                           let sunPt = camera.lastSunScreenPt,
                           hypot(pt.x - sunPt.x, pt.y - sunPt.y) <= 32,
                           !samples.isEmpty {
                            isPillboxRevealed = true
                            onTriggerSunRandom()
                            return
                        }

                        guard !samples.isEmpty else { return }
                        if let nearest = findNearestProjectedSample(to: pt, maxDist: 48) {
                            reticleNorm = CGPoint(
                                x: min(max(nearest.screenPt.x / max(size.width, 1), 0.05), 0.95),
                                y: min(max(nearest.screenPt.y / max(size.height, 1), 0.07), 0.93)
                            )
                            saveActiveReticlePosition()
                            isPillboxRevealed = true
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
                        let minP: Double = (focusedGalaxy == nil && !isUniverseMode) ? 0.18 : -0.45
                        let maxP: Double = (focusedGalaxy == nil && !isUniverseMode) ? 1.15 : 0.85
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
            .onChange(of: isUniverseMode) { _, nowUniverse in
                if nowUniverse {
                    savedClusterReticleNorm = reticleNorm
                    reticleNorm = savedUniverseReticleNorm
                } else {
                    savedUniverseReticleNorm = reticleNorm
                    reticleNorm = savedClusterReticleNorm
                }
                zoomNorm = 0.0
                pinchBaseNorm = 0.0
                isPillboxRevealed = false
                camera.beginUniverseWarp(toUniverse: nowUniverse, focusedGalaxy: focusedGalaxy)
            }
            .onChange(of: focusedGalaxy) { _, newGalaxy in
                guard !isUniverseMode, !camera.isWarping else { return }
                zoomNorm = 0.0
                pinchBaseNorm = 0.0
                camera.configureGoal(for: newGalaxy, isUniverse: false, resetAngles: true)
            }
            .onChange(of: sunPulseTrigger) { _, _ in
                isPillboxRevealed = true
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
                    saveActiveReticlePosition()
                }
            }
            .onChange(of: selectedSample?.id) { _, newID in
                if camera.flareTargetSampleID == nil && Date().timeIntervalSinceReferenceDate - camera.flareStartTime < 0.25 {
                    camera.flareTargetSampleID = newID
                }
                guard isPillboxRevealed,
                      !isDraggingReticle,
                      let id = newID,
                      let match = camera.lastProjectedStars.first(where: { $0.sampleIndex < samples.count && samples[$0.sampleIndex].id == id }) else { return }
                reticleNorm = CGPoint(
                    x: min(max(match.screenPt.x / max(size.width, 1), 0.06), 0.94),
                    y: min(max(match.screenPt.y / max(size.height, 1), 0.08), 0.92)
                )
                saveActiveReticlePosition()
            }
        }
        .clipped()
        .onAppear {
            checkGraphicsCrashSentinel()
            rebuildGalaxyCounts()
            isPillboxRevealed = false
            camera.universeBlend = isUniverseMode ? 1.0 : 0.0
            reticleNorm = isUniverseMode ? savedUniverseReticleNorm : savedClusterReticleNorm
            camera.configureGoal(for: focusedGalaxy, isUniverse: isUniverseMode, resetAngles: true)
            gyro.setEnabled(gyroEnabled)
        }
        .onDisappear { gyro.stop() }
        .onChange(of: gyroEnabled) { _, enabled in gyro.setEnabled(enabled) }
        .onChange(of: libraryRevision) { _, _ in rebuildGalaxyCounts() }
        .onChange(of: samples.count) { _, _ in rebuildGalaxyCounts() }
    }

    private func saveActiveReticlePosition() {
        if isUniverseMode {
            savedUniverseReticleNorm = reticleNorm
        } else {
            savedClusterReticleNorm = reticleNorm
        }
    }

    private var universeToggleButton: some View {
        Button {
            isUniverseMode.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "hurricane")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(isUniverseMode ? .black : theme.allAccent)
                Text("UNIVERSE")
                    .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                    .tracking(0.8)
                    .foregroundColor(isUniverseMode ? .black : .white.opacity(0.92))
            }
            .padding(.horizontal, 13)
            .frame(height: 31)
            .background(
                isUniverseMode
                    ? LinearGradient(
                        colors: [theme.allAccent, Color(red: 0.44, green: 0.86, blue: 1.0)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    : LinearGradient(
                        colors: [Color(red: 0.09, green: 0.11, blue: 0.16).opacity(0.92), Color(red: 0.07, green: 0.09, blue: 0.13).opacity(0.92)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
            )
            .cornerRadius(16)
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(isUniverseMode ? theme.allAccent : theme.allAccent.opacity(0.55), lineWidth: isUniverseMode ? 1.4 : 1.1)
            )
            .shadow(color: isUniverseMode ? theme.allAccent.opacity(0.35) : Color.black.opacity(0.45), radius: 8)
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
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
                    DispatchQueue.main.async {
                        isPillboxRevealed = true
                        onAuditionSample(candidate, false)
                    }
                }
            }
        }

        let (focal, effDist) = camera.effectiveFocalAndDist(zoomNorm: zoomNorm, size: size)
        let projected = camera.lastProjectedStars
        let sunProj = (camera.universeBlend < 0.5) ? camera.lastSunProj : nil
        let densityScale: CGFloat = samples.count > 1200 ? 0.74 : (samples.count > 500 ? 0.86 : 1.0)
        let selectedID = isPillboxRevealed ? selectedSample?.id : nil
        let isShipView = (focusedGalaxy != nil) && !isUniverseMode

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

                let starTint: Color
                if isUniverseMode {
                    let u = camera.universeTraits(for: item).rgb
                    starTint = Color(red: Double(u.0), green: Double(u.1), blue: Double(u.2))
                } else {
                    let w = item.traditionalWildScore
                    starTint = w < 0.35 ? item.galaxy.coreColor : (w < 0.70 ? item.galaxy.midColor : item.galaxy.outerColor)
                }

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
        let clusterLabelOpacity = max(0.0, 1.0 - camera.universeBlend * 1.6)
        let isShipView = (focusedGalaxy != nil) && (camera.universeBlend < 0.5)

        // 0. Optional 4-Line UNIVERSE Nebula Debug Spines (toggleable in Wrench Settings)
        if nebulaSettings.snapshot.showSpines && camera.universeBlend > 0.05 {
            let snap = nebulaSettings.snapshot
            let spineAlpha = min(1.0, camera.universeBlend) * 0.85
            let segs = 20

            for lineID in UniverseNebulaLineID.allCases {
                let cfg = snap.config(for: lineID)
                guard cfg.visible else { continue }

                var path = Path()
                var started = false
                var firstPt: CGPoint? = nil
                var lastPt: CGPoint? = nil

                for k in 0...segs {
                    let s = (Double(k) / Double(segs)) * 2.0 - 1.0
                    let p3 = UniverseNebulaGeometry.evalSpinePoint(lineID: lineID, config: cfg, s: s, spread: snap.spread)
                    if let proj = camera.project(wx: p3.x, wy: p3.y, wz: p3.z, effYaw: effYaw, effPitch: effPitch, focal: focal, effDist: effDist, size: canvasSize) {
                        if !started {
                            path.move(to: proj.pt)
                            firstPt = proj.pt
                            started = true
                        } else {
                            path.addLine(to: proj.pt)
                        }
                        lastPt = proj.pt
                    }
                }

                if started {
                    ctx.stroke(
                        path,
                        with: .color(lineID.debugColor.opacity(spineAlpha)),
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round, dash: [5, 4])
                    )
                    if let endPt = lastPt {
                        let tag = Text(lineID.label)
                            .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(lineID.debugColor.opacity(spineAlpha))
                        ctx.draw(ctx.resolve(tag), at: CGPoint(x: endPt.x, y: endPt.y - 10), anchor: .center)
                    }
                    if let startPt = firstPt {
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: startPt.x - 2.5, y: startPt.y - 2.5, width: 5, height: 5)),
                            with: .color(lineID.debugColor.opacity(spineAlpha))
                        )
                    }
                }
            }
        }

        // 1. Randomizer Flare Pulse Beam
        let flareAge = time - camera.flareStartTime
        if flareAge >= 0 && flareAge < 0.58,
           let targetID = camera.flareTargetSampleID,
           let targetStar = camera.lastProjectedStars.first(where: { $0.sampleIndex < samples.count && samples[$0.sampleIndex].id == targetID }) {
            let t = flareAge / 0.58
            let fade = 1.0 - t
            if camera.universeBlend < 0.5, let sp = camera.lastSunProj {
                var beam = Path()
                beam.move(to: sp.pt)
                beam.addLine(to: targetStar.screenPt)
                ctx.stroke(
                    beam,
                    with: .color(Color(red: 1.0, green: 0.90, blue: 0.55).opacity(fade * 0.65)),
                    style: StrokeStyle(lineWidth: CGFloat(2.4 * fade + 0.6), lineCap: .round)
                )
            }
            let ringR = CGFloat(8.0 + t * 32.0)
            ctx.stroke(
                Path(ellipseIn: CGRect(x: targetStar.screenPt.x - ringR, y: targetStar.screenPt.y - ringR, width: ringR * 2, height: ringR * 2)),
                with: .color((isUniverseMode ? theme.allAccent : Color.white).opacity(fade * 0.85)),
                lineWidth: 1.5
            )
        }

        // 2. Galaxy Labels (Hidden smoothly in Universe Mode)
        if clusterLabelOpacity > 0.02 {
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

                let baseOp = isShipView ? 0.42 : (count > 0 ? 0.92 : 0.35)
                let labelText = Text("\(galaxy.displayTitle)\(count > 0 && !isShipView ? " · \(count)" : "")")
                    .font(.system(size: isShipView ? 8.5 : 10.5, weight: .heavy, design: .rounded))
                    .foregroundColor(galaxy.midColor.opacity(baseOp * clusterLabelOpacity))
                ctx.draw(ctx.resolve(labelText), at: lp.pt, anchor: .center)
            }
        }

        // 3. Bottom Subtle 180° Compass Horizon Arc
        drawCompassHorizonArc(
            in: &ctx,
            canvasSize: canvasSize,
            yawRad: camera.yaw,
            accentColor: isUniverseMode ? theme.allAccent : theme.layerAccent
        )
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
                galaxyPill(title: "ALL", color: theme.layerAccent, isActive: !isUniverseMode && focusedGalaxy == nil) {
                    focusedGalaxy = nil
                    if isUniverseMode { isUniverseMode = false }
                }
                ForEach(SampleGalaxy.allCases) { galaxy in
                    galaxyPill(title: galaxy.shortPickerLabel, color: galaxy.midColor, isActive: !isUniverseMode && focusedGalaxy == galaxy) {
                        focusedGalaxy = galaxy
                        if isUniverseMode { isUniverseMode = false }
                    }
                }
            }
            .padding(4)
        }
        .fixedSize(horizontal: true, vertical: false)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.84))
        .cornerRadius(9)
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.white.opacity(isUniverseMode ? 0.09 : 0.14), lineWidth: 1))
        .opacity(isUniverseMode ? 0.72 : 1.0)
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
        if isPillboxRevealed,
           !camera.isWarping,
           let active = selectedSample,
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
        camera.configureGoal(for: isUniverseMode ? nil : focusedGalaxy, isUniverse: isUniverseMode, resetAngles: true)
    }

    private func panHandleReticle(at reticlePt: CGPoint, size: CGSize) -> some View {
        let handleEnd = CGPoint(x: reticlePt.x + handleOffset.width, y: reticlePt.y + handleOffset.height)
        let reticleAccent = isUniverseMode ? theme.allAccent : theme.layerAccent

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
                ctx.stroke(brackets, with: .color(reticleAccent.opacity(0.95)), lineWidth: 1.4)

                var stem = Path()
                stem.move(to: CGPoint(x: reticlePt.x + 11.5, y: reticlePt.y + 11.5))
                stem.addLine(to: handleEnd)
                ctx.stroke(stem, with: .color(Color.white.opacity(0.9)), style: StrokeStyle(lineWidth: 5.0, lineCap: .round))
                ctx.stroke(stem, with: .color(reticleAccent), style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
            }
            .allowsHitTesting(false)

            Circle()
                .fill(isDraggingReticle ? reticleAccent.opacity(0.28) : Color.white.opacity(0.11))
                .frame(width: 44, height: 44)
                .overlay(Circle().stroke(isDraggingReticle ? reticleAccent : Color.white.opacity(0.55), lineWidth: 1.4))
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
                            saveActiveReticlePosition()

                            let probePt = CGPoint(x: reticleNorm.x * size.width, y: reticleNorm.y * size.height)
                            if let nearest = findNearestProjectedSample(to: probePt, maxDist: 38) {
                                let candidate = samples[nearest.sampleIndex]
                                let shouldTrigger = (!isPillboxRevealed) || (candidate.id != selectedSample?.id)
                                if shouldTrigger {
                                    let now = Date().timeIntervalSinceReferenceDate
                                    if now - lastScrubAuditionTime >= 0.068 {
                                        lastScrubAuditionTime = now
                                        isPillboxRevealed = true
                                        onAuditionSample(candidate, false)
                                    }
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
                                saveActiveReticlePosition()
                                let chosen = samples[nearest.sampleIndex]
                                let wasHidden = !isPillboxRevealed
                                isPillboxRevealed = true
                                if wasHidden || chosen.id != selectedSample?.id {
                                    onAuditionSample(chosen, false)
                                }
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
        let accent = isUniverseMode ? theme.allAccent : sample.galaxy.midColor

        return HStack(spacing: 8) {
            MiniWaveformSpark(bins: sample.waveformBins, color: accent)
                .frame(width: 40, height: 32)
                .background(Color.black.opacity(0.45))
                .cornerRadius(4)

            VStack(alignment: .leading, spacing: 2) {
                Text(sample.fileName).font(.system(size: 10.5, weight: .bold)).foregroundColor(.white).lineLimit(1)
                Text(sample.formattedInfo).font(.system(size: 8.5, weight: .medium, design: .monospaced)).foregroundColor(.gray).lineLimit(1)
                Text(sample.allTagLabels.prefix(3).joined(separator: " · ")).font(.system(size: 8.5, weight: .semibold)).foregroundColor(accent).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(width: cardW, height: cardH)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(0.92))
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(accent.opacity(0.62), lineWidth: 1.1))
        .shadow(color: Color.black.opacity(0.55), radius: 8)
        .position(x: targetX, y: targetY)
    }

    private var zoomSliderRail: some View {
        let railAccent = isUniverseMode ? theme.allAccent : theme.layerAccent
        return VStack(spacing: 5) {
            Text("ZOOM").font(.system(size: 8, weight: .heavy, design: .monospaced)).foregroundColor(.gray)
            Text("6x").font(.system(size: 8.5, weight: .bold, design: .monospaced)).foregroundColor(.white.opacity(0.65))

            GeometryReader { railGeo in
                let h = max(1, railGeo.size.height)
                let thumbY = (1.0 - CGFloat(zoomNorm)) * h

                ZStack {
                    Capsule().fill(Color.white.opacity(0.14)).frame(width: 5)
                    VStack {
                        Spacer(minLength: 0)
                        Capsule().fill(railAccent).frame(width: 5, height: max(4, CGFloat(zoomNorm) * h))
                    }
                    Circle().fill(Color.white).frame(width: 16, height: 16)
                        .overlay(Circle().stroke(railAccent, lineWidth: 2))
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
                .foregroundColor(displayedZoomFactor > 1.05 ? railAccent : .white.opacity(0.65))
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

// MARK: - Drum Kits "Milky Way" Clustered Galaxy + 16-Channel Inspect View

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
    @State private var isPillboxRevealed: Bool = false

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
                    selectedKitName: isPillboxRevealed ? selectedKit?.name : nil,
                    inspectedKit: inspectedKit,
                    selectedInspectChannel: selectedInspectChannel,
                    viewStyle: viewStyle,
                    zoomNorm: zoomNorm,
                    isDraggingReticle: isDraggingReticle,
                    reticleNorm: reticleNorm,
                    onHoverKit: { kit in
                        isPillboxRevealed = true
                        onSelectKit(kit)
                    },
                    onHoverChannel: { chIdx in
                        isPillboxRevealed = true
                        onSelectAndAuditionChannel(chIdx)
                    }
                )
                .allowsHitTesting(false)

                TimelineView(.periodic(from: .now, by: 1.0 / 20.0)) { timeline in
                    let now = timeline.date.timeIntervalSinceReferenceDate
                    kitHudCanvas(size: size, time: now)
                }
                .allowsHitTesting(false)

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
                            isPillboxRevealed = true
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
                isPillboxRevealed = false
                camera.configureDrumKitGoal(isInspecting: newInspectName != nil, resetAngles: true)
            }
            .onChange(of: selectedKit?.name) { _, newName in
                guard isPillboxRevealed,
                      !isDraggingReticle,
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
                isPillboxRevealed = true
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
            isPillboxRevealed = false
            camera.configureDrumKitGoal(isInspecting: inspectedKit != nil, resetAngles: true, immediate: true)
            gyro.setEnabled(gyroEnabled)
        }
        .onDisappear { gyro.stop() }
        .onChange(of: gyroEnabled) { _, enabled in gyro.setEnabled(enabled) }
    }

    private func kitHudCanvas(size: CGSize, time: TimeInterval) -> some View {
        Canvas { ctx, canvasSize in
            if let kit = inspectedKit {
                for node in camera.lastProjectedKitNodes {
                    let chIdx = node.index
                    let isSel = isPillboxRevealed && (chIdx == selectedInspectChannel)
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
                    let isSel = isPillboxRevealed && (kit.name == selectedKit?.name)
                    let labelY = node.screenPt.y - (isSel ? 24 : 18)
                    if node.screenPt.x < 40 || node.screenPt.x > canvasSize.width - 40 || labelY < 48 || labelY > canvasSize.height - 34 { continue }

                    let lbl = Text(kit.name.uppercased())
                        .font(.system(size: isSel ? 10 : 8.5, weight: isSel ? .heavy : .bold, design: .rounded))
                        .foregroundColor(isSel ? theme.layerAccent : MilkyWayPalette.color(for: kit.colorIndex).opacity(0.78))
                    ctx.draw(ctx.resolve(lbl), at: CGPoint(x: node.screenPt.x, y: labelY), anchor: .center)
                }
            }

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

            drawCompassHorizonArc(in: &ctx, canvasSize: canvasSize, yawRad: camera.yaw, accentColor: theme.layerAccent)
        }
    }

    @ViewBuilder
    private func floatingTrackingCardOverlay(size: CGSize) -> some View {
        if isPillboxRevealed,
           let kit = inspectedKit,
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
        } else if isPillboxRevealed,
                  inspectedKit == nil,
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
                                    if (!isPillboxRevealed || hit.index != selectedInspectChannel) && (now - lastScrubTime >= 0.075) {
                                        lastScrubTime = now
                                        isPillboxRevealed = true
                                        onSelectAndAuditionChannel(hit.index)
                                    }
                                } else if hit.index < kits.count, (!isPillboxRevealed || kits[hit.index].name != selectedKit?.name) {
                                    lastScrubTime = now
                                    isPillboxRevealed = true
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
                                let wasHidden = !isPillboxRevealed
                                isPillboxRevealed = true
                                if inspectedKit != nil {
                                    if wasHidden || hit.index != selectedInspectChannel {
                                        onSelectAndAuditionChannel(hit.index)
                                    }
                                } else if hit.index < kits.count, (wasHidden || kits[hit.index].name != selectedKit?.name) {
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