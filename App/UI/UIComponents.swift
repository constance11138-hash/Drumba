import SwiftUI
import UIKit

struct ImportTarget {
    let channelIndex: Int
    let slot: AuditionSlot
    let layerIndex: Int
}

// MARK: - Isolated High-Frequency Meter & Spectrum Views (Canvas-Backed)

struct ChannelLEDMeterView: View {
    @ObservedObject var meters: MeterStore
    let amber: Color
    private let segmentCount = 24

    var body: some View {
        let litSteps = Int(round(meters.level * Float(segmentCount)))
        Canvas { context, size in
            let spacing: CGFloat = 3
            let totalSpacing = spacing * CGFloat(segmentCount - 1)
            let segH = max(2, (size.height - totalSpacing) / CGFloat(segmentCount))
            let segW = size.width

            for step in 0..<segmentCount {
                let rowFromTop = (segmentCount - 1) - step
                let y = CGFloat(rowFromTop) * (segH + spacing)
                let rect = CGRect(x: 0, y: y, width: segW, height: segH)
                let fillColor: Color
                if step < litSteps {
                    fillColor = step > 20 ? .red : (step > 16 ? .cyan : amber)
                } else {
                    fillColor = Color.white.opacity(0.08)
                }
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(fillColor))
            }
        }
        .allowsHitTesting(false)
    }
}

struct LiveSpectrumCanvasView: View {
    @ObservedObject var meters: MeterStore
    let amber: Color

    var body: some View {
        let bars = meters.spectrumBars
        Canvas { context, size in
            let count = bars.count
            guard count > 0 else { return }
            let spacing: CGFloat = 2
            let insetX: CGFloat = 2
            let usableW = max(1, size.width - insetX * 2)
            let barW = max(1, (usableW - spacing * CGFloat(count - 1)) / CGFloat(count))
            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [Color.cyan.opacity(0.45), amber.opacity(0.65)]),
                startPoint: CGPoint(x: 0, y: size.height),
                endPoint: CGPoint(x: 0, y: 0)
            )

            for i in 0..<count {
                let val = CGFloat(bars[i])
                let barH = max(2, val * (size.height * 0.92))
                let x = insetX + CGFloat(i) * (barW + spacing)
                let y = size.height - barH
                let rect = CGRect(x: x, y: y, width: barW, height: barH)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: shading)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Lightweight Canvas Mini Waveform Preview

struct MiniWaveformView: View {
    let bins: [Float]
    let color: Color
    var binStep: Int = 2

    var body: some View {
        Canvas { context, size in
            let w = max(1, size.width)
            let h = max(1, size.height)
            let midY = h * 0.5

            var centerLine = Path()
            centerLine.move(to: CGPoint(x: 0, y: midY))
            centerLine.addLine(to: CGPoint(x: w, y: midY))
            context.stroke(centerLine, with: .color(color.opacity(0.28)), lineWidth: 1)

            guard !bins.isEmpty else { return }
            let step = max(1, binStep)
            let count = (bins.count + step - 1) / step
            let stepX = w / CGFloat(max(1, count - 1))

            var wavePath = Path()
            var drawIdx = 0
            var srcIdx = 0
            while srcIdx < bins.count {
                let x = CGFloat(drawIdx) * stepX
                let barH = max(1.5, CGFloat(bins[srcIdx]) * (h * 0.45))
                wavePath.move(to: CGPoint(x: x, y: midY - barH))
                wavePath.addLine(to: CGPoint(x: x, y: midY + barH))
                drawIdx += 1
                srcIdx += step
            }
            context.stroke(wavePath, with: .color(color), lineWidth: 1.5)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Vertical Fader (CH SUM // L1-4 with 0 dB Unity Tick & Reliable Double-Tap Reset)

struct VerticalFaderView: View {
    @Binding var value: Double
    var unityPosition: Double = Double(AudioEngine.unityFaderPosition)
    let amber: Color

    @State private var lastTapTime: TimeInterval = 0
    @State private var lastTapLocation: CGPoint = .zero
    @State private var isGestureStarted = false
    @State private var gestureConsumedByDoubleTap = false
    @State private var maxDragDistance: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let h = max(1, geo.size.height)
            let clampedVal = min(max(value, 0.0), 1.0)
            let thumbY = CGFloat(1.0 - clampedVal) * h
            let unityY = CGFloat(1.0 - min(max(unityPosition, 0.0), 1.0)) * h

            ZStack {
                Capsule()
                    .fill(Color.black.opacity(0.75))
                    .frame(width: 6, height: h)

                Rectangle()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 18, height: 1)
                    .position(x: geo.size.width / 2, y: unityY)

                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: 0.25, green: 0.26, blue: 0.30))
                    .overlay(Rectangle().fill(amber).frame(height: 2))
                    .frame(width: 28, height: 18)
                    .position(x: geo.size.width / 2, y: min(max(thumbY, 9), h - 9))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let now = Date().timeIntervalSinceReferenceDate
                        if !isGestureStarted {
                            isGestureStarted = true
                            maxDragDistance = 0
                            let dt = now - lastTapTime
                            let dist = hypot(drag.startLocation.x - lastTapLocation.x, drag.startLocation.y - lastTapLocation.y)
                            if dt <= 0.34 && dist <= 32 {
                                gestureConsumedByDoubleTap = true
                                lastTapTime = 0
                                value = unityPosition
                                return
                            } else {
                                gestureConsumedByDoubleTap = false
                            }
                        }

                        guard !gestureConsumedByDoubleTap else { return }
                        let travel = hypot(drag.translation.width, drag.translation.height)
                        if travel > maxDragDistance { maxDragDistance = travel }
                        let pct = 1.0 - min(max(Double(drag.location.y / h), 0.0), 1.0)
                        value = pct
                    }
                    .onEnded { drag in
                        if !gestureConsumedByDoubleTap && maxDragDistance < 10 {
                            lastTapTime = Date().timeIntervalSinceReferenceDate
                            lastTapLocation = drag.location
                        } else {
                            lastTapTime = 0
                        }
                        isGestureStarted = false
                        gestureConsumedByDoubleTap = false
                        maxDragDistance = 0
                    }
            )
        }
    }
}

