import SwiftUI

// MARK: - Single-Layer Waveform Display (Trim Handles, Draggable LOOP IN/OUT, Polarity Flip & Smooth Extended AHD Curve)

struct WaveformDisplayView: View {
    private enum DragHandle {
        case start
        case end
        case loopStart
        case loopEnd
    }

    @ObservedObject var audio: AudioEngine
    let channelIndex: Int
    let slot: AuditionSlot
    let layerIndex: Int
    let amber: Color
    var compact: Bool = false
    var isSelectedForEdit: Bool = false
    var isFlashing: Bool = false
    var onSelectLayer: (() -> Void)? = nil
    var onRequestImport: (() -> Void)? = nil

    @State private var activeHandle: DragHandle? = nil

    private let markerColor = Color(red: 0.88, green: 0.30, blue: 0.22)
    private var loopColor: Color { DrumbaTheme.current.loopMarker }

    private var coordSpaceName: String {
        "waveformSpace-\(channelIndex)-\(slot.rawValue)-\(layerIndex)-\(compact ? "c" : "f")"
    }

    var body: some View {
        let sIdx = slot.rawValue
        let channel = audio.channels[channelIndex]
        let layer = channel.slots[sIdx].layers[layerIndex]
        let bins = layer.waveformBins
        let minBins = layer.waveformMinBins
        let maxBins = layer.waveformMaxBins
        let hasSignedBins = (minBins.count == bins.count && maxBins.count == bins.count && !bins.isEmpty)
        let isInverted = compact ? (layer.invertPolarity != channel.allInvertPolarity) : layer.invertPolarity
        let trimmedMs = layer.trimmedDurationMs
        let displayedHoldMs = layer.effectiveHoldMs

        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let midY = h / 2.0
            let startX = CGFloat(layer.trimStart) * w
            let endX = CGFloat(layer.trimEnd) * w
            let loopStartX = CGFloat(layer.loopStart) * w
            let loopEndX = CGFloat(layer.loopEnd) * w

            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.55).cornerRadius(6)

