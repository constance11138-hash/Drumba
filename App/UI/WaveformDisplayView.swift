import SwiftUI

// MARK: - Single-Layer Waveform Display (True-Edge Trim Handles & Live AHD Curve)

struct WaveformDisplayView: View {
    private enum TrimHandle {
        case start
        case end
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

    @State private var activeTrimHandle: TrimHandle? = nil

    private let markerColor = Color(red: 0.88, green: 0.30, blue: 0.22)

    private var coordSpaceName: String {
        "waveformSpace-\(channelIndex)-\(slot.rawValue)-\(layerIndex)-\(compact ? "c" : "f")"
    }

    var body: some View {
        let sIdx = slot.rawValue
        let layer = audio.channels[channelIndex].slots[sIdx].layers[layerIndex]
        let bins = layer.waveformBins
        let trimmedMs = layer.trimmedDurationMs
        let displayedHoldMs = layer.effectiveHoldMs
        let displayedDecayMs = min(layer.decayMs, layer.maxDecayMs)

        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let midY = h / 2.0
            let startX = CGFloat(layer.trimStart) * w
            let endX = CGFloat(layer.trimEnd) * w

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
                        let startBin = min(max(Int(layer.trimStart * Double(bins.count)), 0), max(0, bins.count - 1))
                        let endBin = min(max(Int(layer.trimEnd * Double(bins.count)), startBin), max(0, bins.count - 1))

                        var axis = Path()
                        axis.move(to: CGPoint(x: 0, y: cMidY))
                        axis.addLine(to: CGPoint(x: cw, y: cMidY))
                        context.stroke(axis, with: .color(amber.opacity(0.22)), lineWidth: 1)

                        var wavePath = Path()
                        let stepX = cw / CGFloat(max(1, bins.count - 1))
                        for i in 0..<bins.count {
                            let srcI: Int
                            if layer.reverseEnabled && i >= startBin && i <= endBin {
                                srcI = startBin + (endBin - i)
                            } else {
                                srcI = i
                            }
                            let x = CGFloat(i) * stepX
                            let barH = max(1.5, CGFloat(bins[srcI]) * (ch * 0.42))
                            wavePath.move(to: CGPoint(x: x, y: cMidY - barH))
                            wavePath.addLine(to: CGPoint(x: x, y: cMidY + barH))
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
                            isFullDecay: layer.isFullDecay
                        )
                        context.stroke(
                            curveResult.path,
                            with: .color(Color.white.opacity(layer.isEnabled ? 0.85 : 0.35)),
                            lineWidth: compact ? 1.5 : 2
                        )

                        // Subtle Hold node marker so dragging Hold gives instant visual feedback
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

                        let startLineX = min(max(cStartX, 1), cw - 1)
                        let endLineX = min(max(cEndX, 1), cw - 1)

                        var startLine = Path()
                        startLine.move(to: CGPoint(x: startLineX, y: 0))
                        startLine.addLine(to: CGPoint(x: startLineX, y: ch))
                        context.stroke(
                            startLine,
                            with: .color(markerColor),
                            lineWidth: activeTrimHandle == .start ? 3 : (compact ? 1.5 : 2)
                        )

                        var endLine = Path()
                        endLine.move(to: CGPoint(x: endLineX, y: 0))
                        endLine.addLine(to: CGPoint(x: endLineX, y: ch))
                        context.stroke(
                            endLine,
                            with: .color(markerColor),
                            lineWidth: activeTrimHandle == .end ? 3 : (compact ? 1.5 : 2)
                        )
                    }
                    .allowsHitTesting(false)

                    let revTag = layer.reverseEnabled ? " [REV]" : ""
                    let offTag = layer.isEnabled ? "" : " [OFF]"
                    Text("\(layer.sampleName)\(revTag)\(offTag)")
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
                        // Layer number corner badge in ALL 2x2 mode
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
                        trimPill(label: "START")
                            .position(x: min(max(startX, 20), w - 20), y: 10)

                        trimPill(label: "END")
                            .position(x: min(max(endX, 16), w - 16), y: h - 10)
                    }

                    let decStr = layer.isFullDecay ? "FULL" : "\(Int(round(displayedDecayMs)))ms"
                    let holdSeg = displayedHoldMs > 0.5 ? " · H: \(Int(round(displayedHoldMs)))ms" : ""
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
                            x: compact ? (w - min(w * 0.45, 76)) : min(max(startX + 108, 110), w - 110),
                            y: h - (compact ? 11 : 14)
                        )
                        .allowsHitTesting(false)

                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named(coordSpaceName))
                                .onChanged { value in
                                    let currentLayer = audio.channels[channelIndex].slots[sIdx].layers[layerIndex]
                                    if activeTrimHandle == nil {
                                        let grabRadius: CGFloat = compact ? 26 : 44
                                        let sx = CGFloat(currentLayer.trimStart) * w
                                        let ex = CGFloat(currentLayer.trimEnd) * w
                                        let distStart = abs(value.startLocation.x - sx)
                                        let distEnd = abs(value.startLocation.x - ex)
                                        let nearStart = distStart <= grabRadius
                                        let nearEnd = distEnd <= grabRadius

                                        if nearStart && nearEnd {
                                            if abs(distStart - distEnd) < 16 {
                                                activeTrimHandle = value.startLocation.y < (h * 0.5) ? .start : .end
                                            } else {
                                                activeTrimHandle = distStart <= distEnd ? .start : .end
                                            }
                                        } else if nearStart {
                                            activeTrimHandle = .start
                                        } else if nearEnd {
                                            activeTrimHandle = .end
                                        } else {
                                            onSelectLayer?()
                                            return
                                        }
                                        onSelectLayer?()
                                    }

                                    guard let handle = activeTrimHandle else { return }
                                    let rawPct = Double(value.location.x / w)

                                    switch handle {
                                    case .start:
                                        audio.setLayerTrim(start: rawPct, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                                    case .end:
                                        audio.setLayerTrim(end: rawPct, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                                    }
                                }
                                .onEnded { _ in
                                    activeTrimHandle = nil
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

    private func trimPill(label: String) -> some View {
        Text(label)
            .font(.system(size: 8, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(markerColor)
            .cornerRadius(3)
            .allowsHitTesting(false)
    }

    /// Matches DrumbaDSP.c one-shot AHD envelope (Attack -> Hold -> Decay)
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

        let availableSpanX = max(0, endX - holdEndX)
        let rawDecaySpanX = CGFloat(decayMs / totalMs) * span
        let decaySpanX = min(availableSpanX, rawDecaySpanX)
        let decayEndX = holdEndX + decaySpanX

        if decaySpanX > 0.5 {
            let steps = 32
            for i in 1...steps {
                let t = Double(i) / Double(steps)
                let x = holdEndX + decaySpanX * CGFloat(t)
                let env = DrumbaMath.ahdDecayGain(progress: t)
                let y = botY - CGFloat(env) * ampH
                path.addLine(to: CGPoint(x: x, y: y))
            }
        } else {
            path.addLine(to: CGPoint(x: holdEndX, y: botY))
        }

        if decayEndX < endX {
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