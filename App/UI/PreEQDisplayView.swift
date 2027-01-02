import SwiftUI

// MARK: - Isolated 60 FPS FFT Spectrum Layer (Prevents Curve & Control Redraws)

private struct PreEQSpectrumLayer: View {
    @ObservedObject var meters: MeterStore
    let accentColor: Color
    let isFrozen: Bool

    var body: some View {
        Canvas { context, size in
            let bars = meters.spectrumBars
            let count = bars.count
            guard count > 0 else { return }
            let gap: CGFloat = 2.0
            let barW = max(1.5, (size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            let fillOpacity: Double = isFrozen ? 0.22 : 0.16

            for i in 0..<count {
                let v = CGFloat(min(max(bars[i], 0.0), 1.0))
                guard v > 0.004 else { continue }
                let h = v * size.height * 0.92
                let x = CGFloat(i) * (barW + gap)
                let topY = size.height - h
                let rect = CGRect(x: x, y: topY, width: barW, height: h)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 1.5),
                    with: .color(accentColor.opacity(fillOpacity))
                )
                if isFrozen {
                    let capRect = CGRect(x: x, y: topY, width: barW, height: 1.6)
                    context.fill(
                        Path(roundedRect: capRect, cornerRadius: 0.8),
                        with: .color(accentColor.opacity(0.75))
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - RBJ Biquad Magnitude Response Helper (Matches DrumbaDSP.c 1:1)

private struct EQBiquadPreview {
    var b0: Double = 1
    var b1: Double = 0
    var b2: Double = 0
    var a1: Double = 0
    var a2: Double = 0
    var active: Bool = false

    func magnitudeDb(at freq: Double, sampleRate: Double) -> Double {
        guard active else { return 0.0 }
        let w = 2.0 * Double.pi * freq / sampleRate
        let c1 = cos(w)
        let s1 = sin(w)
        let c2 = cos(2.0 * w)
        let s2 = sin(2.0 * w)

        let numRe = b0 + b1 * c1 + b2 * c2
        let numIm = -b1 * s1 - b2 * s2
        let denRe = 1.0 + a1 * c1 + a2 * c2
        let denIm = -a1 * s1 - a2 * s2

        let magSq = (numRe * numRe + numIm * numIm) / max(1e-18, denRe * denRe + denIm * denIm)
        return 10.0 * log10(max(magSq, 1e-12))
    }

    static func lowBand(sr: Double, freq: Double, gainDb: Double, qVal: Double, hardCut: Bool) -> EQBiquadPreview {
        let f = min(max(freq, 20.0), sr * 0.45)
        let w0 = 2.0 * Double.pi * f / sr
        let cosw = cos(w0)
        let sinw = sin(w0)

        if hardCut {
            let alpha = sinw / (2.0 * 0.7071067811865476)
            let a0 = 1.0 + alpha
            return EQBiquadPreview(
                b0: ((1.0 + cosw) * 0.5) / a0,
                b1: (-(1.0 + cosw)) / a0,
                b2: ((1.0 + cosw) * 0.5) / a0,
                a1: (-2.0 * cosw) / a0,
                a2: (1.0 - alpha) / a0,
                active: true
            )
        }

        if abs(gainDb) < 0.05 { return EQBiquadPreview() }
        let A = pow(10.0, gainDb / 40.0)
        let q = min(max(qVal, Double(DrumbaConstants.minShelfQ)), Double(DrumbaConstants.maxShelfQ))
        let alpha = sinw / (2.0 * q)
        let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha

        let b0 = A * ((A + 1.0) - (A - 1.0) * cosw + twoSqrtAAlpha)
        let b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cosw)
        let b2 = A * ((A + 1.0) - (A - 1.0) * cosw - twoSqrtAAlpha)
        let a0 = (A + 1.0) + (A - 1.0) * cosw + twoSqrtAAlpha
        let a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cosw)
        let a2 = (A + 1.0) + (A - 1.0) * cosw - twoSqrtAAlpha
        return EQBiquadPreview(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0, active: true)
    }

    static func peakBand(sr: Double, freq: Double, gainDb: Double, qVal: Double) -> EQBiquadPreview {
        if abs(gainDb) < 0.05 { return EQBiquadPreview() }
        let f = min(max(freq, 20.0), sr * 0.45)
        let q = min(max(qVal, 0.3), 4.0)
        let A = pow(10.0, gainDb / 40.0)
        let w0 = 2.0 * Double.pi * f / sr
        let cosw = cos(w0)
        let sinw = sin(w0)
        let alpha = sinw / (2.0 * q)

        let b0 = 1.0 + alpha * A
        let b1 = -2.0 * cosw
        let b2 = 1.0 - alpha * A
        let a0 = 1.0 + alpha / A
        let a1 = -2.0 * cosw
        let a2 = 1.0 - alpha / A
        return EQBiquadPreview(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0, active: true)
    }

    static func highBand(sr: Double, freq: Double, gainDb: Double, qVal: Double, hardCut: Bool) -> EQBiquadPreview {
        let f = min(max(freq, 40.0), sr * 0.45)
        let w0 = 2.0 * Double.pi * f / sr
        let cosw = cos(w0)
        let sinw = sin(w0)

        if hardCut {
            let alpha = sinw / (2.0 * 0.7071067811865476)
            let a0 = 1.0 + alpha
            return EQBiquadPreview(
                b0: ((1.0 - cosw) * 0.5) / a0,
                b1: (1.0 - cosw) / a0,
                b2: ((1.0 - cosw) * 0.5) / a0,
                a1: (-2.0 * cosw) / a0,
                a2: (1.0 - alpha) / a0,
                active: true
            )
        }

        if abs(gainDb) < 0.05 { return EQBiquadPreview() }
        let A = pow(10.0, gainDb / 40.0)
        let q = min(max(qVal, Double(DrumbaConstants.minShelfQ)), Double(DrumbaConstants.maxShelfQ))
        let alpha = sinw / (2.0 * q)
        let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha

        let b0 = A * ((A + 1.0) + (A - 1.0) * cosw + twoSqrtAAlpha)
        let b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cosw)
        let b2 = A * ((A + 1.0) + (A - 1.0) * cosw - twoSqrtAAlpha)
        let a0 = (A + 1.0) - (A - 1.0) * cosw + twoSqrtAAlpha
        let a1 = 2.0 * ((A - 1.0) - (A + 1.0) * cosw)
        let a2 = (A + 1.0) - (A - 1.0) * cosw - twoSqrtAAlpha
        return EQBiquadPreview(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0, active: true)
    }
}

// MARK: - 3-Band Pre-FX EQ View (Supports Both L1–L4 Amber & ALL Cyan Sum Bus)

struct PreEQDisplayView: View {
    @ObservedObject var engine: AudioEngine
    let channelIndex: Int
    let slot: AuditionSlot
    let layerIndex: Int
    let isAllMode: Bool

    @State private var draggingBand: EQBandTarget? = nil
    @State private var graphTouchStarted = false
    @State private var dragGrabOffset: CGSize = .zero
    @State private var lastGraphTapTime: TimeInterval = 0
    @State private var lastGraphTapLocation: CGPoint = .zero
    @State private var graphDoubleTapConsumed = false
    @State private var graphMaxDragDistance: CGFloat = 0
    @State private var lastChipTapBand: EQBandTarget? = nil
    @State private var lastChipTapTime: TimeInterval = 0

    private let minFreq: Double = 20.0
    private let maxFreq: Double = 20_000.0
    private let minGainDb: Double = -24.0
    private let maxGainDb: Double = 12.0
    private let nodeHitRadius: CGFloat = 34.0

    private static let freqTicks: [(Double, String)] = [
        (20, "20Hz"), (50, "50Hz"), (100, "100Hz"), (200, "200Hz"),
        (500, "500Hz"), (1000, "1kHz"), (2000, "2kHz"), (5000, "5kHz"),
        (10000, "10kHz"), (20000, "20kHz")
    ]
    private static let dbTicks: [Double] = [12, 6, 0, -6, -12, -24]

    private var theme: DrumbaThemePalette { DrumbaTheme.current }
    private var accentColor: Color { isAllMode ? theme.allAccent : theme.layerAccent }

    private struct EQSnapshot {
        var enabled: Bool
        var lowFreq: Float
        var lowGain: Float
        var lowQ: Float
        var lowHardCut: Bool
        var peakFreq: Float
        var peakGain: Float
        var peakQ: Float
        var highFreq: Float
        var highGain: Float
        var highQ: Float
        var highHardCut: Bool
        var lastTouched: EQBandTarget
    }

    private var currentEQ: EQSnapshot {
        guard channelIndex >= 0, channelIndex < engine.channels.count else {
            return EQSnapshot(
                enabled: false, lowFreq: 80, lowGain: 0, lowQ: DrumbaConstants.defaultShelfQ, lowHardCut: false,
                peakFreq: 1200, peakGain: 0, peakQ: 1.2,
                highFreq: 8500, highGain: 0, highQ: DrumbaConstants.defaultShelfQ, highHardCut: false,
                lastTouched: .peak
            )
        }
        let ch = engine.channels[channelIndex]
        if isAllMode {
            return EQSnapshot(
                enabled: ch.allEqEnabled,
                lowFreq: ch.allLowShelfFreq,
                lowGain: ch.allLowShelfGain,
                lowQ: ch.allLowShelfQ,
                lowHardCut: ch.allLowShelfHardCut,
                peakFreq: ch.allPeakFreq,
                peakGain: ch.allPeakGain,
                peakQ: ch.allPeakQ,
                highFreq: ch.allHighShelfFreq,
                highGain: ch.allHighShelfGain,
                highQ: ch.allHighShelfQ,
                highHardCut: ch.allHighShelfHardCut,
                lastTouched: ch.allLastTouchedEQBand
            )
        } else {
            let safeL = min(max(layerIndex, 0), AudioEngine.layerCount - 1)
            let l = ch.slots[slot.rawValue].layers[safeL]
            return EQSnapshot(
                enabled: l.eqEnabled,
                lowFreq: l.lowShelfFreq,
                lowGain: l.lowShelfGain,
                lowQ: l.lowShelfQ,
                lowHardCut: l.lowShelfHardCut,
                peakFreq: l.peakFreq,
                peakGain: l.peakGain,
                peakQ: l.peakQ,
                highFreq: l.highShelfFreq,
                highGain: l.highShelfGain,
                highQ: l.highShelfQ,
                highHardCut: l.highShelfHardCut,
                lastTouched: l.lastTouchedEQBand
            )
        }
    }

    // MARK: - Coordinate Mapping

    private func xForFreq(_ freq: Double, width: CGFloat) -> CGFloat {
        let clamped = min(max(freq, minFreq), maxFreq)
        let norm = log10(clamped / minFreq) / log10(maxFreq / minFreq)
        return CGFloat(norm) * width
    }

    private func freqForX(_ x: CGFloat, width: CGFloat) -> Double {
        let norm = min(max(Double(x / max(width, 1.0)), 0.0), 1.0)
        return minFreq * pow(maxFreq / minFreq, norm)
    }

    private func yForDb(_ db: Double, height: CGFloat) -> CGFloat {
        let clamped = min(max(db, minGainDb), maxGainDb)
        let norm = (maxGainDb - clamped) / (maxGainDb - minGainDb)
        return CGFloat(norm) * height
    }

    private func dbForY(_ y: CGFloat, height: CGFloat) -> Double {
        let norm = min(max(Double(y / max(height, 1.0)), 0.0), 1.0)
        return maxGainDb - norm * (maxGainDb - minGainDb)
    }

    private func formatFreq(_ hz: Float) -> String {
        if hz >= 1000.0 {
            return String(format: "%.1fkHz", hz / 1000.0)
        }
        return "\(Int(round(hz)))Hz"
    }

    private func formatGain(_ db: Float, hardCut: Bool = false) -> String {
        if hardCut { return "CUT" }
        if abs(db) < 0.05 { return "0.0dB" }
        return String(format: "%+.1fdB", db)
    }

    // MARK: - Engine Dispatch Helpers

    private func setEnabled(_ enabled: Bool) {
        if isAllMode {
            engine.setChannelAllEQEnabled(enabled, channelIndex: channelIndex)
        } else {
            engine.setEQEnabled(enabled, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        }
    }

    private func setLastTouched(_ band: EQBandTarget) {
        if isAllMode {
            engine.setChannelAllLastTouchedEQBand(band, channelIndex: channelIndex)
        } else {
            engine.setLayerLastTouchedEQBand(band, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        }
    }

    private func updateLow(freq: Float, gain: Float, q: Float? = nil) {
        if isAllMode {
            engine.setChannelAllLowEQ(freq: freq, gain: gain, q: q, channelIndex: channelIndex)
        } else {
            engine.setLayerLowEQ(freq: freq, gain: gain, q: q, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        }
    }

    private func updatePeak(freq: Float? = nil, gain: Float? = nil, q: Float? = nil) {
        if isAllMode {
            engine.setChannelAllPeakEQ(freq: freq, gain: gain, q: q, channelIndex: channelIndex)
        } else {
            engine.setLayerPeakEQ(freq: freq, gain: gain, q: q, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        }
    }

    private func updateHigh(freq: Float, gain: Float, q: Float? = nil) {
        if isAllMode {
            engine.setChannelAllHighEQ(freq: freq, gain: gain, q: q, channelIndex: channelIndex)
        } else {
            engine.setLayerHighEQ(freq: freq, gain: gain, q: q, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        }
    }

    private func resetBand(_ band: EQBandTarget) {
        setLastTouched(band)
        switch band {
        case .lowShelf:
            updateLow(freq: 80.0, gain: 0.0, q: DrumbaConstants.defaultShelfQ)
        case .peak:
            updatePeak(freq: 1200.0, gain: 0.0, q: 1.2)
        case .highShelf:
            updateHigh(freq: 8500.0, gain: 0.0, q: DrumbaConstants.defaultShelfQ)
        }
    }

    private func flattenEQ() {
        updateLow(freq: 80.0, gain: 0.0, q: DrumbaConstants.defaultShelfQ)
        updatePeak(freq: 1200.0, gain: 0.0, q: 1.2)
        updateHigh(freq: 8500.0, gain: 0.0, q: DrumbaConstants.defaultShelfQ)
    }

    private func handleBandChipTap(_ band: EQBandTarget) {
        let now = Date().timeIntervalSinceReferenceDate
        if lastChipTapBand == band && (now - lastChipTapTime) <= 0.34 {
            lastChipTapBand = nil
            lastChipTapTime = 0
            resetBand(band)
        } else {
            lastChipTapBand = band
            lastChipTapTime = now
            setLastTouched(band)
        }
    }

    // MARK: - Body

    var body: some View {
        let eq = currentEQ
        let sr = max(8000.0, drumba_dsp_sample_rate(engine.dspHandle))
        let lowBiquad = EQBiquadPreview.lowBand(sr: sr, freq: Double(eq.lowFreq), gainDb: Double(eq.lowGain), qVal: Double(eq.lowQ), hardCut: eq.lowHardCut)
        let peakBiquad = EQBiquadPreview.peakBand(sr: sr, freq: Double(eq.peakFreq), gainDb: Double(eq.peakGain), qVal: Double(eq.peakQ))
        let highBiquad = EQBiquadPreview.highBand(sr: sr, freq: Double(eq.highFreq), gainDb: Double(eq.highGain), qVal: Double(eq.highQ), hardCut: eq.highHardCut)

        VStack(spacing: 6) {
            // Signal-Flow Header Row
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text(isAllMode ? "PRE-FX EQ // ALL → TRACK FX" : "PRE-FX EQ // L\(layerIndex + 1) → TRACK FX")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .tracking(0.5)
                            .foregroundColor(theme.textPrimary)

                        if isAllMode {
                            WireframeGlobeIcon(size: 12, color: accentColor, isSpinning: true)
                        }
                    }

                    Text(isAllMode ? "EQs ALL LAYERS" : "EQs LAYER \(layerIndex + 1)")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(accentColor.opacity(0.88))
                }

                Spacer()

                Button {
                    setEnabled(!eq.enabled)
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(eq.enabled ? accentColor : theme.textMuted)
                            .frame(width: 7, height: 7)
                        Text(eq.enabled ? "ACTIVE" : "BYPASS")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundColor(eq.enabled ? theme.textPrimary : theme.textMuted)
                    }
                    .padding(.horizontal, 12)
                    .frame(minWidth: 82, minHeight: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(eq.enabled ? accentColor.opacity(0.18) : Color.white.opacity(0.06))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(eq.enabled ? accentColor.opacity(0.65) : theme.panelBorder, lineWidth: 1.1)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    flattenEQ()
                } label: {
                    Text("FLAT")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(theme.textPrimary.opacity(0.86))
                        .padding(.horizontal, 12)
                        .frame(minWidth: 62, minHeight: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white.opacity(0.06))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(theme.panelBorder, lineWidth: 1.1)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)

            // Interactive Frequency Response Graph + Live / Frozen FFT Spectrum (Direct Node Touch Only)
            GeometryReader { geo in
                let padL: CGFloat = 34
                let padR: CGFloat = 10
                let padT: CGFloat = 8
                let padB: CGFloat = 18
                let plotW = max(1, geo.size.width - padL - padR)
                let plotH = max(1, geo.size.height - padT - padB)

                let lowPt = CGPoint(
                    x: padL + xForFreq(Double(eq.lowFreq), width: plotW),
                    y: padT + yForDb(eq.lowHardCut ? minGainDb : Double(eq.lowGain), height: plotH)
                )
                let midPt = CGPoint(
                    x: padL + xForFreq(Double(eq.peakFreq), width: plotW),
                    y: padT + yForDb(Double(eq.peakGain), height: plotH)
                )
                let highPt = CGPoint(
                    x: padL + xForFreq(Double(eq.highFreq), width: plotW),
                    y: padT + yForDb(eq.highHardCut ? minGainDb : Double(eq.highGain), height: plotH)
                )

                ZStack {
                    PreEQSpectrumLayer(
                        meters: engine.meters,
                        accentColor: accentColor,
                        isFrozen: engine.freezeEQSpectrum
                    )
                    .frame(width: plotW, height: plotH)
                    .position(x: padL + plotW * 0.5, y: padT + plotH * 0.5)

                    Canvas { context, _ in
                        for db in Self.dbTicks {
                            let y = padT + yForDb(db, height: plotH)
                            var line = Path()
                            line.move(to: CGPoint(x: padL, y: y))
                            line.addLine(to: CGPoint(x: padL + plotW, y: y))
                            let isZero = (db == 0)
                            context.stroke(
                                line,
                                with: .color(Color.white.opacity(isZero ? 0.22 : 0.06)),
                                lineWidth: isZero ? 1.2 : 1.0
                            )
                        }

                        for tick in Self.freqTicks {
                            let x = padL + xForFreq(tick.0, width: plotW)
                            var line = Path()
                            line.move(to: CGPoint(x: x, y: padT))
                            line.addLine(to: CGPoint(x: x, y: padT + plotH))
                            context.stroke(line, with: .color(Color.white.opacity(0.05)), lineWidth: 1)
                        }

                        let samples = 96
                        let zeroY = padT + yForDb(0.0, height: plotH)
                        var curve = Path()
                        for i in 0...samples {
                            let t = Double(i) / Double(samples)
                            let f = minFreq * pow(maxFreq / minFreq, t)
                            let totalDb: Double = eq.enabled
                                ? (lowBiquad.magnitudeDb(at: f, sampleRate: sr)
                                    + peakBiquad.magnitudeDb(at: f, sampleRate: sr)
                                    + highBiquad.magnitudeDb(at: f, sampleRate: sr))
                                : 0.0
                            let x = padL + CGFloat(t) * plotW
                            let y = padT + yForDb(totalDb, height: plotH)
                            if i == 0 {
                                curve.move(to: CGPoint(x: x, y: y))
                            } else {
                                curve.addLine(to: CGPoint(x: x, y: y))
                            }
                        }

                        var fill = curve
                        fill.addLine(to: CGPoint(x: padL + plotW, y: zeroY))
                        fill.addLine(to: CGPoint(x: padL, y: zeroY))
                        fill.closeSubpath()

                        let curveColor = eq.enabled ? accentColor : theme.textMuted
                        context.fill(fill, with: .color(curveColor.opacity(eq.enabled ? 0.16 : 0.05)))
                        context.stroke(
                            curve,
                            with: .color(curveColor.opacity(eq.enabled ? 0.32 : 0.08)),
                            style: StrokeStyle(lineWidth: 5.0, lineCap: .round, lineJoin: .round)
                        )
                        context.stroke(
                            curve,
                            with: .color(curveColor),
                            style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round)
                        )

                        let nodes: [(CGPoint, EQBandTarget, Bool)] = [
                            (lowPt, .lowShelf, eq.lowHardCut),
                            (midPt, .peak, false),
                            (highPt, .highShelf, eq.highHardCut)
                        ]
                        for (pt, band, isCut) in nodes {
                            let isActive = (eq.lastTouched == band)
                            let isDragging = (draggingBand == band)
                            let nodeTint = eq.enabled ? (isCut ? theme.muteRed : accentColor) : theme.textMuted

                            if isActive || isDragging {
                                let haloR: CGFloat = isDragging ? 15.0 : 13.0
                                context.stroke(
                                    Path(ellipseIn: CGRect(x: pt.x - haloR, y: pt.y - haloR, width: haloR * 2, height: haloR * 2)),
                                    with: .color(nodeTint.opacity(isDragging ? 1.0 : 0.85)),
                                    lineWidth: isDragging ? 2.0 : 1.5
                                )
                            }

                            let glowR: CGFloat = isActive ? 9.5 : 8.0
                            let coreR: CGFloat = isActive ? 5.5 : 4.6
                            context.fill(
                                Path(ellipseIn: CGRect(x: pt.x - glowR, y: pt.y - glowR, width: glowR * 2, height: glowR * 2)),
                                with: .color(nodeTint.opacity(0.24))
                            )
                            context.fill(
                                Path(ellipseIn: CGRect(x: pt.x - coreR, y: pt.y - coreR, width: coreR * 2, height: coreR * 2)),
                                with: .color(nodeTint)
                            )
                        }
                    }

                    ForEach(Self.dbTicks, id: \.self) { db in
                        let y = padT + yForDb(db, height: plotH)
                        Text(db > 0 ? "+\(Int(db))" : "\(Int(db))")
                            .font(.system(size: 8, weight: .medium, design: .monospaced))
                            .foregroundColor(db == 0 ? theme.textSecondary : theme.textMuted)
                            .position(x: 16, y: y)
                    }

                    ForEach(Self.freqTicks, id: \.0) { tick in
                        let x = padL + xForFreq(tick.0, width: plotW)
                        let clampedX = min(max(x, padL + 14), padL + plotW - 14)
                        Text(tick.1)
                            .font(.system(size: 8, weight: .medium, design: .monospaced))
                            .foregroundColor(theme.textMuted)
                            .position(x: clampedX, y: padT + plotH + 10)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let loc = drag.location
                            let now = Date().timeIntervalSinceReferenceDate

                            if !graphTouchStarted {
                                graphTouchStarted = true
                                graphMaxDragDistance = 0
                                graphDoubleTapConsumed = false
                                draggingBand = nil
                                dragGrabOffset = .zero

                                let startLoc = drag.startLocation
                                let candidates: [(band: EQBandTarget, point: CGPoint, dist: CGFloat)] = [
                                    (.lowShelf, lowPt, hypot(startLoc.x - lowPt.x, startLoc.y - lowPt.y)),
                                    (.peak, midPt, hypot(startLoc.x - midPt.x, startLoc.y - midPt.y)),
                                    (.highShelf, highPt, hypot(startLoc.x - highPt.x, startLoc.y - highPt.y))
                                ]

                                // Require a direct hit within nodeHitRadius — ignore touches on empty graph space
                                guard let hit = candidates
                                    .filter({ $0.dist <= nodeHitRadius })
                                    .min(by: { $0.dist < $1.dist })
                                else {
                                    return
                                }

                                let dt = now - lastGraphTapTime
                                let tapDist = hypot(startLoc.x - lastGraphTapLocation.x, startLoc.y - lastGraphTapLocation.y)
                                if dt <= 0.34 && tapDist <= 38 {
                                    graphDoubleTapConsumed = true
                                    lastGraphTapTime = 0
                                    resetBand(hit.band)
                                    return
                                }

                                draggingBand = hit.band
                                dragGrabOffset = CGSize(
                                    width: hit.point.x - startLoc.x,
                                    height: hit.point.y - startLoc.y
                                )
                                setLastTouched(hit.band)
                                return
                            }

                            guard let activeBand = draggingBand, !graphDoubleTapConsumed else { return }

                            let travel = hypot(drag.translation.width, drag.translation.height)
                            if travel > graphMaxDragDistance { graphMaxDragDistance = travel }
                            guard graphMaxDragDistance >= 2.5 else { return }

                            let targetX = loc.x + dragGrabOffset.width
                            let targetY = loc.y + dragGrabOffset.height
                            let f = Float(freqForX(targetX - padL, width: plotW))
                            let g = Float(dbForY(targetY - padT, height: plotH))

                            switch activeBand {
                            case .lowShelf:
                                updateLow(freq: f, gain: g)
                            case .peak:
                                updatePeak(freq: f, gain: g)
                            case .highShelf:
                                updateHigh(freq: f, gain: g)
                            }
                        }
                        .onEnded { drag in
                            if draggingBand != nil && !graphDoubleTapConsumed && graphMaxDragDistance < 10 {
                                lastGraphTapTime = Date().timeIntervalSinceReferenceDate
                                lastGraphTapLocation = drag.location
                            } else {
                                lastGraphTapTime = 0
                            }
                            draggingBand = nil
                            graphTouchStarted = false
                            graphDoubleTapConsumed = false
                            graphMaxDragDistance = 0
                            dragGrabOffset = .zero
                        }
                )
            }
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.wellFill)
            )
            .padding(.horizontal, 8)

            // Bottom Strip: Flush-Left Band Chips + CUT | 500Hz–1kHz Aligned Sleek Q Badge | Matched Q Slider | Right FREEZE Toggle
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let plotW = max(1, w - 60)
                let x500 = 42 + 0.4660 * plotW
                let x1000 = 42 + 0.5663 * plotW

                let badgeW: CGFloat = 104
                let rightReserve: CGFloat = 86
                let minLeftNeeded: CGFloat = min(max(w * 0.40, 360), 430)
                let idealBadgeStart = (x500 + x1000 - badgeW) * 0.5
                let maxBadgeStart = max(minLeftNeeded + 12, w - rightReserve - 128 - badgeW)
                let badgeStartX = min(max(idealBadgeStart, minLeftNeeded + 12), maxBadgeStart)
                let sliderStartX = badgeStartX + badgeW + 12

                // Keep exact 220pt match with PAN below on 11"/13" iPads while leaving clean room for Q readout + FREEZE
                let maxSliderForFreeze = max(108, w - sliderStartX - 6 - 38 - 8 - 72)
                let sliderW = min(220, max(108, min(w - sliderStartX - rightReserve, maxSliderForFreeze)))

                HStack(spacing: 0) {
                    // Left Cluster: LOW / MID / HIGH / CUT (unchanged 32pt height, flush with ALL below)
                    HStack(spacing: 6) {
                        bandChip(
                            title: eq.lowHardCut ? "LOW CUT" : "LOW",
                            detail: "\(formatFreq(eq.lowFreq)) \(formatGain(eq.lowGain, hardCut: eq.lowHardCut))",
                            isSelected: eq.lastTouched == .lowShelf,
                            isCut: eq.lowHardCut,
                            onTap: { handleBandChipTap(.lowShelf) }
                        )

                        bandChip(
                            title: "MID",
                            detail: "\(formatFreq(eq.peakFreq)) \(formatGain(eq.peakGain))",
                            isSelected: eq.lastTouched == .peak,
                            isCut: false,
                            onTap: { handleBandChipTap(.peak) }
                        )

                        bandChip(
                            title: eq.highHardCut ? "HI CUT" : "HIGH",
                            detail: "\(formatFreq(eq.highFreq)) \(formatGain(eq.highGain, hardCut: eq.highHardCut))",
                            isSelected: eq.lastTouched == .highShelf,
                            isCut: eq.highHardCut,
                            onTap: { handleBandChipTap(.highShelf) }
                        )

                        dedicatedCutButton(eq: eq)
                    }
                    .frame(width: badgeStartX, alignment: .leading)

                    // Column-Aligned Sleek Q Badge (104pt width = exact match to PRE-EQ button below)
                    qBandBadge(eq: eq)
                        .frame(width: badgeW, height: 32)

                    Color.clear.frame(width: 12, height: 1)

                    // Column-Aligned Q Slider (exact match to PAN slider track below)
                    qSliderControl(eq: eq)
                        .frame(width: sliderW, height: 32)

                    Color.clear.frame(width: 6, height: 1)

                    qReadoutButton(eq: eq)
                        .frame(width: 38, height: 32, alignment: .trailing)

                    Spacer(minLength: 8)

                    freezeSpectrumButton
                }
                .frame(width: w, height: 32, alignment: .leading)
            }
            .frame(height: 32)
            .padding(.bottom, 2)
        }
    }

    // MARK: - Subviews

    private var freezeSpectrumButton: some View {
        let isFrozen = engine.freezeEQSpectrum
        return Button {
            engine.toggleFreezeEQSpectrum()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "snowflake")
                    .font(.system(size: 9.5, weight: .bold))
                Text("FREEZE")
                    .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                    .lineLimit(1)
            }
            .foregroundColor(isFrozen ? .black : theme.textPrimary.opacity(0.84))
            .frame(width: 72, height: 32)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isFrozen ? accentColor : Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isFrozen ? accentColor : theme.panelBorder, lineWidth: isFrozen ? 1.3 : 1.0)
            )
        }
        .buttonStyle(.plain)
    }

    private func bandChip(
        title: String,
        detail: String,
        isSelected: Bool,
        isCut: Bool,
        onTap: @escaping () -> Void
    ) -> some View {
        Button(action: onTap) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(isCut ? theme.muteRed : (isSelected ? accentColor : theme.textSecondary))
                Text(detail)
                    .font(.system(size: 9.0, weight: .semibold, design: .monospaced))
                    .foregroundColor(isSelected ? theme.textPrimary : theme.textMuted)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.82)
            .padding(.horizontal, 9)
            .frame(minHeight: 32)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? accentColor.opacity(0.14) : Color.white.opacity(0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isSelected ? accentColor.opacity(0.68) : theme.panelBorder, lineWidth: isSelected ? 1.2 : 1.0)
            )
        }
        .buttonStyle(.plain)
    }

    private func dedicatedCutButton(eq: EQSnapshot) -> some View {
        let isLow = (eq.lastTouched == .lowShelf)
        let isHigh = (eq.lastTouched == .highShelf)
        let isAvailable = isLow || isHigh
        let isCutActive = isLow ? eq.lowHardCut : (isHigh ? eq.highHardCut : false)
        let label = isLow ? "LOW CUT" : (isHigh ? "HIGH CUT" : "CUT")

        return Button {
            guard isAvailable else { return }
            if isLow {
                let willCut = !eq.lowHardCut
                updateLow(freq: eq.lowFreq, gain: willCut ? -24.0 : 0.0, q: eq.lowQ)
            } else if isHigh {
                let willCut = !eq.highHardCut
                updateHigh(freq: eq.highFreq, gain: willCut ? -24.0 : 0.0, q: eq.highQ)
            }
        } label: {
            Text(label)
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundColor(
                    !isAvailable
                        ? theme.textMuted.opacity(0.6)
                        : (isCutActive ? .white : theme.textPrimary.opacity(0.88))
                )
                .padding(.horizontal, 9)
                .frame(minWidth: 76, minHeight: 32)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(
                            !isAvailable
                                ? Color.white.opacity(0.03)
                                : (isCutActive ? theme.muteRed : Color.white.opacity(0.08))
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(
                            !isAvailable
                                ? theme.panelBorder.opacity(0.5)
                                : (isCutActive ? theme.muteRed : theme.muteRed.opacity(0.45)),
                            lineWidth: isCutActive ? 1.3 : 1.0
                        )
                )
        }
        .buttonStyle(.plain)
        .disabled(!isAvailable)
        .opacity(isAvailable ? 1.0 : 0.45)
    }

    private func qParams(for eq: EQSnapshot) -> (isCutDisabled: Bool, label: String, value: Double, range: ClosedRange<Double>, defaultQ: Float) {
        switch eq.lastTouched {
        case .lowShelf:
            return (
                eq.lowHardCut,
                eq.lowHardCut ? "LOW CUT" : "LOW Q",
                Double(eq.lowQ),
                Double(DrumbaConstants.minShelfQ)...Double(DrumbaConstants.maxShelfQ),
                DrumbaConstants.defaultShelfQ
            )
        case .peak:
            return (
                false,
                "MID Q",
                Double(eq.peakQ),
                0.30...4.00,
                1.20
            )
        case .highShelf:
            return (
                eq.highHardCut,
                eq.highHardCut ? "HI CUT" : "HIGH Q",
                Double(eq.highQ),
                Double(DrumbaConstants.minShelfQ)...Double(DrumbaConstants.maxShelfQ),
                DrumbaConstants.defaultShelfQ
            )
        }
    }

    private func qBandBadge(eq: EQSnapshot) -> some View {
        let p = qParams(for: eq)
        return Text(p.label)
            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
            .tracking(0.6)
            .foregroundColor(p.isCutDisabled ? theme.textMuted : accentColor)
            .frame(maxWidth: .infinity)
            .frame(height: 22)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(p.isCutDisabled ? Color.white.opacity(0.05) : accentColor.opacity(0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(p.isCutDisabled ? theme.panelBorder : accentColor.opacity(0.62), lineWidth: 1.0)
            )
    }

    private func qSliderControl(eq: EQSnapshot) -> some View {
        let p = qParams(for: eq)
        return DrumbaAccentSlider(
            value: p.isCutDisabled ? 0.71 : p.value,
            range: p.range,
            accentColor: accentColor,
            isDisabled: p.isCutDisabled,
            trackHeight: 5.0,
            thumbSize: 16.0,
            controlHeight: 28.0,
            onChange: { newVal in
                let qf = Float(newVal)
                switch eq.lastTouched {
                case .lowShelf:
                    updateLow(freq: eq.lowFreq, gain: eq.lowGain, q: qf)
                case .peak:
                    updatePeak(q: qf)
                case .highShelf:
                    updateHigh(freq: eq.highFreq, gain: eq.highGain, q: qf)
                }
            },
            onDoubleTapReset: {
                switch eq.lastTouched {
                case .lowShelf:
                    updateLow(freq: eq.lowFreq, gain: eq.lowGain, q: p.defaultQ)
                case .peak:
                    updatePeak(q: p.defaultQ)
                case .highShelf:
                    updateHigh(freq: eq.highFreq, gain: eq.highGain, q: p.defaultQ)
                }
            }
        )
    }

    private func qReadoutButton(eq: EQSnapshot) -> some View {
        let p = qParams(for: eq)
        return Button {
            guard !p.isCutDisabled else { return }
            switch eq.lastTouched {
            case .lowShelf:
                updateLow(freq: eq.lowFreq, gain: eq.lowGain, q: p.defaultQ)
            case .peak:
                updatePeak(q: p.defaultQ)
            case .highShelf:
                updateHigh(freq: eq.highFreq, gain: eq.highGain, q: p.defaultQ)
            }
        } label: {
            Text(p.isCutDisabled ? "FIXED" : String(format: "%.2f", p.value))
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundColor(p.isCutDisabled ? theme.textMuted : accentColor)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .buttonStyle(.plain)
        .disabled(p.isCutDisabled)
    }
}