                if bins.isEmpty {
                    emptyLayerView(w: w, h: h)
                } else {
                    Canvas { context, size in
                        let cw = max(1, size.width)
                        let ch = max(1, size.height)
                        let cMidY = ch * 0.5
                        let cStartX = CGFloat(layer.trimStart) * cw
                        let cEndX = CGFloat(layer.trimEnd) * cw
                        let cLoopInX = CGFloat(layer.loopStart) * cw
                        let cLoopOutX = CGFloat(layer.loopEnd) * cw

                        // Loop Region Shaded Overlay (behind waveform so peaks stay crisp)
                        if layer.loopEnabled && cLoopOutX > cLoopInX {
                            let loopRect = CGRect(x: cLoopInX, y: 0, width: cLoopOutX - cLoopInX, height: ch)
                            context.fill(Path(loopRect), with: .color(loopColor.opacity(0.14)))

                            var topRail = Path()
                            topRail.move(to: CGPoint(x: cLoopInX, y: 1.5))
                            topRail.addLine(to: CGPoint(x: cLoopOutX, y: 1.5))
                            context.stroke(topRail, with: .color(loopColor.opacity(0.70)), lineWidth: 2.0)

                            var botRail = Path()
                            botRail.move(to: CGPoint(x: cLoopInX, y: ch - 1.5))
                            botRail.addLine(to: CGPoint(x: cLoopOutX, y: ch - 1.5))
                            context.stroke(botRail, with: .color(loopColor.opacity(0.70)), lineWidth: 2.0)
                        }

                        var axis = Path()
                        axis.move(to: CGPoint(x: 0, y: cMidY))
                        axis.addLine(to: CGPoint(x: cw, y: cMidY))
                        context.stroke(axis, with: .color(amber.opacity(0.22)), lineWidth: 1)

                        // Mirror horizontally when Reverse is active; flip vertically around zero when Polarity is inverted
                        var wavePath = Path()
                        let lastBinIdx = bins.count - 1
                        let stepX = cw / CGFloat(max(1, lastBinIdx))
                        let halfAmp = ch * 0.42

                        if hasSignedBins {
                            for i in 0..<bins.count {
                                let srcI = layer.reverseEnabled ? (lastBinIdx - i) : i
                                let x = CGFloat(i) * stepX
                                let rawMax = maxBins[srcI]
                                let rawMin = minBins[srcI]
                                let topVal = CGFloat(isInverted ? -rawMin : rawMax)
                                let botVal = CGFloat(isInverted ? -rawMax : rawMin)

                                var yTop = cMidY - topVal * halfAmp
                                var yBot = cMidY - botVal * halfAmp
                                if yBot < yTop { swap(&yTop, &yBot) }
                                if (yBot - yTop) < 1.5 {
                                    let center = (yTop + yBot) * 0.5
                                    yTop = center - 0.75
                                    yBot = center + 0.75
                                }

                                wavePath.move(to: CGPoint(x: x, y: yTop))
                                wavePath.addLine(to: CGPoint(x: x, y: yBot))
                            }
                        } else {
                            for i in 0..<bins.count {
                                let srcI = layer.reverseEnabled ? (lastBinIdx - i) : i
                                let x = CGFloat(i) * stepX
                                let barH = max(1.5, CGFloat(bins[srcI]) * halfAmp)
                                wavePath.move(to: CGPoint(x: x, y: cMidY - barH))
                                wavePath.addLine(to: CGPoint(x: x, y: cMidY + barH))
                            }
                        }

                        context.stroke(
                            wavePath,
                            with: .color(layer.isEnabled ? amber.opacity(0.88) : Color.gray.opacity(0.42)),
                            lineWidth: compact ? 1.5 : 2
                        )

                        let curveResult = ahdCurvePath(
                            startX: cStartX,
                            endX: cEndX,
                            height: ch,
                            totalMs: trimmedMs,
                            attackMs: layer.attackMs,
                            holdMs: displayedHoldMs,
                            decayMs: layer.decayMs,
                            isFullDecay: layer.isFullDecay || layer.loopEnabled
                        )
                        context.stroke(
                            curveResult.path,
                            with: .color(Color.white.opacity(layer.isEnabled ? 0.85 : 0.35)),
                            lineWidth: compact ? 1.5 : 2
                        )

                        if displayedHoldMs > 0.5, let holdPt = curveResult.holdPoint {
                            let dotR: CGFloat = compact ? 2.5 : 3.2
                            let dotRect = CGRect(x: holdPt.x - dotR, y: holdPt.y - dotR, width: dotR * 2, height: dotR * 2)
                            context.fill(Path(ellipseIn: dotRect), with: .color(.white))
                        }

                        if cStartX > 0 {
                            context.fill(
                                Path(CGRect(x: 0, y: 0, width: cStartX, height: ch)),
                                with: .color(Color.black.opacity(0.62))
                            )
                        }
                        if cw - cEndX > 0 {
                            context.fill(
                                Path(CGRect(x: cEndX, y: 0, width: cw - cEndX, height: ch)),
                                with: .color(Color.black.opacity(0.62))
                            )
                        }

                        // Trim START & END vertical markers
                        let startLineX = min(max(cStartX, 1), cw - 1)
                        let endLineX = min(max(cEndX, 1), cw - 1)

                        var startLine = Path()
                        startLine.move(to: CGPoint(x: startLineX, y: 0))
                        startLine.addLine(to: CGPoint(x: startLineX, y: ch))
                        context.stroke(
                            startLine,
                            with: .color(markerColor),
                            lineWidth: activeHandle == .start ? 3 : (compact ? 1.5 : 2)
                        )

                        var endLine = Path()
                        endLine.move(to: CGPoint(x: endLineX, y: 0))
                        endLine.addLine(to: CGPoint(x: endLineX, y: ch))
                        context.stroke(
                            endLine,
                            with: .color(markerColor),
                            lineWidth: activeHandle == .end ? 3 : (compact ? 1.5 : 2)
                        )

                        // LOOP IN & LOOP OUT vertical markers (shown only when Loop is ON)
                        if layer.loopEnabled {
                            let inLineX = min(max(cLoopInX, 1.5), cw - 1.5)
                            let outLineX = min(max(cLoopOutX, 1.5), cw - 1.5)

                            var loopInLine = Path()
                            loopInLine.move(to: CGPoint(x: inLineX, y: 0))
                            loopInLine.addLine(to: CGPoint(x: inLineX, y: ch))
                            context.stroke(
                                loopInLine,
                                with: .color(loopColor),
                                style: StrokeStyle(
                                    lineWidth: activeHandle == .loopStart ? 3.0 : (compact ? 1.5 : 2.0),
                                    dash: [5, 3]
                                )
                            )

                            var loopOutLine = Path()
                            loopOutLine.move(to: CGPoint(x: outLineX, y: 0))
                            loopOutLine.addLine(to: CGPoint(x: outLineX, y: ch))
                            context.stroke(
                                loopOutLine,
                                with: .color(loopColor),
                                style: StrokeStyle(
                                    lineWidth: activeHandle == .loopEnd ? 3.0 : (compact ? 1.5 : 2.0),
                                    dash: [5, 3]
                                )
                            )
                        }
                    }
                    .allowsHitTesting(false)

                    let revTag = layer.reverseEnabled ? " [REV]" : ""
                    let polTag = isInverted ? " [Ø]" : ""
                    let modeTag = layer.loopEnabled ? " [LOOP]" : (!layer.oneShotEnabled ? " [GATE]" : "")
                    let offTag = layer.isEnabled ? "" : " [OFF]"
                    Text("\(layer.sampleName)\(modeTag)\(revTag)\(polTag)\(offTag)")
                        .font(.system(size: compact ? 9 : 11, weight: .medium))
                        .foregroundColor(.white.opacity(layer.isEnabled ? 0.85 : 0.55))
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 5 : 8)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.48))
                        .cornerRadius(4)
                        .position(x: w / 2, y: compact ? 11 : 14)
                        .allowsHitTesting(false)

                    if compact {
                        Text("\(layerIndex + 1)")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(isFlashing ? .black : (isSelectedForEdit ? .black : .white.opacity(0.85)))
                            .frame(width: 18, height: 18)
                            .background(isFlashing ? Color.cyan : (isSelectedForEdit ? amber : Color(red: 0.16, green: 0.17, blue: 0.20)))
                            .cornerRadius(4)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(isSelectedForEdit ? amber : Color.white.opacity(0.18), lineWidth: 1)
                            )
                            .padding(5)
                            .allowsHitTesting(false)
                    } else {
                        trimPill(label: "START", bg: markerColor, fg: .white)
                            .position(x: min(max(startX, 22), w - 22), y: 11)

                        trimPill(label: "END", bg: markerColor, fg: .white)
                            .position(x: min(max(endX, 18), w - 18), y: h - 11)

                        if layer.loopEnabled {
                            trimPill(label: "LOOP IN", bg: loopColor, fg: .black)
                                .position(x: min(max(loopStartX, 28), w - 28), y: 30)

                            trimPill(label: "LOOP OUT", bg: loopColor, fg: .black)
                                .position(x: min(max(loopEndX, 32), w - 32), y: h - 30)
                        }
                    }

                    let decStr = layer.loopEnabled
                        ? "LOOP"
                        : (layer.isFullDecay ? "FULL" : DrumbaMath.formatDurationMs(layer.decayMs))
                    let holdSeg = displayedHoldMs > 0.5 ? " · H: \(DrumbaMath.formatDurationMs(displayedHoldMs))" : ""
                    let offsetSeg = layer.offsetMs >= 0.5 ? " · +\(Int(round(layer.offsetMs)))ms" : ""
                    Text("A: \(Int(layer.attackMs))ms\(holdSeg) · D: \(decStr)\(offsetSeg)")
                        .font(.system(size: compact ? 8 : 9, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.9))
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 5 : 6)
                        .padding(.vertical, compact ? 2 : 3)
                        .background(Color.black.opacity(0.62))
                        .cornerRadius(4)
                        .position(
                            x: compact ? (w - min(w * 0.45, 76)) : min(max(w * 0.5, 110), w - 110),
                            y: h - (compact ? 11 : 14)
                        )
                        .allowsHitTesting(false)

                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named(coordSpaceName))
                                .onChanged { value in
                                    let currentLayer = audio.channels[channelIndex].slots[sIdx].layers[layerIndex]
                                    if activeHandle == nil {
                                        activeHandle = pickHandle(
                                            at: value.startLocation,
                                            width: w,
                                            height: h,
                                            layer: currentLayer
                                        )
                                        onSelectLayer?()
                                        if activeHandle == nil { return }
                                    }

                                    guard let handle = activeHandle else { return }
                                    let rawPct = Double(value.location.x / w)

                                    switch handle {
                                    case .start:
                                        audio.setLayerTrim(start: rawPct, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                                    case .end:
                                        audio.setLayerTrim(end: rawPct, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                                    case .loopStart:
                                        audio.setLayerLoopRegion(start: rawPct, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                                    case .loopEnd:
                                        audio.setLayerLoopRegion(end: rawPct, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                                    }
                                }
                                .onEnded { _ in
                                    activeHandle = nil
                                }
                        )
                }
            }
            .coordinateSpace(name: coordSpaceName)
            .clipped()
            .cornerRadius(6)
            .overlay(
                Group {
                    if compact {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(
                                isFlashing
                                ? Color.cyan
                                : (isSelectedForEdit ? amber.opacity(0.9) : Color.white.opacity(bins.isEmpty ? 0.0 : 0.14)),
                                lineWidth: (isFlashing || isSelectedForEdit) ? 1.5 : 1
                            )
                    }
                }
            )
        }
    }

    private func pickHandle(at loc: CGPoint, width w: CGFloat, height h: CGFloat, layer: ChannelLayer) -> DragHandle? {
        let sx = CGFloat(layer.trimStart) * w
        let ex = CGFloat(layer.trimEnd) * w
        let grabRadius: CGFloat = compact ? 24 : 42

        if layer.loopEnabled {
            let lx = CGFloat(layer.loopStart) * w
            let rx = CGFloat(layer.loopEnd) * w

            // Direct pill hits take top priority in full view so overlapping START/LOOP IN & END/LOOP OUT separate effortlessly
            if !compact {
                let startPill = CGPoint(x: min(max(sx, 22), w - 22), y: 11)
                let endPill = CGPoint(x: min(max(ex, 18), w - 18), y: h - 11)
                let loopInPill = CGPoint(x: min(max(lx, 28), w - 28), y: 30)
                let loopOutPill = CGPoint(x: min(max(rx, 32), w - 32), y: h - 30)

                let pillTargets: [(DragHandle, CGPoint)] = [
                    (.loopStart, loopInPill),
                    (.loopEnd, loopOutPill),
                    (.start, startPill),
                    (.end, endPill)
                ]
                var bestPill: (DragHandle, CGFloat)? = nil
                for (kind, pt) in pillTargets {
                    let dx = abs(loc.x - pt.x)
                    let dy = abs(loc.y - pt.y)
                    if dx <= 34 && dy <= 14 {
                        let d = hypot(dx, dy)
                        if bestPill == nil || d < bestPill!.1 {
                            bestPill = (kind, d)
                        }
                    }
                }
                if let hit = bestPill { return hit.0 }
            }

            // Line proximity fallback; when LOOP IN sits on START (or LOOP OUT on END), prefer LOOP handles in middle zone
            let candidates: [(DragHandle, CGFloat)] = [
                (.loopStart, abs(loc.x - lx)),
                (.loopEnd, abs(loc.x - rx)),
                (.start, abs(loc.x - sx)),
                (.end, abs(loc.x - ex))
            ].filter { $0.1 <= grabRadius }

            guard !candidates.isEmpty else { return nil }

            let sorted = candidates.sorted { a, b in
                if abs(a.1 - b.1) < 12 {
                    if loc.y < 20 && (a.0 == .start || b.0 == .start) { return a.0 == .start }
                    if loc.y > h - 20 && (a.0 == .end || b.0 == .end) { return a.0 == .end }
                    let aIsLoop = (a.0 == .loopStart || a.0 == .loopEnd)
                    let bIsLoop = (b.0 == .loopStart || b.0 == .loopEnd)
                    if aIsLoop != bIsLoop { return aIsLoop }
                    return loc.y < h * 0.5 ? (a.0 == .loopStart || a.0 == .start) : (a.0 == .loopEnd || a.0 == .end)
                }
                return a.1 < b.1
            }
            return sorted.first?.0
        }

        let distStart = abs(loc.x - sx)
        let distEnd = abs(loc.x - ex)
        let nearStart = distStart <= grabRadius
        let nearEnd = distEnd <= grabRadius

        if nearStart && nearEnd {
            if abs(distStart - distEnd) < 16 {
                return loc.y < (h * 0.5) ? .start : .end
            }
            return distStart <= distEnd ? .start : .end
        } else if nearStart {
            return .start
        } else if nearEnd {
            return .end
        }
        return nil
    }

    @ViewBuilder
    private func emptyLayerView(w: CGFloat, h: CGFloat) -> some View {
        let midY = h / 2.0

        if compact {
            Button(action: {
                onSelectLayer?()
                onRequestImport?()
            }) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(red: 0.08, green: 0.09, blue: 0.11))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(
                                    isSelectedForEdit ? amber.opacity(0.7) : Color.white.opacity(0.16),
                                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                                )
                        )

                    Text("\(layerIndex + 1)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(isSelectedForEdit ? .black : .gray)
                        .frame(width: 18, height: 18)
                        .background(isSelectedForEdit ? amber : Color(red: 0.15, green: 0.16, blue: 0.19))
                        .cornerRadius(4)
                        .padding(5)

                    VStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.gray.opacity(0.75))
                        Text("TAP TO LOAD SOUND")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundColor(.gray.opacity(0.72))
                        Text("EMPTY")
                            .font(.system(size: 7, weight: .semibold, design: .monospaced))
                            .foregroundColor(.gray.opacity(0.48))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .buttonStyle(.plain)
        } else {
            ZStack {
                Rectangle()
                    .fill(amber.opacity(0.22))
                    .frame(height: 1)
                    .position(x: w / 2, y: midY)

                Button(action: {
                    onRequestImport?()
                }) {
                    VStack(spacing: 5) {
                        Image(systemName: "plus.circle")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundColor(amber.opacity(0.8))
                        Text("[\(slot.label)] Layer \(layerIndex + 1) empty — Tap to load WAV")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.gray.opacity(0.85))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.45))
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .position(x: w / 2, y: midY)
            }
        }
    }

    private func trimPill(label: String, bg: Color, fg: Color) -> some View {
        Text(label)
            .font(.system(size: 8, weight: .heavy, design: .monospaced))
            .foregroundColor(fg)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(bg)
            .cornerRadius(3)
            .allowsHitTesting(false)
    }

    /// Matches DrumbaDSP.c AHD envelope including smooth extended decay past sample end
    private func ahdCurvePath(
        startX: CGFloat,
        endX: CGFloat,
        height: CGFloat,
        totalMs: Double,
        attackMs: Double,
        holdMs: Double,
        decayMs: Double,
        isFullDecay: Bool
    ) -> (path: Path, holdPoint: CGPoint?) {
        let span = max(1, endX - startX)
        let topY: CGFloat = compact ? 16 : 22
        let botY: CGFloat = height - (compact ? 8 : 10)
        let ampH = max(4, botY - topY)

        let atkFrac = min(1.0, max(0.0, attackMs / totalMs))
        let peakX = startX + CGFloat(atkFrac) * span

        let holdSpanX = min(max(0, endX - peakX), CGFloat(max(0.0, holdMs) / totalMs) * span)
        let holdEndX = peakX + holdSpanX

        var path = Path()
        if atkFrac <= 0.002 {
            path.move(to: CGPoint(x: startX, y: topY))
        } else {
            path.move(to: CGPoint(x: startX, y: botY))
            path.addLine(to: CGPoint(x: peakX, y: topY))
        }

        if holdSpanX > 0.5 {
            path.addLine(to: CGPoint(x: holdEndX, y: topY))
        }

        let holdMarker = holdSpanX > 0.5 ? CGPoint(x: holdEndX, y: topY) : nil

        if isFullDecay {
            path.addLine(to: CGPoint(x: endX, y: topY))
            return (path, holdMarker)
        }

        let holdEndMs = min(totalMs, min(totalMs, max(0.0, attackMs)) + max(0.0, holdMs))
        let availableMs = max(0.0, totalMs - holdEndMs)
        let safeDecayMs = max(5.0, decayMs)
        let visibleDecayMs = min(availableMs, safeDecayMs)
        let visibleSpanX = CGFloat(visibleDecayMs / totalMs) * span
        let decayEndX = min(endX, holdEndX + visibleSpanX)

        if visibleSpanX > 0.5 {
            let steps = 36
            for i in 1...steps {
                let frac = Double(i) / Double(steps)
                let msAfterHold = visibleDecayMs * frac
                let x = holdEndX + visibleSpanX * CGFloat(frac)
                let p = min(max(msAfterHold / safeDecayMs, 0.0), 1.0)
                let env = DrumbaMath.ahdDecayGain(progress: p)
                let y = botY - CGFloat(env) * ampH
                path.addLine(to: CGPoint(x: x, y: y))
            }
        } else {
            path.addLine(to: CGPoint(x: holdEndX, y: botY))
        }

        if decayEndX < endX - 0.5 {
            path.addLine(to: CGPoint(x: decayEndX, y: botY))
            path.addLine(to: CGPoint(x: endX, y: botY))
        }

        return (path, holdMarker)
    }
}