// MARK: - Zero-Latency Multi-Touch Press & Release Overlay (Supports Gate & Gated Loop)

struct TouchDownOverlay: UIViewRepresentable {
    let onTouchDown: () -> Void
    var onTouchUp: (() -> Void)? = nil

    func makeUIView(context: Context) -> TouchDownUIView {
        let view = TouchDownUIView()
        view.onTouchDown = onTouchDown
        view.onTouchUp = onTouchUp
        return view
    }

    func updateUIView(_ uiView: TouchDownUIView, context: Context) {
        uiView.onTouchDown = onTouchDown
        uiView.onTouchUp = onTouchUp
    }

    final class TouchDownUIView: UIView {
        var onTouchDown: (() -> Void)?
        var onTouchUp: (() -> Void)?
        private var activeTouches: Set<UITouch> = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .clear
            isMultipleTouchEnabled = true
            isExclusiveTouch = false
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesBegan(touches, with: event)
            activeTouches.formUnion(touches)
            onTouchDown?()
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesEnded(touches, with: event)
            activeTouches.subtract(touches)
            if activeTouches.isEmpty {
                onTouchUp?()
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            super.touchesCancelled(touches, with: event)
            activeTouches.subtract(touches)
            if activeTouches.isEmpty {
                onTouchUp?()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil && !activeTouches.isEmpty {
                activeTouches.removeAll()
                onTouchUp?()
            }
        }
    }
}

// MARK: - Save / Load Kit Sheet

struct SaveKitSheet: View {
    @ObservedObject var audio: AudioEngine
    let amber: Color
    @Environment(\.dismiss) private var dismiss
    @State private var kitNameInput: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("SAVE & MANAGE KITS")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundColor(amber)
                Spacer()
                Button("Done") { dismiss() }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(amber)
                    .cornerRadius(6)
            }

            HStack(spacing: 10) {
                TextField("Kit Name", text: $kitNameInput)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(red: 0.14, green: 0.15, blue: 0.18))
                    .foregroundColor(.white)
                    .cornerRadius(6)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.15), lineWidth: 1))

                Button("Save Kit") {
                    audio.saveKit(named: kitNameInput)
                }
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.black)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(amber)
                .cornerRadius(6)
                .disabled(kitNameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Text("Saves all 16 channels across MAIN / A / B / C slots, layers, and exact bypass states. Imported WAVs are copied into Drumba's sandbox automatically.")
                .font(.system(size: 11))
                .foregroundColor(.gray)

            Divider().background(Color.white.opacity(0.15))

            Text("SAVED KITS (\(audio.savedKitNames.count))")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(.gray)

            if audio.savedKitNames.isEmpty {
                Text("No saved kits yet. Your active session still autosaves automatically.")
                    .font(.system(size: 12))
                    .foregroundColor(.gray.opacity(0.8))
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(audio.savedKitNames, id: \.self) { name in
                            HStack {
                                Text(name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(audio.currentKitName == name ? amber : .white)
                                Spacer()
                                Button("Load") {
                                    audio.loadKit(named: name)
                                    kitNameInput = name
                                    dismiss()
                                }
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Color(red: 0.20, green: 0.22, blue: 0.26))
                                .cornerRadius(5)

                                Button(role: .destructive) {
                                    audio.deleteKit(named: name)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundColor(.red.opacity(0.85))
                                        .padding(6)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color(red: 0.13, green: 0.14, blue: 0.16))
                            .cornerRadius(7)
                        }
                    }
                }
            }

            Spacer(minLength: 0)

            HStack {
                Button(role: .destructive) {
                    audio.resetToInitKit()
                    kitNameInput = audio.currentKitName
                } label: {
                    Text("Reset to Default Init Kit")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.red.opacity(0.9))
                }
                Spacer()
                Button("Save Session Now") {
                    audio.saveSessionNow()
                }
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.cyan)
            }
        }
        .padding(20)
        .background(Color(red: 0.08, green: 0.09, blue: 0.11))
        .preferredColorScheme(.dark)
        .onAppear {
            kitNameInput = audio.currentKitName
        }
    }
}

