import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var audio = AudioEngine()

    // UI states ready to wire into Block 4/5 engine features
    @State private var selectedAudition = "MAIN"
    @State private var envelopeLocked = false
    @State private var timestretchEnabled = false
    @State private var oneShotEnabled = true
    @State private var soloEnabled = false
    @State private var channelVolume: Double = 0.75
    @State private var channelPan: Double = 0.0
    @State private var showFileImporter = false

    private let panelDark = Color(red: 0.09, green: 0.10, blue: 0.12)
    private let cardDark = Color(red: 0.13, green: 0.14, blue: 0.16)
    private let borderDark = Color(red: 0.22, green: 0.23, blue: 0.26)
    private let amber = Color(red: 0.96, green: 0.65, blue: 0.20)

    private var chIdx: Int {
        min(max(audio.selectedChannelId, 0), max(0, audio.channels.count - 1))
    }

    private var activeLayerIdx: Int {
        guard !audio.channels.isEmpty else { return 0 }
        return max(0, audio.channels[chIdx].activeLayerIndex)
    }

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.07, blue: 0.08).ignoresSafeArea()

            VStack(spacing: 0) {
                topHeaderBar
                Rectangle().fill(Color.black.opacity(0.8)).frame(height: 1)

                HStack(spacing: 10) {
                    leftSidebar
                        .frame(width: 176)

                    centerPanel
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    rightChannelStrip
                        .frame(width: 108)
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 10)
            }
        }
        .preferredColorScheme(.dark)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.audio]
        ) { result in
            switch result {
            case .success(let url):
                let accessing = url.startAccessingSecurityScopedResource()
                defer {
                    if accessing { url.stopAccessingSecurityScopedResource() }
                }
                audio.loadWavFile(at: url, toChannel: chIdx, layer: activeLayerIdx)
            case .failure(let error):
                audio.lastError = "Import error: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Top Header Bar

    private var topHeaderBar: some View {
        HStack(spacing: 12) {
            Button(action: { audio.isPlaying.toggle() }) {
                Image(systemName: audio.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(amber)
                    .frame(width: 38, height: 34)
                    .background(Color(red: 0.16, green: 0.14, blue: 0.11))
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(amber.opacity(0.7), lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 1) {
                Text("BPM")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.gray)
                Text(String(format: "%.1f", audio.bpm))
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
            }

            Menu {
                Button("SONG KIT") {}
                Button("EMPTY KIT") {}
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("KIT:")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(.gray)
                        Text("SONG KIT")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10))
                        .foregroundColor(.gray)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(cardDark)
                .cornerRadius(6)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark, lineWidth: 1))
            }

            HStack(spacing: 4) {
                Button(action: {}) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 12))
                        .foregroundColor(.gray)
                        .frame(width: 30, height: 30)
                        .background(cardDark)
                        .cornerRadius(6)
                }
                Button(action: {}) {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 12))
                        .foregroundColor(.gray)
                        .frame(width: 30, height: 30)
                        .background(cardDark)
                        .cornerRadius(6)
                }
            }

            Spacer()

            HStack(spacing: 2) {
                headerTab("Edit", isActive: true)
                headerTab("FX", isActive: false)
                headerTab("Mixer", isActive: false)
                headerTab("Sounds", isActive: false)
            }
            .padding(3)
            .background(cardDark)
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderDark, lineWidth: 1))

            Spacer()

            VStack(spacing: 0) {
                Text("MIDI")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.white)
                Text("CH_10")
                    .font(.system(size: 8, design: .monospaced))
                    .foregroundColor(.gray)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(cardDark)
            .cornerRadius(6)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark, lineWidth: 1))

            Image(systemName: "questionmark.circle")
                .foregroundColor(.gray)
                .frame(width: 30, height: 30)
                .background(cardDark)
                .cornerRadius(6)

            Image(systemName: "wrench.and.screwdriver")
                .foregroundColor(.gray)
                .frame(width: 30, height: 30)
                .background(cardDark)
                .cornerRadius(6)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(panelDark)
    }

    private func headerTab(_ title: String, isActive: Bool) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(isActive ? amber : .gray)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(isActive ? Color(red: 0.22, green: 0.16, blue: 0.09) : Color.clear)
            .cornerRadius(6)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isActive ? amber.opacity(0.8) : Color.clear, lineWidth: 1)
            )
    }

    // MARK: - Left Sidebar (Audition + Bank 1/2 + 8 Lanes + Solo/Mute)

    private var leftSidebar: some View {
        VStack(spacing: 6) {
            // Raised Audition Box with bigger MAIN / A / B / C buttons
            VStack(spacing: 5) {
                Text("AUDITION")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.gray)
                    .tracking(0.8)

                HStack(spacing: 4) {
                    ForEach(["MAIN", "A", "B", "C"], id: \.self) { slot in
                        let isSelected = selectedAudition == slot
                        Button(action: { selectedAudition = slot }) {
                            Text(slot)
                                .font(.system(size: slot == "MAIN" ? 10 : 12, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .foregroundColor(isSelected ? .black : .white.opacity(0.85))
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .background(isSelected ? amber : Color(red: 0.17, green: 0.18, blue: 0.21))
                                .cornerRadius(5)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(isSelected ? amber : borderDark, lineWidth: 1)
                                )
                        }
                    }
                }
            }
            .padding(6)
            .background(panelDark)
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderDark, lineWidth: 1))

            // BANK 1 / BANK 2 Changer directly above lanes
            HStack(spacing: 4) {
                bankButton(title: "BANK 1", bank: 0)
                bankButton(title: "BANK 2", bank: 1)
            }

            // 8 Visible Drum Lanes for selected bank
            VStack(spacing: 4) {
                ForEach((audio.selectedBank * 8)..<(audio.selectedBank * 8 + 8), id: \.self) { idx in
                    if idx < audio.channels.count {
                        laneRow(idx: idx)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            // Bottom Solo / Mute button
            Button(action: { soloEnabled.toggle() }) {
                Text("SOLO // CH_MUTE")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(soloEnabled ? .black : .white.opacity(0.85))
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .background(soloEnabled ? amber : panelDark)
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(soloEnabled ? amber : borderDark, lineWidth: 1)
                    )
            }
        }
    }

    private func bankButton(title: String, bank: Int) -> some View {
        let isSelected = audio.selectedBank == bank
        return Button(action: {
            audio.selectedBank = bank
            let base = bank * 8
            if audio.selectedChannelId < base || audio.selectedChannelId >= base + 8 {
                audio.selectedChannelId = base
            }
        }) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(isSelected ? amber : .gray)
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(isSelected ? Color(red: 0.20, green: 0.15, blue: 0.09) : panelDark)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isSelected ? amber : borderDark, lineWidth: 1)
                )
        }
    }

    private func laneRow(idx: Int) -> some View {
        let ch = audio.channels[idx]
        let isSelected = audio.selectedChannelId == idx
        let isTriggered = audio.activePads.contains(idx)

        return Button(action: {
            audio.selectedChannelId = idx
            audio.triggerChannel(idx)
        }) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(ch.name)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text("CH \(idx + 1)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.gray)
                }
                Spacer()
                Capsule()
                    .fill(isTriggered ? amber : Color(hex: ch.colorHex).opacity(isSelected ? 0.9 : 0.35))
                    .frame(width: 4, height: 22)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                isTriggered
                ? amber.opacity(0.28)
                : (isSelected ? Color(red: 0.18, green: 0.15, blue: 0.11) : panelDark)
            )
            .cornerRadius(6)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isSelected ? amber : borderDark, lineWidth: isSelected ? 1.5 : 1)
            )
        }
    }

    // MARK: - Center Panel

    private var centerPanel: some View {
        VStack(spacing: 8) {
            // Action Row: Copy, Save, Bounce, TRACK FX
            HStack(spacing: 8) {
                actionButton("Copy") {}
                actionButton("Save") {}
                actionButton("Bounce") {}

                Spacer()

                if let err = audio.lastError {
                    Text(err)
                        .font(.system(size: 10))
                        .foregroundColor(.red)
                        .lineLimit(1)
                }

                Button(action: {}) {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 12))
                        Text("TRACK FX")
                            .font(.system(size: 12, weight: .bold))
                    }
                    .foregroundColor(amber)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Color(red: 0.20, green: 0.15, blue: 0.09))
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(amber.opacity(0.85), lineWidth: 1))
                }
            }
            .padding(.horizontal, 4)

            // Main Display + Layer & Mode Strip
            VStack(spacing: 8) {
                if audio.centerViewMode == .preEQ {
                    PreEQDisplayView(audio: audio, channelIndex: chIdx, layerIndex: activeLayerIdx, amber: amber)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    WaveformDisplayView(
                        audio: audio,
                        channelIndex: chIdx,
                        layerIndex: activeLayerIdx,
                        amber: amber,
                        onLoadSampleTap: { showFileImporter = true }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                modeAndLayersStrip
            }
            .padding(10)
            .background(panelDark)
            .cornerRadius(10)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))

            // Lower Dual-Column Strip: Envelope (A/R only) + Sample
            HStack(spacing: 10) {
                envelopeCard
                sampleCard
            }
            .frame(height: 175)
        }
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
                .padding(.horizontal, 16)
                .frame(height: 34)
                .background(cardDark)
                .cornerRadius(7)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
        }
    }

    private var modeAndLayersStrip: some View {
        HStack(alignment: .top, spacing: 10) {
            // ALL | 1 | 2 | 3 | 4 with LAYERS banner underneath
            VStack(spacing: 3) {
                HStack(spacing: 4) {
                    layerButton(label: "ALL", index: -1)
                    ForEach(0..<4, id: \.self) { idx in
                        layerButton(label: "\(idx + 1)", index: idx)
                    }
                }
                Text("LAYERS")
                    .font(.system(size: 8, weight: .bold))
                    .tracking(1.2)
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                    .background(amber)
                    .cornerRadius(3)
            }
            .frame(width: 215)

            Rectangle().fill(borderDark).frame(width: 1, height: 32)

            modeToggle("Timestretch", isActive: timestretchEnabled) {
                timestretchEnabled.toggle()
            }

            modeToggle("One-Shot", isActive: oneShotEnabled) {
                oneShotEnabled.toggle()
            }

            modeToggle("PRE EQ", isActive: audio.centerViewMode == .preEQ) {
                audio.centerViewMode = (audio.centerViewMode == .preEQ) ? .waveform : .preEQ
            }

            Spacer()

            Button(action: {}) {
                Text("Quality")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.gray)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(cardDark)
                    .cornerRadius(6)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark, lineWidth: 1))
            }
        }
    }

    private func layerButton(label: String, index: Int) -> some View {
        let isActive = audio.channels[chIdx].activeLayerIndex == index
        return Button(action: {
            audio.channels[chIdx].activeLayerIndex = index
            audio.updateEQNode(for: chIdx)
        }) {
            Text(label)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(isActive ? amber : .gray)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(isActive ? Color(red: 0.22, green: 0.16, blue: 0.09) : cardDark)
                .cornerRadius(5)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(isActive ? amber : borderDark, lineWidth: 1)
                )
        }
    }

    private func modeToggle(_ title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(isActive ? amber : .gray)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(isActive ? Color(red: 0.22, green: 0.16, blue: 0.09) : cardDark)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isActive ? amber : borderDark, lineWidth: 1)
                )
        }
    }

    // MARK: - Envelope Card (Attack & Release Only)

    private var envelopeCard: some View {
        let attackBinding = Binding<Double>(
            get: { audio.channels[chIdx].layers[activeLayerIdx].attackMs },
            set: { audio.channels[chIdx].layers[activeLayerIdx].attackMs = $0 }
        )
        let releaseBinding = Binding<Double>(
            get: { audio.channels[chIdx].layers[activeLayerIdx].releaseMs },
            set: { audio.channels[chIdx].layers[activeLayerIdx].releaseMs = $0 }
        )

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("ENVELOPE")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                Text("// AR")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.gray)
                Spacer()
                Button(action: { envelopeLocked.toggle() }) {
                    Image(systemName: envelopeLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 12))
                        .foregroundColor(envelopeLocked ? amber : .gray)
                        .frame(width: 28, height: 26)
                        .background(cardDark)
                        .cornerRadius(5)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(borderDark, lineWidth: 1))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("ATTACK")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Text("A: \(Int(attackBinding.wrappedValue))ms")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(amber)
                }
                Slider(value: attackBinding, in: 0...500)
                    .accentColor(amber)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("RELEASE")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Text("R: \(Int(releaseBinding.wrappedValue))ms")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(amber)
                }
                Slider(value: releaseBinding, in: 5...2000)
                    .accentColor(amber)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(panelDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
    }

    // MARK: - Sample Card

    private var sampleCard: some View {
        let layer = audio.channels[chIdx].layers[activeLayerIdx]
        let pitchBinding = Binding<Double>(
            get: { Double(audio.channels[chIdx].layers[activeLayerIdx].pitchSemitones) },
            set: { audio.channels[chIdx].layers[activeLayerIdx].pitchSemitones = Float($0) }
        )

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("SAMPLE")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                Text("// RESMP")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.gray)
                Spacer()
            }

            HStack(spacing: 8) {
                modeToggle("Loop", isActive: layer.loopEnabled) {
                    audio.channels[chIdx].layers[activeLayerIdx].loopEnabled.toggle()
                }
                modeToggle("Reverse", isActive: layer.reverseEnabled) {
                    audio.channels[chIdx].layers[activeLayerIdx].reverseEnabled.toggle()
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("PITCH")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Text(String(format: "%+.1f st", layer.pitchSemitones))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(amber)
                }

                if layer.steppedPitch {
                    Slider(value: pitchBinding, in: -12...12, step: 1)
                        .accentColor(amber)
                } else {
                    Slider(value: pitchBinding, in: -12...12)
                        .accentColor(amber)
                }
            }

            HStack(spacing: 8) {
                modeToggle("Stepped", isActive: layer.steppedPitch) {
                    audio.channels[chIdx].layers[activeLayerIdx].steppedPitch.toggle()
                }
                modeToggle("Preserve", isActive: layer.preserveTime) {
                    audio.channels[chIdx].layers[activeLayerIdx].preserveTime.toggle()
                }
                Spacer()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(panelDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
    }

    // MARK: - Right Channel Strip

    private var rightChannelStrip: some View {
        let isTriggered = audio.activePads.contains(chIdx)

        return VStack(spacing: 10) {
            VStack(spacing: 6) {
                Text("ENGINE")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.gray)
                Text("SAMPLER")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .background(cardDark)
                    .cornerRadius(5)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(borderDark, lineWidth: 1))
            }
            .padding(8)
            .background(panelDark)
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderDark, lineWidth: 1))

            // Vertical Meter + Fader
            HStack(spacing: 12) {
                // Static/reactive LED meter preview (live tap coming in Block 4)
                VStack(spacing: 3) {
                    ForEach((0..<24).reversed(), id: \.self) { step in
                        let litThreshold = isTriggered ? 20 : Int(channelVolume * 14)
                        let color: Color = step > 19 ? .red : (step > 15 ? .cyan : amber)
                        RoundedRectangle(cornerRadius: 1)
                            .fill(step <= litThreshold ? color : Color.white.opacity(0.08))
                            .frame(width: 8, height: 6)
                    }
                }

                VerticalFaderView(value: $channelVolume, amber: amber)
                    .frame(width: 34)
            }
            .frame(maxHeight: .infinity)
            .padding(.vertical, 6)

            // PAN Control
            VStack(spacing: 4) {
                Text("PAN [L / R]")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.gray)
                Slider(value: $channelPan, in: -1...1)
                    .accentColor(amber)
            }
            .padding(.horizontal, 6)
        }
        .padding(8)
        .background(panelDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
    }
}

