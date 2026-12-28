import SwiftUI

// MARK: - Precomputed Constellation Edge & Twinkle Seed

private struct ConstellationEdge: Equatable {
    let fromIndex: Int
    let toIndex: Int
    let galaxy: SampleGalaxy
}

// MARK: - NASA Solar-Plasma Neon Starfield Canvas + Off-Center Pan-Handle Reticle

struct ConstellationStarfieldView: View {
    let samples: [SampleItem]
    let selectedSample: SampleItem?
    let hasLinkedFolders: Bool
    let isScanning: Bool
    let scanProgress: Double
    let scanStatusText: String

    let onAuditionSample: (SampleItem, Bool) -> Void
    let onRequestLinkFolder: () -> Void

    @State private var zoomScale: CGFloat = 1.0
    @State private var pinchBaseZoom: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var panBaseOffset: CGSize = .zero

    /// Reticle position in viewport-normalized 0...1 coordinates
    @State private var reticleNorm: CGPoint = CGPoint(x: 0.34, y: 0.56)
    @State private var isDraggingReticle: Bool = false
    @State private var reticleDragStartNorm: CGPoint = .zero
    @State private var lastScrubAuditionTime: TimeInterval = 0

    /// Cached nearest-neighbor constellation filaments (rebuilt only when filtered sample list changes)
    @State private var edges: [ConstellationEdge] = []

    private let minZoom: CGFloat = 1.0
    private let maxZoom: CGFloat = 10.0
    private let handleOffset = CGSize(width: 28, height: 28)

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let reticlePt = CGPoint(
                x: reticleNorm.x * size.width,
                y: reticleNorm.y * size.height
            )