// MARK: - ALL Mode 2x2 Quad-Layer Waveform Grid

struct AllLayersWaveformGridView: View {
    @ObservedObject var audio: AudioEngine
    let channelIndex: Int
    let slot: AuditionSlot
    let editLayerIndex: Int
    let amber: Color
    let onSelectLayer: (Int) -> Void
    let onRequestImport: (Int) -> Void

    var body: some View {
        let flashedLayers = audio.activeLayerFlash[channelIndex] ?? []

        VStack(spacing: 6) {
            HStack(spacing: 6) {
                pane(layerIndex: 0, isFlashing: flashedLayers.contains(0))
                pane(layerIndex: 1, isFlashing: flashedLayers.contains(1))
            }
            HStack(spacing: 6) {
                pane(layerIndex: 2, isFlashing: flashedLayers.contains(2))
                pane(layerIndex: 3, isFlashing: flashedLayers.contains(3))
            }
        }
    }

    private func pane(layerIndex: Int, isFlashing: Bool) -> some View {
        WaveformDisplayView(
            audio: audio,
            channelIndex: channelIndex,
            slot: slot,
            layerIndex: layerIndex,
            amber: amber,
            compact: true,
            isSelectedForEdit: editLayerIndex == layerIndex,
            isFlashing: isFlashing,
            onSelectLayer: { onSelectLayer(layerIndex) },
            onRequestImport: { onRequestImport(layerIndex) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}