// MARK: - Waveform Display with Trim Handles & WAV Import

struct WaveformDisplayView: View {
    @ObservedObject var audio: AudioEngine
    let channelIndex: Int
    let layerIndex: Int
    let amber: Color
    let onLoadSampleTap: () -> Void

    var body: some View {
        let layer = audio.channels[channelIndex].layers[layerIndex]
        let bins = downsampleWaveform(layer.buffer, binCount: 90)

        VStack(spacing: 6) {
            HStack {
                Text("CH \(channelIndex + 1): \(audio.channels[channelIndex].name)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(amber)
                Spacer()
                Text(layer.sampleName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
                Spacer()
                Button(action: onLoadSampleTap) {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 10))
                        Text("Load WAV")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(red: 0.18, green: 0.19, blue: 0.22))
                    .cornerRadius(5)
                }
            }

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let h = max(1, geo.size.height)
                let midY = h / 2.0
                let startX = CGFloat(layer.trimStart) * w
                let endX = CGFloat(layer.trimEnd) * w

                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.55).cornerRadius(6)

                    // Center line
                    Rectangle()
                        .fill(amber.opacity(0.25))
                        .frame(height: 1)
                        .position(x: w / 2, y: midY)

                    // Waveform path
                    Path { path in
                        if !bins.isEmpty {
                            let stepX = w / CGFloat(max(1, bins.count - 1))
                            for (i, amp) in bins.enumerated() {
                                let x = CGFloat(i) * stepX
                                let barH = max(2, amp * (h * 0.44))
                                path.move(to: CGPoint(x: x, y: midY - barH))
                                path.addLine(to: CGPoint(x: x, y: midY + barH))
                            }
                        }
                    }
                    .stroke(amber, lineWidth: 2)

