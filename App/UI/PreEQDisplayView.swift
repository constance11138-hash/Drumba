import SwiftUI

// MARK: - Per-Layer 3-Band PRE EQ Display with Isolated Spectrum Canvas

struct PreEQDisplayView: View {
    @ObservedObject var audio: AudioEngine
    let channelIndex: Int
    let slot: AuditionSlot
    let layerIndex: Int
    let amber: Color

    private let minFreq = 20.0
    private let maxFreq = 20000.0
    private let minGain = -24.0
    private let maxGain = 12.0

    var body: some View {
        let sIdx = slot.rawValue
        let layer = audio.channels[channelIndex].slots[sIdx].layers[layerIndex]
        let eqActive = layer.isEnabled && layer.eqEnabled
        let lowLabel = (layer.lowShelfHardCut || layer.lowShelfGain <= -23.5)
            ? "CUT"
            : String(format: "%+.1f dB", layer.lowShelfGain)
        let highLabel = (layer.highShelfHardCut || layer.highShelfGain <= -23.5)
            ? "CUT"
            : String(format: "%+.1f dB", layer.highShelfGain)

        let qBinding = Binding<Double>(
            get: { Double(audio.channels[channelIndex].slots[sIdx].layers[layerIndex].peakQ) },
            set: {
                audio.channels[channelIndex].slots[sIdx].layers[layerIndex].peakQ = Float($0)
                if !audio.channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled {
                    audio.channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = true
                }
                audio.updateEQNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
                audio.scheduleAutosave()
            }
        )

        VStack(spacing: 5) {
            HStack(spacing: 6) {
                Button(action: {
                    audio.setEQEnabled(!layer.eqEnabled, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                }) {
                    Text(layer.eqEnabled ? "EQ ON" : "EQ BYP")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(eqActive ? .green : .gray)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(eqActive ? Color.green.opacity(0.16) : Color(red: 0.16, green: 0.17, blue: 0.20))
                        .cornerRadius(4)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(eqActive ? Color.green.opacity(0.75) : Color.white.opacity(0.14), lineWidth: 1)
                        )
                }

                Text("L\(layerIndex + 1)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.gray)

                Spacer()
                eqBadge("LOW: \(Int(layer.lowShelfFreq))Hz | \(lowLabel)")
                eqBadge(String(format: "PEAK: %dHz | %+.1fdB | Q%.1f", Int(layer.peakFreq), layer.peakGain, layer.peakQ))
                eqBadge("HIGH: \(Int(layer.highShelfFreq))Hz | \(highLabel)")
            }

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let h = max(1, geo.size.height)

                ZStack {
                    Color.black.opacity(0.62).cornerRadius(6)

                    // Isolated spectrum canvas: high-frequency FFT updates do not redraw EQ handles or badges
                    LiveSpectrumCanvasView(meters: audio.meters, amber: amber)

                    Canvas { context, size in
                        let cw = max(1, size.width)
                        let ch = max(1, size.height)

                        var grid = Path()
                        let zeroY = yForGain(0.0, height: ch)
                        grid.move(to: CGPoint(x: 0, y: zeroY))
                        grid.addLine(to: CGPoint(x: cw, y: zeroY))
                        for hz in [60.0, 250.0, 1000.0, 4000.0, 12000.0] {
                            let x = xForFreq(hz, width: cw)
                            grid.move(to: CGPoint(x: x, y: 0))
                            grid.addLine(to: CGPoint(x: x, y: ch))
                        }
                        context.stroke(grid, with: .color(Color.white.opacity(0.09)), lineWidth: 1)

                        let curve = eqCurvePath(layer: layer, width: cw, height: ch)
                        context.stroke(
                            curve,
                            with: .color(eqActive ? amber : Color.gray.opacity(0.55)),
                            lineWidth: 2.5
                        )
                    }
                    .allowsHitTesting(false)

                    HStack {
                        Text(eqActive ? "DRAG L / H ALL THE WAY DOWN → HARD CUT" : "BYPASSED — TAP 'EQ ON' OR DRAG A NODE")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(eqActive ? Color.cyan.opacity(0.75) : Color.gray.opacity(0.85))
                        Spacer()
                        HStack(spacing: 4) {
                            Text("Q")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.gray)
                            Slider(value: qBinding, in: 0.3...4.0)
                                .frame(width: 90)
                                .tint(eqActive ? amber : .gray)
                        }
                    }
                    .padding(.horizontal, 8)
                    .position(x: w / 2, y: h - 12)

                    eqNode(
                        label: "L",
                        color: !eqActive ? .gray : ((layer.lowShelfHardCut || layer.lowShelfGain <= -23.5) ? .cyan : amber)
                    )
                    .position(
                        x: xForFreq(Double(layer.lowShelfFreq), width: w),
                        y: yForGain(Double(layer.lowShelfGain), height: h)
                    )
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { value in
                            let newFreq = freqForX(value.location.x, width: w)
                            let newGain = gainForY(value.location.y, height: h)
                            audio.channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfFreq = min(max(newFreq, 30), 600)
                            audio.channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfGain = newGain
                            audio.channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfHardCut = (newGain <= -23.5)
                            if !audio.channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled {
                                audio.channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = true
                            }
                            audio.updateEQNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
                            audio.scheduleAutosave()
                        }
                    )

                    eqNode(label: "P", color: eqActive ? amber : .gray)
                        .position(
                            x: xForFreq(Double(layer.peakFreq), width: w),
                            y: yForGain(Double(layer.peakGain), height: h)
                        )
                        .gesture(
                            DragGesture(minimumDistance: 0).onChanged { value in
                                let newFreq = freqForX(value.location.x, width: w)
                                let newGain = gainForY(value.location.y, height: h)
                                audio.channels[channelIndex].slots[sIdx].layers[layerIndex].peakFreq = min(max(newFreq, 120), 12000)
                                audio.channels[channelIndex].slots[sIdx].layers[layerIndex].peakGain = newGain
                                if !audio.channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled {
                                    audio.channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = true
                                }
                                audio.updateEQNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
                                audio.scheduleAutosave()
                            }
                        )

                    eqNode(
                        label: "H",
                        color: !eqActive ? .gray : ((layer.highShelfHardCut || layer.highShelfGain <= -23.5) ? .cyan : amber)
                    )
                    .position(
                        x: xForFreq(Double(layer.highShelfFreq), width: w),
                        y: yForGain(Double(layer.highShelfGain), height: h)
                    )
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { value in
                            let newFreq = freqForX(value.location.x, width: w)
                            let newGain = gainForY(value.location.y, height: h)
                            audio.channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfFreq = min(max(newFreq, 2000), 18000)
                            audio.channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfGain = newGain
                            audio.channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfHardCut = (newGain <= -23.5)
                            if !audio.channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled {
                                audio.channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = true
                            }
                            audio.updateEQNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
                            audio.scheduleAutosave()
                        }
                    )
                }
                .clipped()
            }
        }
    }

    private func eqBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundColor(.white.opacity(0.85))
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Color(red: 0.16, green: 0.17, blue: 0.20))
            .cornerRadius(4)
    }

    private func eqNode(label: String, color: Color) -> some View {
        ZStack {
            Circle().fill(color).frame(width: 22, height: 22)
            Text(label)
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.black)
        }
        .frame(width: 36, height: 36)
        .contentShape(Circle())
    }

    private func xForFreq(_ freq: Double, width: CGFloat) -> CGFloat {
        let clamped = min(max(freq, minFreq), maxFreq)
        let norm = (log10(clamped) - log10(minFreq)) / (log10(maxFreq) - log10(minFreq))
        return CGFloat(norm) * width
    }

    private func freqForX(_ x: CGFloat, width: CGFloat) -> Float {
        let norm = min(max(Double(x) / max(1.0, Double(width)), 0.0), 1.0)
        return Float(pow(10.0, log10(minFreq) + norm * (log10(maxFreq) - log10(minFreq))))
    }

    private func yForGain(_ gainDb: Double, height: CGFloat) -> CGFloat {
        let clamped = min(max(gainDb, minGain), maxGain)
        let norm = (maxGain - clamped) / (maxGain - minGain)
        return CGFloat(norm) * height
    }

    private func gainForY(_ y: CGFloat, height: CGFloat) -> Float {
        let norm = min(max(Double(y) / max(1.0, Double(height)), 0.0), 1.0)
        return Float(maxGain - norm * (maxGain - minGain))
    }

    private func eqCurvePath(layer: ChannelLayer, width: CGFloat, height: CGFloat) -> Path {
        let lFreq = log10(Double(max(layer.lowShelfFreq, 20)))
        let lGain = Double(layer.lowShelfGain)
        let lCut = layer.lowShelfHardCut || layer.lowShelfGain <= -23.5

        let pFreq = log10(Double(max(layer.peakFreq, 20)))
        let pGain = Double(layer.peakGain)
        let pWidth = max(0.06, 0.35 / Double(max(layer.peakQ, 0.3)))

        let hFreq = log10(Double(max(layer.highShelfFreq, 20)))
        let hGain = Double(layer.highShelfGain)
        let hCut = layer.highShelfHardCut || layer.highShelfGain <= -23.5

        var path = Path()
        let steps = 80
        for i in 0...steps {
            let norm = Double(i) / Double(steps)
            let logF = log10(minFreq) + norm * (log10(maxFreq) - log10(minFreq))

            let lowResp: Double
            if lCut {
                let d = (lFreq - logF) / 0.16
                lowResp = d > 0 ? -24.0 * tanh(d * 1.4) : 0.0
            } else {
                lowResp = lGain * 0.5 * (1.0 - tanh((logF - lFreq) * 4.5))
            }

            let peakResp = pGain * exp(-pow((logF - pFreq) / pWidth, 2.0))

            let highResp: Double
            if hCut {
                let d = (logF - hFreq) / 0.16
                highResp = d > 0 ? -24.0 * tanh(d * 1.4) : 0.0
            } else {
                highResp = hGain * 0.5 * (1.0 + tanh((logF - hFreq) * 4.5))
            }

            let totalDb = lowResp + peakResp + highResp
            let pt = CGPoint(x: CGFloat(norm) * width, y: yForGain(totalDb, height: height))

            if i == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        return path
    }
}