// MARK: - Velocity Zones Sheet

struct VelocityZonesSheet: View {
    @ObservedObject var audio: AudioEngine
    let channelIndex: Int
    let slot: AuditionSlot
    let amber: Color
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let sIdx = slot.rawValue
        let ch = audio.channels[channelIndex]
        let slotData = ch.slots[sIdx]

        let autoSplitBinding = Binding<Bool>(
            get: { audio.channels[channelIndex].slots[sIdx].autoSplitVelocity },
            set: { audio.setAutoSplitVelocity($0, channelIndex: channelIndex, slot: slot) }
        )
        let velVolBinding = Binding<Bool>(
            get: { audio.channels[channelIndex].slots[sIdx].velocityToVolume },
            set: { audio.setVelocityToVolume($0, channelIndex: channelIndex, slot: slot) }
        )
        let testVelBinding = Binding<Double>(
            get: { Double(audio.channels[channelIndex].slots[sIdx].testVelocity) },
            set: { audio.setTestVelocity(Int(round($0)), channelIndex: channelIndex, slot: slot) }
        )

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("VELOCITY ZONES · CH \(channelIndex + 1) \(ch.name) [\(slot.label)]")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundColor(amber)
                Spacer()
                Button("Done") { dismiss() }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(amber)
                    .cornerRadius(6)
            }

            HStack(spacing: 20) {
                Toggle("Auto-Split Loaded Layers", isOn: autoSplitBinding)
                    .toggleStyle(SwitchToggleStyle(tint: amber))
                Toggle("Velocity → Volume", isOn: velVolBinding)
                    .toggleStyle(SwitchToggleStyle(tint: amber))
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.white)

            Divider().background(Color.white.opacity(0.15))

            VStack(spacing: 10) {
                ForEach(0..<AudioEngine.layerCount, id: \.self) { lIdx in
                    let layer = slotData.layers[lIdx]
                    let isActive = layer.isEnabled && layer.renderedBuffer != nil
                    let isFlashing = audio.activeLayerFlash[channelIndex]?.contains(lIdx) ?? false

                    let minBinding = Binding<Int>(
                        get: { audio.channels[channelIndex].slots[sIdx].layers[lIdx].velocityMin },
                        set: { audio.setLayerVelocityRange(min: $0, channelIndex: channelIndex, slot: slot, layerIndex: lIdx) }
                    )
                    let maxBinding = Binding<Int>(
                        get: { audio.channels[channelIndex].slots[sIdx].layers[lIdx].velocityMax },
                        set: { audio.setLayerVelocityRange(max: $0, channelIndex: channelIndex, slot: slot, layerIndex: lIdx) }
                    )

                    HStack(spacing: 12) {
                        Text("L\(lIdx + 1)")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(isFlashing ? .black : (isActive ? amber : .gray))
                            .frame(width: 34, height: 28)
                            .background(isFlashing ? Color.cyan : Color.black.opacity(0.45))
                            .cornerRadius(5)

                        Text(layer.sampleName)
                            .font(.system(size: 12))
                            .foregroundColor(isActive ? .white : .gray)
                            .lineLimit(1)
                            .frame(width: 150, alignment: .leading)

                        Spacer()

                        if slotData.autoSplitVelocity {
                            Text("Auto")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.cyan)
                        } else {
                            Stepper("Min \(layer.velocityMin)", value: minBinding, in: 1...127)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.white)
                                .fixedSize()
                            Stepper("Max \(layer.velocityMax)", value: maxBinding, in: 1...127)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.white)
                                .fixedSize()
                        }
                    }
                    .padding(8)
                    .background(Color(red: 0.13, green: 0.14, blue: 0.16))
                    .cornerRadius(7)
                    .opacity(isActive ? 1.0 : 0.5)
                }
            }

            Divider().background(Color.white.opacity(0.15))

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("TEST HIT VELOCITY: \(slotData.testVelocity) / 127")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.cyan)
                    Spacer()
                    ForEach([32, 64, 96, 127], id: \.self) { vel in
                        Button("Hit \(vel)") {
                            audio.setLayerPlayMode(.velocity, for: channelIndex, slot: slot)
                            audio.setTestVelocity(vel, channelIndex: channelIndex, slot: slot, triggerPreview: true)
                        }
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(red: 0.18, green: 0.22, blue: 0.26))
                        .cornerRadius(5)
                    }
                }
                Slider(value: testVelBinding, in: 1...127, step: 1)
                    .tint(.cyan)
            }

            Spacer(minLength: 0)
        }
        .padding(20)
        .background(Color(red: 0.08, green: 0.09, blue: 0.11))
        .preferredColorScheme(.dark)
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}