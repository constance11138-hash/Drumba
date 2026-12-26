import SwiftUI

// MARK: - Waveform Display with True-Edge Trim Handles & Sample-Capped AR Curve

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

    @State private var activeTrimHandle: TrimHandle? = nil

    private let markerColor = Color(red: 0.88, green: 0.30, blue: 0.22)

    var body: some View {
        let sIdx = slot.rawValue
        let layer = audio.channels[channelIndex].slots[sIdx].layers[layerIndex]
        let bins = layer.waveformBins
        let trimmedMs = layer.trimmedDurationMs
        let displayedReleaseMs = min(layer.releaseMs, layer.maxReleaseMs)

        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let midY = h / 2.0
            let startX = CGFloat(layer.trimStart) * w
            let endX = CGFloat(layer.trimEnd) * w

            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.55).cornerRadius(6)

                if bins.isEmpty {
                    Rectangle()
                        .fill(amber.opacity(0.22))
                        .frame(height: 1)
                        .position(x: w / 2, y: midY)

                    Text("[\(slot.label)] Layer \(layerIndex + 1) empty (BYPASSED) — tap Options → Load WAV")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.gray.opacity(0.75))
                        .position(x: w / 2, y: midY)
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
                            let barH = max(2, CGFloat(bins[srcI]) * (ch * 0.43))
                            wavePath.move(to: CGPoint(x: x, y: cMidY - barH))
                            wavePath.addLine(to: CGPoint(x: x, y: cMidY + barH))
                        }
                        context.stroke(
                            wavePath,
                            with: .color(layer.isEnabled ? amber.opacity(0.88) : Color.gray.opacity(0.45)),
                            lineWidth: 2
                        )

                        let curve = arCurvePath(
                            startX: cStartX,
                            endX: cEndX,
                            height: ch,
                            totalMs: trimmedMs,
                            attackMs: layer.attackMs,
                            releaseMs: layer.releaseMs,
                            isFullRelease: layer.isFullRelease
                        )
                        context.stroke(
                            curve,
                            with: .color(Color.white.opacity(layer.isEnabled ? 0.85 : 0.35)),
                            lineWidth: 2
                        )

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

                        // True-edge vertical trim lines (flush at 0% and 100%)
                        let startLineX = min(max(cStartX, 1), cw - 1)
                        let endLineX = min(max(cEndX, 1), cw - 1)

                        var startLine = Path()
                        startLine.move(to: CGPoint(x: startLineX, y: 0))
                        startLine.addLine(to: CGPoint(x: startLineX, y: ch))
                        context.stroke(
                            startLine,
                            with: .color(markerColor),
                            lineWidth: activeTrimHandle == .start ? 3 : 2
                        )

                        var endLine = Path()
                        endLine.move(to: CGPoint(x: endLineX, y: 0))
                        endLine.addLine(to: CGPoint(x: endLineX, y: ch))
                        context.stroke(
                            endLine,
                            with: .color(markerColor),
                            lineWidth: activeTrimHandle == .end ? 3 : 2
                        )
                    }
                    .allowsHitTesting(false)

                    let revTag = layer.reverseEnabled ? "  [REV]" : ""
                    let offTag = layer.isEnabled ? "" : "  [OFF]"
                    Text("\(layer.sampleName)\(revTag)\(offTag)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white.opacity(layer.isEnabled ? 0.85 : 0.55))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.45))
                        .cornerRadius(4)
                        .position(x: w / 2, y: 14)
                        .allowsHitTesting(false)

                    trimPill(label: "START")
                        .position(x: min(max(startX, 20), w - 20), y: 10)

                    trimPill(label: "END")
                        .position(x: min(max(endX, 16), w - 16), y: h - 10)

                    let relStr = layer.isFullRelease ? "FULL" : "\(Int(round(displayedReleaseMs)))ms"
                    Text("A: \(Int(layer.attackMs))ms  ·  R: \(relStr)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.9))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.6))
                        .cornerRadius(4)
                        .position(x: min(max(startX + 75, 76), w - 76), y: h - 14)
                        .allowsHitTesting(false)

                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named("waveformSpace"))
                                .onChanged { value in
                                    let currentLayer = audio.channels[channelIndex].slots[sIdx].layers[layerIndex]
                                    if activeTrimHandle == nil {
                                        let grabRadius: CGFloat = 44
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
                                            return
                                        }
                                    }

                                    guard let handle = activeTrimHandle else { return }
                                    let rawPct = Double(value.location.x / w)

                                    switch handle {
                                    case .start:
                                        let pct = min(max(rawPct, 0.0), currentLayer.trimEnd - 0.03)
                                        audio.channels[channelIndex].slots[sIdx].layers[layerIndex].trimStart = pct
                                    case .end:
                                        let pct = max(min(rawPct, 1.0), currentLayer.trimStart + 0.03)
                                        audio.channels[channelIndex].slots[sIdx].layers[layerIndex].trimEnd = pct
                                    }

                                    audio.scheduleLayerBufferRebuild(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                                    audio.scheduleAutosave()
                                }
                                .onEnded { _ in
                                    activeTrimHandle = nil
                                }
                        )
                }
            }
            .coordinateSpace(name: "waveformSpace")
            .clipped()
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

    /// Matches AudioEngine.renderBuffer's one-shot AR envelope (release rolls back directly from END)
    private func arCurvePath(
        startX: CGFloat,
        endX: CGFloat,
        height: CGFloat,
        totalMs: Double,
        attackMs: Double,
        releaseMs: Double,
        isFullRelease: Bool
    ) -> Path {
        let span = max(1, endX - startX)
        let topY: CGFloat = 22
        let botY: CGFloat = height - 10
        let ampH = botY - topY

        let atkFrac = min(1.0, max(0.0, attackMs / totalMs))
        let peakX = startX + CGFloat(atkFrac) * span

        var path = Path()
        if atkFrac <= 0.002 {
            path.move(to: CGPoint(x: startX, y: topY))
        } else {
            path.move(to: CGPoint(x: startX, y: botY))
            path.addLine(to: CGPoint(x: peakX, y: topY))
        }

        if isFullRelease {
            path.addLine(to: CGPoint(x: endX, y: topY))
            return path
        }

        let availableSpanX = max(0, endX - peakX)
        let rawRelSpanX = CGFloat(releaseMs / totalMs) * span
        let relSpanX = min(availableSpanX, rawRelSpanX)
        let relEndX = peakX + relSpanX

        if relSpanX > 0.5 {
            let steps = 28
            for i in 1...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let x = peakX + relSpanX * t
                let env = pow(max(0.0, 1.0 - Double(t)), 2.2)
                let y = botY - CGFloat(env) * ampH
                path.addLine(to: CGPoint(x: x, y: y))
            }
        } else {
            path.addLine(to: CGPoint(x: peakX, y: botY))
        }

        if relEndX < endX {
            path.addLine(to: CGPoint(x: relEndX, y: botY))
            path.addLine(to: CGPoint(x: endX, y: botY))
        }

        return path
    }
}