                    // Dim trimmed-out areas
                    Rectangle()
                        .fill(Color.black.opacity(0.6))
                        .frame(width: max(0, startX), height: h)
                    Rectangle()
                        .fill(Color.black.opacity(0.6))
                        .frame(width: max(0, w - endX), height: h)
                        .offset(x: endX)

                    // START handle
                    trimMarker(label: "START", color: Color(red: 0.88, green: 0.30, blue: 0.22), isTop: true, height: h)
                        .position(x: min(max(startX, 24), w - 24), y: h / 2)
                        .gesture(
                            DragGesture(minimumDistance: 0).onChanged { value in
                                let pct = min(max(Double(value.location.x / w), 0.0), layer.trimEnd - 0.05)
                                audio.channels[channelIndex].layers[layerIndex].trimStart = pct
                            }
                        )

                    // END handle
                    trimMarker(label: "END", color: Color(red: 0.88, green: 0.30, blue: 0.22), isTop: false, height: h)
                        .position(x: min(max(endX, 24), w - 24), y: h / 2)
                        .gesture(
                            DragGesture(minimumDistance: 0).onChanged { value in
                                let pct = max(min(Double(value.location.x / w), 1.0), layer.trimStart + 0.05)
                                audio.channels[channelIndex].layers[layerIndex].trimEnd = pct
                            }
                        )
                }
                .clipped()
            }
        }
    }

    private func trimMarker(label: String, color: Color, isTop: Bool, height: CGFloat) -> some View {
        ZStack {
            Rectangle().fill(color).frame(width: 2, height: height)
            Text(label)
                .font(.system(size: 8, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(color)
                .cornerRadius(3)
                .offset(y: isTop ? -(height / 2) + 10 : (height / 2) - 10)
        }
    }

    private func downsampleWaveform(_ buffer: AVAudioPCMBuffer?, binCount: Int) -> [CGFloat] {
        guard let buffer = buffer,
              let data = buffer.floatChannelData?[0],
              buffer.frameLength > 0 else { return [] }

        let total = Int(buffer.frameLength)
        let samplesPerBin = max(1, total / binCount)
        var result: [CGFloat] = []
        result.reserveCapacity(binCount)

        for i in 0..<binCount {
            let start = i * samplesPerBin
            let end = min(total, start + samplesPerBin)
            var peak: Float = 0.0
            if start < end {
                for s in start..<end {
                    let v = abs(data[s])
                    if v > peak { peak = v }
                }
            }
            result.append(CGFloat(min(1.0, peak)))
        }
        return result
    }
}

// MARK: - 3-Band PRE EQ Display (Low Shelf/Hard Cut, Peak, High Shelf)

struct PreEQDisplayView: View {
    @ObservedObject var audio: AudioEngine
    let channelIndex: Int
    let layerIndex: Int
    let amber: Color

    private let minFreq = 20.0
    private let maxFreq = 20000.0
    private let minGain = -24.0
    private let maxGain = 12.0

    var body: some View {
        let layer = audio.channels[channelIndex].layers[layerIndex]
        let lowLabel = (layer.lowShelfHardCut || layer.lowShelfGain <= -23.5)
            ? "CUT"
            : String(format: "%+.1f dB", layer.lowShelfGain)

        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("PRE EQ // 3-BAND")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                Spacer()
                eqBadge("LOW: \(Int(layer.lowShelfFreq)) Hz | \(lowLabel)")
                eqBadge(String(format: "PEAK: %d Hz | %+.1f dB", Int(layer.peakFreq), layer.peakGain))
                eqBadge(String(format: "HIGH: %d Hz | %+.1f dB", Int(layer.highShelfFreq), layer.highShelfGain))
            }

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let h = max(1, geo.size.height)

                ZStack {
                    Color.black.opacity(0.6).cornerRadius(6)

                    // Subtle grid lines
                    Path { p in
                        let zeroY = yForGain(0.0, height: h)
                        p.move(to: CGPoint(x: 0, y: zeroY))
                        p.addLine(to: CGPoint(x: w, y: zeroY))
                        for hz in [60.0, 250.0, 1000.0, 4000.0, 12000.0] {
                            let x = xForFreq(hz, width: w)
                            p.move(to: CGPoint(x: x, y: 0))
                            p.addLine(to: CGPoint(x: x, y: h))
                        }
                    }
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)

                    // Combined EQ Curve
                    eqCurvePath(layer: layer, width: w, height: h)
                        .stroke(amber, lineWidth: 2.5)

                    // Hard Cut zone label at bottom-left
                    Text("DRAG LOW DOWN → HARD CUT")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(Color.cyan.opacity(0.7))
                        .position(x: 82, y: h - 10)

                    // Low Shelf / Hard Cut Node
                    eqNode(
                        label: "L",
                        color: (layer.lowShelfHardCut || layer.lowShelfGain <= -23.5) ? .cyan : amber
                    )
                    .position(
                        x: xForFreq(Double(layer.lowShelfFreq), width: w),
                        y: yForGain(Double(layer.lowShelfGain), height: h)
                    )
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { value in
                            let newFreq = freqForX(value.location.x, width: w)
                            let newGain = gainForY(value.location.y, height: h)
                            audio.channels[channelIndex].layers[layerIndex].lowShelfFreq = min(max(newFreq, 30), 600)
                            audio.channels[channelIndex].layers[layerIndex].lowShelfGain = newGain
                            audio.channels[channelIndex].layers[layerIndex].lowShelfHardCut = (newGain <= -23.5)
                            audio.updateEQNode(for: channelIndex)
                        }
                    )

                    // Peak Node
                    eqNode(label: "P", color: amber)
                        .position(
                            x: xForFreq(Double(layer.peakFreq), width: w),
                            y: yForGain(Double(layer.peakGain), height: h)
                        )
                        .gesture(
                            DragGesture(minimumDistance: 0).onChanged { value in
                                let newFreq = freqForX(value.location.x, width: w)
                                let newGain = gainForY(value.location.y, height: h)
                                audio.channels[channelIndex].layers[layerIndex].peakFreq = min(max(newFreq, 120), 12000)
                                audio.channels[channelIndex].layers[layerIndex].peakGain = newGain
                                audio.updateEQNode(for: channelIndex)
                            }
                        )

                    // High Shelf Node
                    eqNode(label: "H", color: amber)
                        .position(
                            x: xForFreq(Double(layer.highShelfFreq), width: w),
                            y: yForGain(Double(layer.highShelfGain), height: h)
                        )
                        .gesture(
                            DragGesture(minimumDistance: 0).onChanged { value in
                                let newFreq = freqForX(value.location.x, width: w)
                                let newGain = gainForY(value.location.y, height: h)
                                audio.channels[channelIndex].layers[layerIndex].highShelfFreq = min(max(newFreq, 2000), 18000)
                                audio.channels[channelIndex].layers[layerIndex].highShelfGain = newGain
                                audio.updateEQNode(for: channelIndex)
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
            Circle().fill(color).frame(width: 20, height: 20)
            Text(label)
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.black)
        }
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
        let pWidth = 0.25

        let hFreq = log10(Double(max(layer.highShelfFreq, 20)))
        let hGain = Double(layer.highShelfGain)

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
            let highResp = hGain * 0.5 * (1.0 + tanh((logF - hFreq) * 4.5))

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

// MARK: - Vertical Fader

struct VerticalFaderView: View {
    @Binding var value: Double
    let amber: Color

    var body: some View {
        GeometryReader { geo in
            let h = max(1, geo.size.height)
            let thumbY = CGFloat(1.0 - min(max(value, 0.0), 1.0)) * h

            ZStack {
                Capsule()
                    .fill(Color.black.opacity(0.75))
                    .frame(width: 6, height: h)

                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: 0.25, green: 0.26, blue: 0.30))
                    .overlay(Rectangle().fill(amber).frame(height: 2))
                    .frame(width: 28, height: 18)
                    .position(x: geo.size.width / 2, y: min(max(thumbY, 9), h - 9))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let pct = 1.0 - min(max(Double(drag.location.y / h), 0.0), 1.0)
                    value = pct
                }
            )
        }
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