            ZStack {
                // Deep space backdrop
                LinearGradient(
                    colors: [
                        Color(red: 0.03, green: 0.035, blue: 0.055),
                        Color(red: 0.045, green: 0.05, blue: 0.075),
                        Color(red: 0.025, green: 0.03, blue: 0.048)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // Isolated 24 FPS TimelineView for solar breathing + tiny white 4-point glints
                TimelineView(.periodic(from: .now, by: 1.0 / 24.0)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    starfieldCanvas(size: size, time: t)
                }
                .allowsHitTesting(false)

                // Galaxy Titles
                galaxyLabelsLayer(size: size)
                    .allowsHitTesting(false)

                // Empty State Callout (when no folders are linked yet)
                if !hasLinkedFolders && !isScanning {
                    emptyLibraryOverlay
                } else if samples.isEmpty && !isScanning {
                    noMatchesOverlay
                }

                // Floating Tooltip Preview Card (smart positioning so it never clips)
                if let active = selectedSample, samples.contains(where: { $0.id == active.id }) {
                    let activePt = worldToScreen(
                        CGPoint(x: CGFloat(active.normalizedX), y: CGFloat(active.normalizedY)),
                        size: size
                    )
                    floatingSampleCard(sample: active, anchor: activePt, canvasSize: size)
                }

                // Off-Center Pan-Handle Reticle Cursor (always above stars)
                if !samples.isEmpty {
                    panHandleReticle(at: reticlePt, size: size)
                }

                // Left-Edge Vertical Zoom Slider (1x -> 10x)
                HStack {
                    zoomSliderRail
                        .padding(.leading, 10)
                    Spacer()
                }

                // Background Scan Progress Pill
                if isScanning {
                    VStack {
                        scanBanner
                            .padding(.top, 10)
                        Spacer()
                    }
                }
            }
            .contentShape(Rectangle())
            // Tap anywhere on starfield to snap reticle to nearest star & audition
            .simultaneousGesture(
                SpatialTapGesture()
                    .onEnded { value in
                        guard !samples.isEmpty else { return }
                        let pt = value.location
                        if let nearest = findNearestSample(toScreenPoint: pt, size: size, maxDist: 56) {
                            let sPt = worldToScreen(
                                CGPoint(x: CGFloat(nearest.normalizedX), y: CGFloat(nearest.normalizedY)),
                                size: size
                            )
                            reticleNorm = CGPoint(
                                x: min(max(sPt.x / max(size.width, 1), 0.04), 0.96),
                                y: min(max(sPt.y / max(size.height, 1), 0.06), 0.94)
                            )
                            onAuditionSample(nearest, true)
                        }
                    }
            )
            // Drag background to pan when zoomed in
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { drag in
                        guard !isDraggingReticle, zoomScale > 1.01 else { return }
                        let proposed = CGSize(
                            width: panBaseOffset.width + drag.translation.width,
                            height: panBaseOffset.height + drag.translation.height
                        )
                        panOffset = clampedPan(proposed, zoom: zoomScale, size: size)
                    }
                    .onEnded { _ in
                        panBaseOffset = panOffset
                    }
            )
            // Pinch to zoom smoothly between 1x and 10x
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        let next = min(max(pinchBaseZoom * value, minZoom), maxZoom)
                        zoomScale = next
                        panOffset = clampedPan(panOffset, zoom: next, size: size)
                        panBaseOffset = panOffset
                    }
                    .onEnded { _ in
                        pinchBaseZoom = zoomScale
                    }
            )
            .onChange(of: selectedSample?.id) { _, newID in
                guard !isDraggingReticle,
                      let id = newID,
                      let match = samples.first(where: { $0.id == id }) else { return }
                let sPt = worldToScreen(
                    CGPoint(x: CGFloat(match.normalizedX), y: CGFloat(match.normalizedY)),
                    size: size
                )
                reticleNorm = CGPoint(
                    x: min(max(sPt.x / max(size.width, 1), 0.06), 0.94),
                    y: min(max(sPt.y / max(size.height, 1), 0.08), 0.92)
                )
            }
        }
        .clipped()
        .onAppear {
            rebuildConstellationEdges()
        }
        .onChange(of: samples.map(\.id)) { _, _ in
            rebuildConstellationEdges()
        }
    }

    // MARK: - Coordinate Space Helpers

    private func worldToScreen(_ norm: CGPoint, size: CGSize) -> CGPoint {
        let cx = size.width * 0.5
        let cy = size.height * 0.5
        let rawX = norm.x * size.width
        let rawY = norm.y * size.height
        return CGPoint(
            x: cx + (rawX - cx) * zoomScale + panOffset.width,
            y: cy + (rawY - cy) * zoomScale + panOffset.height
        )
    }

    private func clampedPan(_ offset: CGSize, zoom: CGFloat, size: CGSize) -> CGSize {
        let maxX = max(0, size.width * (zoom - 1.0) * 0.5)
        let maxY = max(0, size.height * (zoom - 1.0) * 0.5)
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }

    private func findNearestSample(toScreenPoint pt: CGPoint, size: CGSize, maxDist: CGFloat) -> SampleItem? {
        var best: SampleItem? = nil
        var bestDistSq = maxDist * maxDist
        for item in samples {
            let sPt = worldToScreen(CGPoint(x: CGFloat(item.normalizedX), y: CGFloat(item.normalizedY)), size: size)
            let dx = sPt.x - pt.x
            let dy = sPt.y - pt.y
            let dSq = dx * dx + dy * dy
            if dSq < bestDistSq {
                bestDistSq = dSq
                best = item
            }
        }
        return best
    }

    // MARK: - GPU Starfield Canvas (Additive Solar Plasma + Constellation Filaments + White Glints)

    private func starfieldCanvas(size: CGSize, time: TimeInterval) -> some View {
        Canvas { context, canvasSize in
            // 1. Subtle calibrated space grid
            let step: CGFloat = 38.0
            var gridPath = Path()
            var x: CGFloat = 0
            while x <= canvasSize.width {
                gridPath.move(to: CGPoint(x: x, y: 0))
                gridPath.addLine(to: CGPoint(x: x, y: canvasSize.height))
                x += step
            }
            var y: CGFloat = 0
            while y <= canvasSize.height {
                gridPath.move(to: CGPoint(x: 0, y: y))
                gridPath.addLine(to: CGPoint(x: canvasSize.width, y: y))
                y += step
            }
            context.stroke(gridPath, with: .color(Color.white.opacity(0.032)), lineWidth: 1)

            // 2. Additive NASA Solar-Plasma Glow Layer
            context.drawLayer { glowCtx in
                glowCtx.blendMode = .plusLighter

                // Galaxy ambient plasma nebula clouds (soft radial wash radiating into space)
                for (gIdx, galaxy) in SampleGalaxy.allCases.enumerated() {
                    let center = worldToScreen(galaxy.anchorPoint, size: canvasSize)
                    let breathe = 1.0 + 0.06 * sin(time * 0.75 + Double(gIdx) * 1.3)
                    let radius = min(canvasSize.width, canvasSize.height) * 0.23 * sqrt(zoomScale) * CGFloat(breathe)
                    let nebulaRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                    glowCtx.fill(
                        Path(ellipseIn: nebulaRect),
                        with: .radialGradient(
                            Gradient(colors: [
                                galaxy.coreColor.opacity(0.14),
                                galaxy.midColor.opacity(0.09),
                                galaxy.outerColor.opacity(0.035),
                                Color.clear
                            ]),
                            center: center,
                            startRadius: 0,
                            endRadius: radius
                        )
                    )
                }

                // Delicate constellation filaments connecting sonic neighbors
                for edge in edges {
                    guard edge.fromIndex < samples.count, edge.toIndex < samples.count else { continue }
                    let a = samples[edge.fromIndex]
                    let b = samples[edge.toIndex]
                    let pA = worldToScreen(CGPoint(x: CGFloat(a.normalizedX), y: CGFloat(a.normalizedY)), size: canvasSize)
                    let pB = worldToScreen(CGPoint(x: CGFloat(b.normalizedX), y: CGFloat(b.normalizedY)), size: canvasSize)
                    if (pA.x < -40 && pB.x < -40) || (pA.x > canvasSize.width + 40 && pB.x > canvasSize.width + 40) { continue }
                    if (pA.y < -40 && pB.y < -40) || (pA.y > canvasSize.height + 40 && pB.y > canvasSize.height + 40) { continue }

                    var line = Path()
                    line.move(to: pA)
                    line.addLine(to: pB)
                    glowCtx.stroke(line, with: .color(edge.galaxy.midColor.opacity(0.24)), lineWidth: 0.9)
                }

                // Individual neon stars + solar halos + tiny 4-point white glint animations
                let selectedID = selectedSample?.id
                for (idx, item) in samples.enumerated() {
                    let pt = worldToScreen(CGPoint(x: CGFloat(item.normalizedX), y: CGFloat(item.normalizedY)), size: canvasSize)
                    guard pt.x >= -24, pt.x <= canvasSize.width + 24,
                          pt.y >= -24, pt.y <= canvasSize.height + 24 else { continue }

                    let isSelected = (item.id == selectedID)
                    let w = Double(item.traditionalWildScore)

                    // Evolving solar color shift from white-hot core to neon outer fringe
                    let phase = Double(idx % 37) * 0.41
                    let shimmer = 0.86 + 0.14 * sin(time * 2.2 + phase)
                    let starColor = w < 0.35
                        ? item.galaxy.coreColor
                        : (w < 0.70 ? item.galaxy.midColor : item.galaxy.outerColor)

                    let baseRadius: CGFloat = (isSelected ? 4.4 : (2.1 + CGFloat(item.brightness) * 1.4)) * (0.85 + 0.15 * min(zoomScale, 3.0))
                    let haloRadius: CGFloat = isSelected ? 22.0 : (baseRadius * 4.4)

                    // Soft radial light blur radiating into space
                    let haloRect = CGRect(x: pt.x - haloRadius, y: pt.y - haloRadius, width: haloRadius * 2, height: haloRadius * 2)
                    glowCtx.fill(
                        Path(ellipseIn: haloRect),
                        with: .radialGradient(
                            Gradient(colors: [
                                item.galaxy.coreColor.opacity((isSelected ? 0.85 : 0.42) * shimmer),
                                starColor.opacity((isSelected ? 0.50 : 0.24) * shimmer),
                                item.galaxy.outerColor.opacity(0.05),
                                Color.clear
                            ]),
                            center: pt,
                            startRadius: 0,
                            endRadius: haloRadius
                        )
                    )

                    // Crisp bright star core
                    let coreRect = CGRect(x: pt.x - baseRadius, y: pt.y - baseRadius, width: baseRadius * 2, height: baseRadius * 2)
                    glowCtx.fill(Path(ellipseIn: coreRect), with: .color(Color.white.opacity(isSelected ? 1.0 : 0.90)))

                    // Tiny white 4-point sparkle glint on rotating subset (~14% of stars) + active locked star
                    let glintWave = sin(time * 2.8 + Double(idx) * 1.93)
                    if isSelected || (idx % 7 == 0 && glintWave > 0.72) {
                        let strength: CGFloat = isSelected ? 1.0 : CGFloat((glintWave - 0.72) / 0.28)
                        let arm: CGFloat = isSelected ? 11.5 : (4.5 + strength * 4.5)
                        drawFourPointGlint(in: &glowCtx, center: pt, armLength: arm, opacity: Double(0.55 + strength * 0.45))
                    }
                }
            }
        }
    }

    private func drawFourPointGlint(in context: inout GraphicsContext, center: CGPoint, armLength: CGFloat, opacity: Double) {
        var cross = Path()
        cross.move(to: CGPoint(x: center.x - armLength, y: center.y))
        cross.addLine(to: CGPoint(x: center.x + armLength, y: center.y))
        cross.move(to: CGPoint(x: center.x, y: center.y - armLength))
        cross.addLine(to: CGPoint(x: center.x, y: center.y + armLength))
        context.stroke(cross, with: .color(Color.white.opacity(opacity)), lineWidth: 1.1)

        let diag = armLength * 0.46
        var diagCross = Path()
        diagCross.move(to: CGPoint(x: center.x - diag, y: center.y - diag))
        diagCross.addLine(to: CGPoint(x: center.x + diag, y: center.y + diag))
        diagCross.move(to: CGPoint(x: center.x + diag, y: center.y - diag))
        diagCross.addLine(to: CGPoint(x: center.x - diag, y: center.y + diag))
        context.stroke(diagCross, with: .color(Color.white.opacity(opacity * 0.6)), lineWidth: 0.7)
    }

    // MARK: - Galaxy Labels

    private func galaxyLabelsLayer(size: CGSize) -> some View {
        ZStack {
            ForEach(SampleGalaxy.allCases) { galaxy in
                let labelAnchor = CGPoint(
                    x: galaxy.anchorPoint.x,
                    y: max(0.06, galaxy.anchorPoint.y - 0.145)
                )
                let pt = worldToScreen(labelAnchor, size: size)
                let count = samples.filter { $0.galaxy == galaxy }.count

                VStack(spacing: 1) {
                    Text(galaxy.rawValue)
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .tracking(1.4)
                        .foregroundColor(galaxy.midColor.opacity(count > 0 ? 0.92 : 0.35))
                        .shadow(color: galaxy.midColor.opacity(0.65), radius: 6)

                    if count > 0 {
                        Text("\(count)")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.45))
                    }
                }
                .position(pt)
            }
        }
    }

    // MARK: - Off-Center Pan-Handle Reticle Cursor

    private func panHandleReticle(at reticlePt: CGPoint, size: CGSize) -> some View {
        let handleEnd = CGPoint(
            x: reticlePt.x + handleOffset.width,
            y: reticlePt.y + handleOffset.height
        )

        return ZStack {
            // Targeting brackets + center ring + diagonal pan-handle stem
            Canvas { ctx, _ in
                let r: CGFloat = 17.0
                let ringRect = CGRect(x: reticlePt.x - r, y: reticlePt.y - r, width: r * 2, height: r * 2)
                ctx.stroke(
                    Path(ellipseIn: ringRect),
                    with: .color(Color.white.opacity(0.88)),
                    lineWidth: 1.5
                )

                // Corner reticle brackets
                let b: CGFloat = 21.0
                let tick: CGFloat = 6.0
                var brackets = Path()
                // TL
                brackets.move(to: CGPoint(x: reticlePt.x - b, y: reticlePt.y - b + tick))
                brackets.addLine(to: CGPoint(x: reticlePt.x - b, y: reticlePt.y - b))
                brackets.addLine(to: CGPoint(x: reticlePt.x - b + tick, y: reticlePt.y - b))
                // TR
                brackets.move(to: CGPoint(x: reticlePt.x + b - tick, y: reticlePt.y - b))
                brackets.addLine(to: CGPoint(x: reticlePt.x + b, y: reticlePt.y - b))
                brackets.addLine(to: CGPoint(x: reticlePt.x + b, y: reticlePt.y - b + tick))
                // BL
                brackets.move(to: CGPoint(x: reticlePt.x - b, y: reticlePt.y + b - tick))
                brackets.addLine(to: CGPoint(x: reticlePt.x - b, y: reticlePt.y + b))
                brackets.addLine(to: CGPoint(x: reticlePt.x - b + tick, y: reticlePt.y + b))
                ctx.stroke(brackets, with: .color(theme.layerAccent.opacity(0.95)), lineWidth: 1.5)

                // Diagonal frying-pan handle connecting reticle rim to fingertip grip
                let stemStart = CGPoint(x: reticlePt.x + 12.0, y: reticlePt.y + 12.0)
                var stem = Path()
                stem.move(to: stemStart)
                stem.addLine(to: handleEnd)
                ctx.stroke(
                    stem,
                    with: .color(Color.white.opacity(0.92)),
                    style: StrokeStyle(lineWidth: 5.5, lineCap: .round)
                )
                ctx.stroke(
                    stem,
                    with: .color(theme.layerAccent),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                )
            }
            .allowsHitTesting(false)

            // Generous invisible touch grip centered over the off-center handle so finger never blocks stars
            Circle()
                .fill(isDraggingReticle ? theme.layerAccent.opacity(0.28) : Color.white.opacity(0.12))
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
                                x: min(max(nx, 0.05), 0.95),
                                y: min(max(ny, 0.06), 0.94)
                            )

                            let probePt = CGPoint(
                                x: reticleNorm.x * size.width,
                                y: reticleNorm.y * size.height
                            )
                            if let nearest = findNearestSample(toScreenPoint: probePt, size: size, maxDist: 38),
                               nearest.id != selectedSample?.id {
                                let now = Date().timeIntervalSinceReferenceDate
                                if now - lastScrubAuditionTime >= 0.068 {
                                    lastScrubAuditionTime = now
                                    onAuditionSample(nearest, false)
                                }
                            }
                        }
                        .onEnded { _ in
                            isDraggingReticle = false
                            let probePt = CGPoint(
                                x: reticleNorm.x * size.width,
                                y: reticleNorm.y * size.height
                            )
                            if let nearest = findNearestSample(toScreenPoint: probePt, size: size, maxDist: 48) {
                                let sPt = worldToScreen(
                                    CGPoint(x: CGFloat(nearest.normalizedX), y: CGFloat(nearest.normalizedY)),
                                    size: size
                                )
                                withAnimation(.easeOut(duration: 0.12)) {
                                    reticleNorm = CGPoint(
                                        x: min(max(sPt.x / max(size.width, 1), 0.05), 0.95),
                                        y: min(max(sPt.y / max(size.height, 1), 0.06), 0.94)
                                    )
                                }
                                if nearest.id != selectedSample?.id {
                                    onAuditionSample(nearest, false)
                                }
                            }
                        }
                )
        }
    }

    // MARK: - Compact Floating Sample Card

    private func floatingSampleCard(sample: SampleItem, anchor: CGPoint, canvasSize: CGSize) -> some View {
        let cardW: CGFloat = 216
        let cardH: CGFloat = 58
        let placeLeft = anchor.x > canvasSize.width * 0.62
        let placeAbove = anchor.y > canvasSize.height * 0.68

        let targetX = placeLeft
            ? max(cardW * 0.5 + 54, anchor.x - cardW * 0.5 - 32)
            : min(canvasSize.width - cardW * 0.5 - 12, anchor.x + cardW * 0.5 + 48)
        let targetY = placeAbove
            ? max(cardH * 0.5 + 12, anchor.y - cardH * 0.5 - 24)
            : min(canvasSize.height - cardH * 0.5 - 12, anchor.y + cardH * 0.5 + 34)

        return HStack(spacing: 8) {
            MiniWaveformSpark(bins: sample.waveformBins, color: sample.galaxy.midColor)
                .frame(width: 42, height: 34)
                .background(Color.black.opacity(0.4))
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
        .padding(.vertical, 7)
        .frame(width: cardW, height: cardH)
        .background(Color(red: 0.10, green: 0.11, blue: 0.14).opacity(0.92))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(sample.galaxy.midColor.opacity(0.6), lineWidth: 1.1)
        )
        .shadow(color: Color.black.opacity(0.55), radius: 8)
        .position(x: targetX, y: targetY)
        .allowsHitTesting(false)
    }

    // MARK: - Vertical Zoom Rail (1x to 10x)

    private var zoomSliderRail: some View {
        VStack(spacing: 5) {
            Text("ZOOM")
                .font(.system(size: 8, weight: .heavy, design: .monospaced))
                .foregroundColor(.gray)

            Text("10x")
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.7))

            GeometryReader { railGeo in
                let h = max(1, railGeo.size.height)
                let norm = (zoomScale - minZoom) / (maxZoom - minZoom)
                let thumbY = (1.0 - norm) * h

                ZStack {
                    Capsule()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 5)

                    VStack {
                        Spacer(minLength: 0)
                        Capsule()
                            .fill(theme.layerAccent)
                            .frame(width: 5, height: max(4, norm * h))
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
                            let t = 1.0 - min(max(drag.location.y / h, 0.0), 1.0)
                            let next = minZoom + t * (maxZoom - minZoom)
                            zoomScale = next
                            pinchBaseZoom = next
                            if next <= 1.02 {
                                panOffset = .zero
                                panBaseOffset = .zero
                            }
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        zoomScale = 1.0
                        pinchBaseZoom = 1.0
                        panOffset = .zero
                        panBaseOffset = .zero
                    }
                }
            }
            .frame(width: 28, height: 130)

            Text(zoomScale < 1.05 ? "1x" : String(format: "%.1fx", zoomScale))
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundColor(zoomScale > 1.05 ? theme.layerAccent : .white.opacity(0.7))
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
        .background(Color.black.opacity(0.72))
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
        .background(Color.black.opacity(0.82))
        .cornerRadius(8)
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.layerAccent.opacity(0.5), lineWidth: 1))
    }

    // MARK: - Precompute Nearest-Neighbor Constellation Filaments

    private func rebuildConstellationEdges() {
        guard samples.count >= 2 else {
            edges = []
            return
        }

        // Cap filaments per galaxy so the canvas stays bright and clean even with 2,000+ hits
        var built: [ConstellationEdge] = []
        var byGalaxy: [SampleGalaxy: [Int]] = [:]
        for (idx, item) in samples.enumerated() {
            byGalaxy[item.galaxy, default: []].append(idx)
        }

        for (galaxy, indices) in byGalaxy {
            guard indices.count >= 2 else { continue }
            let strideStep = max(1, indices.count / 24)
            var visitedPairs = Set<UInt64>()

            for iPos in stride(from: 0, to: indices.count, by: strideStep) {
                let aIdx = indices[iPos]
                let a = samples[aIdx]
                var bestIdx = -1
                var bestDistSq: Float = 0.014 // Max normalized distance squared (~0.118)

                for bIdx in indices where bIdx != aIdx {
                    let b = samples[bIdx]
                    let dx = a.normalizedX - b.normalizedX
                    let dy = a.normalizedY - b.normalizedY
                    let dSq = dx * dx + dy * dy
                    if dSq < bestDistSq && dSq > 0.00025 {
                        bestDistSq = dSq
                        bestIdx = bIdx
                    }
                }

                if bestIdx >= 0 {
                    let lo = UInt64(min(aIdx, bestIdx))
                    let hi = UInt64(max(aIdx, bestIdx))
                    let key = (lo << 32) | hi
                    if visitedPairs.insert(key).inserted {
                        built.append(ConstellationEdge(fromIndex: aIdx, toIndex: bestIdx, galaxy: galaxy))
                    }
                }
            }
        }
        edges = built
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