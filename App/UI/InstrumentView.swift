import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

// MARK: - Reusable Instrument Interface (Shared by Standalone App & Future AUv3)

struct InstrumentView: View {
    @ObservedObject var audio: AudioEngine
    @Binding var showSaveKitSheet: Bool

    @State private var showFileImporter = false
    @State private var importTarget: ImportTarget? = nil
    @State private var showVelocityZonesSheet = false
    @State private var showAuditionManager = false

    private let panelDark = Color(red: 0.09, green: 0.10, blue: 0.12)
    private let cardDark = Color(red: 0.13, green: 0.14, blue: 0.16)
    private let borderDark = Color(red: 0.22, green: 0.23, blue: 0.26)
    private let amber = Color(red: 0.96, green: 0.65, blue: 0.20)

    private var chIdx: Int {
        min(max(audio.selectedChannelId, 0), max(0, audio.channels.count - 1))
    }

    private var activeSlot: AuditionSlot {
        audio.globalAuditionSlot
    }

    private var sIdx: Int {
        activeSlot.rawValue
    }

    private var editLayerIdx: Int {
        guard !audio.channels.isEmpty else { return 0 }
        return min(max(audio.channels[chIdx].slots[sIdx].editLayerIndex, 0), AudioEngine.layerCount - 1)
    }

    var body: some View {
        ZStack {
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
            .blur(radius: showAuditionManager ? 2 : 0)

            if showAuditionManager {
                AuditionManagerOverlay(
                    audio: audio,
                    amber: amber,
                    panelDark: panelDark,
                    cardDark: cardDark,
                    borderDark: borderDark,
                    onRequestImport: { target in
                        importTarget = target
                        showFileImporter = true
                    },
                    onClose: {
                        audio.syncAllGraphsToGlobalSlot()
                        showAuditionManager = false
                    }
                )
                .transition(.opacity)
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.audio]
        ) { result in
            guard let target = importTarget else { return }
            switch result {
            case .success(let url):
                let accessing = url.startAccessingSecurityScopedResource()
                defer {
                    if accessing { url.stopAccessingSecurityScopedResource() }
                }
                audio.loadWavFile(
                    at: url,
                    toChannel: target.channelIndex,
                    slot: target.slot,
                    layer: target.layerIndex
                )
            case .failure(let error):
                audio.lastError = "Import error: \(error.localizedDescription)"
            }
            importTarget = nil
        }
        .sheet(isPresented: $showVelocityZonesSheet) {
            VelocityZonesSheet(audio: audio, channelIndex: chIdx, slot: activeSlot, amber: amber)
        }
        .sheet(isPresented: $showSaveKitSheet) {
            SaveKitSheet(audio: audio, amber: amber)
        }
    }

    // MARK: - Left Sidebar (Audition Kit Switcher + Bank 1/2 + 8 Lanes + Solo / Mute)

    private var leftSidebar: some View {
        VStack(spacing: 6) {
            VStack(spacing: 5) {
                Button(action: {
                    withAnimation(.easeOut(duration: 0.15)) {
                        showAuditionManager = true
                    }
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "square.grid.3x3.fill")
                            .font(.system(size: 9))
                            .foregroundColor(amber)
                        Text("AUDITION")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                            .tracking(0.8)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(amber.opacity(0.85))
                    }
                    .frame(maxWidth: .infinity, minHeight: 22)
                    .background(Color(red: 0.18, green: 0.15, blue: 0.11))
                    .cornerRadius(4)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(amber.opacity(0.55), lineWidth: 1)
                    )
                }

                HStack(spacing: 4) {
                    ForEach(AuditionSlot.allCases) { slot in
                        let isSelected = audio.globalAuditionSlot == slot
                        Button(action: { audio.setGlobalAuditionSlot(slot) }) {
                            Text(slot.label)
                                .font(.system(size: slot == .main ? 10 : 12, weight: .bold))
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

            HStack(spacing: 4) {
                bankButton(title: "BANK 1", bank: 0)
                bankButton(title: "BANK 2", bank: 1)
            }

            VStack(spacing: 4) {
                ForEach((audio.selectedBank * 8)..<(audio.selectedBank * 8 + 8), id: \.self) { idx in
                    if idx < audio.channels.count {
                        laneRow(idx: idx)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 4) {
                let ch = audio.channels[chIdx]
                Button(action: {
                    audio.channels[chIdx].isSoloed.toggle()
                    audio.applyMixStates()
                    audio.scheduleAutosave()
                }) {
                    Text("SOLO")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(ch.isSoloed ? .black : .white.opacity(0.85))
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(ch.isSoloed ? amber : panelDark)
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(ch.isSoloed ? amber : borderDark, lineWidth: 1)
                        )
                }

                Button(action: {
                    audio.channels[chIdx].isMuted.toggle()
                    audio.applyMixStates()
                    audio.scheduleAutosave()
                }) {
                    Text("MUTE")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(ch.isMuted ? .white : .white.opacity(0.85))
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(ch.isMuted ? Color.red.opacity(0.75) : panelDark)
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(ch.isMuted ? Color.red : borderDark, lineWidth: 1)
                        )
                }
            }
        }
    }

    private func bankButton(title: String, bank: Int) -> some View {
        let isSelected = audio.selectedBank == bank
        return Button(action: {
            audio.selectedBank = bank
            let base = bank * 8
            if audio.selectedChannelId < base || audio.selectedChannelId >= base + 8 {
                audio.selectChannel(base)
            } else {
                audio.scheduleAutosave()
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
        let slotData = ch.slots[sIdx]
        let isSelected = audio.selectedChannelId == idx
        let isTriggered = audio.activePads.contains(idx)
        let activeCount = slotData.activeLayerCount

        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(ch.name)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor((ch.isMuted || activeCount == 0) ? .gray : .white)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text("CH \(idx + 1)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.gray)
                    if slotData.activeLayerIndex == -1 && slotData.layerPlayMode != .stack {
                        Text(slotData.layerPlayMode.shortLabel)
                            .font(.system(size: 7, weight: .bold))
                            .foregroundColor(.cyan)
                    }
                    if ch.isSoloed {
                        Text("S")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 3)
                            .background(amber)
                            .cornerRadius(2)
                    }
                    if ch.isMuted {
                        Text("M")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 3)
                            .background(Color.red.opacity(0.8))
                            .cornerRadius(2)
                    }
                }
            }
            Spacer()
            Capsule()
                .fill(
                    activeCount == 0
                    ? Color.white.opacity(0.12)
                    : (isTriggered ? amber : Color(hex: ch.colorHex).opacity(isSelected ? 0.9 : 0.35))
                )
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
        .overlay(
            TouchDownOverlay {
                audio.triggerChannel(idx)
                if audio.selectedChannelId != idx {
                    audio.selectChannel(idx)
                }
            }
        )
    }

    // MARK: - Center Panel

    private var centerPanel: some View {
        let activeLayer = audio.channels[chIdx].slots[sIdx].layers[editLayerIdx]

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                copyPasteMenuButton
                actionButton("Save") {
                    showSaveKitSheet = true
                }
                actionButton("Bounce") {}

                Spacer()

                if let err = audio.lastError {
                    Text(err)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.red)
                        .lineLimit(1)
                } else if let msg = audio.statusMessage {
                    Text(msg)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.green)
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

            VStack(spacing: 8) {
                layerHeaderStrip

                if audio.centerViewMode == .preEQ {
                    PreEQDisplayView(
                        audio: audio,
                        channelIndex: chIdx,
                        slot: activeSlot,
                        layerIndex: editLayerIdx,
                        amber: amber
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    WaveformDisplayView(
                        audio: audio,
                        channelIndex: chIdx,
                        slot: activeSlot,
                        layerIndex: editLayerIdx,
                        amber: amber
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                modeAndLayersStrip
            }
            .padding(10)
            .background(panelDark)
            .cornerRadius(10)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))

            HStack(spacing: 10) {
                envelopeCard
                    .opacity(activeLayer.isEnabled ? 1.0 : 0.6)
                sampleCard
                    .opacity(activeLayer.isEnabled ? 1.0 : 0.6)
            }
            .frame(height: 175)
        }
    }

    private var copyPasteMenuButton: some View {
        let targetTag = "L\(editLayerIdx + 1)"
        return Menu {
            Section("Copy from \(activeSlot.label) · \(targetTag)") {
                Button {
                    audio.copyLayer(scope: .sound, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                } label: {
                    Label("Copy Sound", systemImage: "waveform")
                }
                Button {
                    audio.copyLayer(scope: .settings, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                } label: {
                    Label("Copy Settings", systemImage: "slider.horizontal.3")
                }
                Button {
                    audio.copyLayer(scope: .soundAndSettings, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                } label: {
                    Label("Copy Sound + Settings", systemImage: "doc.on.doc")
                }
            }

            Section("Paste to \(activeSlot.label) · \(targetTag)") {
                Button {
                    audio.pasteLayer(scope: .sound, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                } label: {
                    Label("Paste Sound", systemImage: "waveform.badge.plus")
                }
                .disabled(!audio.clipboard.hasSound)

                Button {
                    audio.pasteLayer(scope: .settings, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                } label: {
                    Label("Paste Settings", systemImage: "slider.horizontal.below.rectangle")
                }
                .disabled(!audio.clipboard.hasSettings)

                Button {
                    audio.pasteLayer(scope: .soundAndSettings, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                } label: {
                    Label("Paste Sound + Settings", systemImage: "doc.on.clipboard")
                }
                .disabled(!audio.clipboard.hasBoth)
            }

            Divider()

            Text("Clipboard: \(audio.clipboard.summary)")
            if audio.clipboard.hasSound || audio.clipboard.hasSettings {
                Button(role: .destructive) {
                    audio.clearClipboard()
                } label: {
                    Label("Clear Clipboard", systemImage: "xmark.circle")
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text("Copy/Paste")
                    .font(.system(size: 12, weight: .semibold))
                if audio.clipboard.hasSound || audio.clipboard.hasSettings {
                    Circle()
                        .fill(amber)
                        .frame(width: 5, height: 5)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8))
                    .foregroundColor(.gray)
            }
            .foregroundColor(.white.opacity(0.92))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(cardDark)
            .cornerRadius(7)
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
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

    // MARK: - Layer Header, Power Toggle & Independent Gain Trim Strip

    private var layerHeaderStrip: some View {
        let ch = audio.channels[chIdx]
        let slotData = ch.slots[sIdx]
        let layer = slotData.layers[editLayerIdx]
        let gainBinding = Binding<Double>(
            get: { Double(audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].gainTrimDb) },
            set: { newVal in
                audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].gainTrimDb = Float(newVal)
                audio.updateEQNode(for: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                audio.scheduleAutosave()
            }
        )
        let gainLabel = abs(layer.gainTrimDb) < 0.05
            ? "0.0 dB"
            : String(format: "%+.1f dB", layer.gainTrimDb)

        return HStack(spacing: 8) {
            HStack(spacing: 5) {
                Text("CH \(chIdx + 1): \(ch.name)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                if activeSlot != .main {
                    Text(activeSlot.label)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(.black)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color.cyan)
                        .cornerRadius(3)
                }

                Text("L\(editLayerIdx + 1)")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.black)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(layer.isEnabled ? amber : Color.gray)
                    .cornerRadius(3)

                Button(action: {
                    audio.toggleLayerEnabled(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                }) {
                    Text(layer.isEnabled ? "ON" : "OFF")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(layer.isEnabled ? .green : .gray)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(layer.isEnabled ? Color.green.opacity(0.16) : cardDark)
                        .cornerRadius(3)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(layer.isEnabled ? Color.green.opacity(0.7) : borderDark, lineWidth: 1)
                        )
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Text("L\(editLayerIdx + 1) GAIN")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.gray)
                    .lineLimit(1)

                Slider(value: gainBinding, in: -24.0...12.0)
                    .frame(minWidth: 90, maxWidth: 150)
                    .tint(amber)

                Button(action: {
                    audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].gainTrimDb = 0.0
                    audio.updateEQNode(for: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    audio.scheduleAutosave()
                }) {
                    Text(gainLabel)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(abs(layer.gainTrimDb) >= 0.05 ? amber : .white.opacity(0.75))
                        .frame(width: 54, alignment: .trailing)
                }
            }
            .opacity(layer.isEnabled ? 1.0 : 0.45)

            Spacer(minLength: 4)

            if slotData.activeLayerIndex == -1 && slotData.layerPlayMode == .velocity {
                Menu {
                    Section("Test Hit Velocity") {
                        ForEach([32, 64, 96, 127], id: \.self) { vel in
                            Button {
                                audio.channels[chIdx].slots[sIdx].testVelocity = vel
                                audio.triggerChannel(chIdx, velocity: Float(vel) / 127.0)
                                audio.scheduleAutosave()
                            } label: {
                                if slotData.testVelocity == vel {
                                    Label("Vel \(vel)", systemImage: "checkmark")
                                } else {
                                    Text("Vel \(vel)")
                                }
                            }
                        }
                    }
                    Divider()
                    Button("Edit Velocity Zones...") {
                        showVelocityZonesSheet = true
                    }
                } label: {
                    Text("VEL \(slotData.testVelocity)")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(.cyan)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.12, green: 0.18, blue: 0.22))
                        .cornerRadius(5)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.cyan.opacity(0.55), lineWidth: 1))
                }
            }

            Menu {
                Section("Layer Power") {
                    Button {
                        audio.toggleLayerEnabled(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    } label: {
                        Label(
                            layer.isEnabled ? "Bypass Layer \(editLayerIdx + 1)" : "Enable Layer \(editLayerIdx + 1)",
                            systemImage: layer.isEnabled ? "power" : "power.circle.fill"
                        )
                    }
                }

                Section("Layer Play Mode") {
                    ForEach(LayerPlayMode.allCases) { mode in
                        Button {
                            audio.setLayerPlayMode(mode, for: chIdx, slot: activeSlot)
                        } label: {
                            if slotData.layerPlayMode == mode && slotData.activeLayerIndex == -1 {
                                Label(mode.rawValue, systemImage: "checkmark")
                            } else {
                                Text(mode.rawValue)
                            }
                        }
                    }
                }

                if slotData.layerPlayMode == .cycle || slotData.layerPlayMode == .randomNoRepeat {
                    Button("Reset Round-Robin to L1") {
                        audio.resetRoundRobin(for: chIdx, slot: activeSlot)
                    }
                }

                Menu("Velocity Split Settings") {
                    Button {
                        audio.channels[chIdx].slots[sIdx].autoSplitVelocity.toggle()
                        audio.scheduleAutosave()
                    } label: {
                        if slotData.autoSplitVelocity {
                            Label("Auto-Split Loaded Layers", systemImage: "checkmark")
                        } else {
                            Text("Auto-Split Loaded Layers")
                        }
                    }

                    Button {
                        audio.channels[chIdx].slots[sIdx].velocityToVolume.toggle()
                        audio.scheduleAutosave()
                    } label: {
                        if slotData.velocityToVolume {
                            Label("Velocity → Volume", systemImage: "checkmark")
                        } else {
                            Text("Velocity → Volume")
                        }
                    }

                    Divider()
                    Button("Edit Velocity Zones...") {
                        showVelocityZonesSheet = true
                    }
                }

                Divider()

                Button {
                    importTarget = ImportTarget(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    showFileImporter = true
                } label: {
                    Label("Load WAV into L\(editLayerIdx + 1)...", systemImage: "folder")
                }

                Menu("Load WAV into Layer") {
                    ForEach(0..<AudioEngine.layerCount, id: \.self) { target in
                        Button("Layer \(target + 1): \(slotData.layers[target].sampleName)") {
                            importTarget = ImportTarget(channelIndex: chIdx, slot: activeSlot, layerIndex: target)
                            showFileImporter = true
                        }
                    }
                }

                Button(role: .destructive) {
                    audio.clearLayer(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                } label: {
                    Label("Clear Layer \(editLayerIdx + 1)", systemImage: "trash")
                }

                Divider()

                Menu("Channel Playback & Routing") {
                    Button {
                        audio.channels[chIdx].slots[sIdx].monoRetrigger.toggle()
                        audio.scheduleAutosave()
                    } label: {
                        if slotData.monoRetrigger {
                            Label("Mono Retrigger", systemImage: "checkmark")
                        } else {
                            Text("Mono Retrigger")
                        }
                    }

                    Menu("Choke Group") {
                        Button {
                            audio.channels[chIdx].chokeGroup = nil
                            audio.scheduleAutosave()
                        } label: {
                            if ch.chokeGroup == nil {
                                Label("Off", systemImage: "checkmark")
                            } else {
                                Text("Off")
                            }
                        }
                        ForEach(1...4, id: \.self) { grp in
                            Button {
                                audio.channels[chIdx].chokeGroup = grp
                                audio.scheduleAutosave()
                            } label: {
                                if ch.chokeGroup == grp {
                                    Label("Group \(grp)", systemImage: "checkmark")
                                } else {
                                    Text("Group \(grp)")
                                }
                            }
                        }
                    }

                    Menu("Output Bus (AUv3 Ready)") {
                        Button {
                            audio.channels[chIdx].outputBus = 0
                            audio.scheduleAutosave()
                        } label: {
                            if ch.outputBus == 0 {
                                Label("Main (0)", systemImage: "checkmark")
                            } else {
                                Text("Main (0)")
                            }
                        }
                        ForEach(1..<AudioEngine.channelCount, id: \.self) { bus in
                            Button {
                                audio.channels[chIdx].outputBus = bus
                                audio.scheduleAutosave()
                            } label: {
                                if ch.outputBus == bus {
                                    Label("Bus \(bus)", systemImage: "checkmark")
                                } else {
                                    Text("Bus \(bus)")
                                }
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text("Options")
                        .font(.system(size: 11, weight: .semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8))
                }
                .foregroundColor(.white.opacity(0.9))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color(red: 0.18, green: 0.19, blue: 0.22))
                .cornerRadius(5)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.15), lineWidth: 1))
            }
        }
    }

    private var modeAndLayersStrip: some View {
        let slotData = audio.channels[chIdx].slots[sIdx]
        let layer = slotData.layers[editLayerIdx]
        let bannerText = slotData.activeLayerIndex == -1
            ? "LAYERS · \(slotData.layerPlayMode.shortLabel)"
            : "LAYERS"

        return HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 3) {
                HStack(spacing: 4) {
                    layerButton(label: "ALL", index: -1)
                    ForEach(0..<4, id: \.self) { idx in
                        layerButton(label: "\(idx + 1)", index: idx)
                    }
                }
                Text(bannerText)
                    .font(.system(size: 8, weight: .bold))
                    .tracking(1.1)
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                    .background(amber)
                    .cornerRadius(3)
            }
            .frame(width: 215)

            Rectangle().fill(borderDark).frame(width: 1, height: 32)

            modeToggle("One-Shot", isActive: layer.oneShotEnabled) {
                let next = !audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].oneShotEnabled
                audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].oneShotEnabled = next
                if next {
                    audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].loopEnabled = false
                    audio.stopChannel(chIdx)
                }
                audio.scheduleAutosave()
            }

            Button(action: {
                let nextMode: CenterViewMode = (audio.centerViewMode == .preEQ) ? .waveform : .preEQ
                audio.setCenterViewMode(nextMode)
            }) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(layer.isEnabled && layer.eqEnabled ? Color.green : Color.gray.opacity(0.45))
                        .frame(width: 6, height: 6)
                    Text("PRE EQ")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundColor(audio.centerViewMode == .preEQ ? amber : .gray)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(audio.centerViewMode == .preEQ ? Color(red: 0.22, green: 0.16, blue: 0.09) : cardDark)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(audio.centerViewMode == .preEQ ? amber : borderDark, lineWidth: 1)
                )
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
        let slotData = audio.channels[chIdx].slots[sIdx]
        let isActive = slotData.activeLayerIndex == index
        let isEditing = (slotData.activeLayerIndex == -1) && (slotData.editLayerIndex == index)
        let isFlashing = (index >= 0) && (audio.activeLayerFlash[chIdx]?.contains(index) ?? false)
        let isLoaded = (index >= 0) && (slotData.layers[index].renderedBuffer != nil)
        let isLayerOn = (index >= 0) && slotData.layers[index].isEnabled
        let isLastHit = (index >= 0) && (slotData.lastTriggeredLayer == index)

        return Button(action: {
            audio.selectLayerButton(index, for: chIdx, slot: activeSlot)
        }) {
            ZStack(alignment: .topTrailing) {
                Text(label)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(
                        isFlashing ? .black
                        : (isActive ? amber : (index == -1 || (isLoaded && isLayerOn) ? .white.opacity(0.85) : .gray.opacity(0.45)))
                    )
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .background(
                        isFlashing
                        ? Color.cyan
                        : (isActive ? Color(red: 0.22, green: 0.16, blue: 0.09) : cardDark)
                    )
                    .cornerRadius(5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(
                                isFlashing ? Color.cyan : (isActive ? amber : (isEditing ? amber.opacity(0.65) : (isLastHit ? Color.cyan.opacity(0.65) : borderDark))),
                                lineWidth: (isActive || isFlashing) ? 1.2 : 1
                            )
                    )

                if index >= 0 && isLoaded && !isFlashing {
                    Circle()
                        .fill(!isLayerOn ? Color.gray.opacity(0.55) : (isLastHit ? Color.cyan : amber.opacity(0.85)))
                        .frame(width: 4, height: 4)
                        .padding(3)
                }
            }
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

    // MARK: - Envelope Card (Attack & Sample-Length-Capped One-Shot Release)

    private var envelopeCard: some View {
        let ch = audio.channels[chIdx]
        let layer = ch.slots[sIdx].layers[editLayerIdx]
        let minRel = 5.0
        let fullSnapThreshold = 0.985
        let displayedReleaseMs = min(layer.releaseMs, layer.maxReleaseMs)

        let attackBinding = Binding<Double>(
            get: { audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].attackMs },
            set: {
                audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].attackMs = $0
                audio.scheduleLayerBufferRebuild(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                audio.scheduleAutosave()
            }
        )
        let releaseSliderBinding = Binding<Double>(
            get: {
                let current = audio.channels[chIdx].slots[sIdx].layers[editLayerIdx]
                if current.isFullRelease { return 1.0 }
                let curMax = max(minRel + 1.0, current.maxReleaseMs)
                let curSpan = max(1.0, curMax - minRel)
                let clamped = min(max(current.releaseMs, minRel), curMax)
                return ((clamped - minRel) / curSpan) * fullSnapThreshold
            },
            set: { sliderVal in
                let curMax = max(minRel + 1.0, audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].maxReleaseMs)
                let curSpan = max(1.0, curMax - minRel)
                if sliderVal >= fullSnapThreshold {
                    audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].releaseMs = ChannelLayer.fullReleaseSentinelMs
                } else {
                    let norm = min(max(sliderVal / fullSnapThreshold, 0.0), 1.0)
                    audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].releaseMs = minRel + norm * curSpan
                }
                audio.scheduleLayerBufferRebuild(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                audio.scheduleAutosave()
            }
        )

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("ENVELOPE")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                Text("// AR · L\(editLayerIdx + 1)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.gray)
                Spacer()
                Button(action: {
                    audio.channels[chIdx].envelopeLocked.toggle()
                    audio.scheduleAutosave()
                }) {
                    Image(systemName: ch.envelopeLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 12))
                        .foregroundColor(ch.envelopeLocked ? amber : .gray)
                        .frame(width: 28, height: 26)
                        .background(ch.envelopeLocked ? Color(red: 0.22, green: 0.16, blue: 0.09) : cardDark)
                        .cornerRadius(5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(ch.envelopeLocked ? amber.opacity(0.8) : borderDark, lineWidth: 1)
                        )
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("ATTACK")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Button(action: {
                        attackBinding.wrappedValue = 0.0
                    }) {
                        Text("A: \(Int(layer.attackMs))ms")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(amber)
                    }
                }
                Slider(value: attackBinding, in: 0...500)
                    .tint(amber)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("RELEASE")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Button(action: {
                        releaseSliderBinding.wrappedValue = 1.0
                    }) {
                        Text(layer.isFullRelease ? "R: FULL" : "R: \(Int(round(displayedReleaseMs)))ms")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(amber)
                    }
                }
                Slider(value: releaseSliderBinding, in: 0.0...1.0)
                    .tint(amber)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(panelDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
    }

    // MARK: - Sample Card (Pure Varispeed with Explicit Bypass Switch)

    private var sampleCard: some View {
        let layer = audio.channels[chIdx].slots[sIdx].layers[editLayerIdx]
        let pitchOn = layer.isEnabled && layer.pitchEnabled
        let speedRatio = pow(2.0, Double(layer.pitchSemitones) / 12.0)
        let pitchBinding = Binding<Double>(
            get: { Double(audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].pitchSemitones) },
            set: { newVal in
                audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].pitchSemitones = Float(newVal)
                if abs(newVal) >= 0.01 && !audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].pitchEnabled {
                    audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].pitchEnabled = true
                }
                audio.updatePitchNode(for: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                audio.scheduleAutosave()
            }
        )

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("SAMPLE")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                Text("// RESMP · L\(editLayerIdx + 1)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.gray)
                Spacer()
                Button(action: {
                    audio.setPitchEnabled(!layer.pitchEnabled, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                }) {
                    Text(layer.pitchEnabled ? "PITCH ON" : "PITCH BYP")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(pitchOn ? .green : .gray)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(pitchOn ? Color.green.opacity(0.16) : cardDark)
                        .cornerRadius(4)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(pitchOn ? Color.green.opacity(0.7) : borderDark, lineWidth: 1)
                        )
                }
            }

            HStack(spacing: 8) {
                modeToggle("Loop", isActive: layer.loopEnabled) {
                    let next = !audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].loopEnabled
                    audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].loopEnabled = next
                    audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].oneShotEnabled = !next
                    if !next {
                        audio.stopChannel(chIdx)
                    }
                    audio.scheduleAutosave()
                }
                modeToggle("Reverse", isActive: layer.reverseEnabled) {
                    audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].reverseEnabled.toggle()
                    audio.scheduleLayerBufferRebuild(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    audio.scheduleAutosave()
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("PITCH")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Button(action: {
                        audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].pitchSemitones = 0.0
                        audio.updatePitchNode(for: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                        audio.scheduleAutosave()
                    }) {
                        Text(
                            pitchOn
                            ? String(format: "%+.1f st  (%.2f×)", layer.pitchSemitones, speedRatio)
                            : "BYPASSED"
                        )
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(pitchOn ? amber : .gray)
                    }
                }

                if layer.steppedPitch {
                    Slider(value: pitchBinding, in: -12...12, step: 1)
                        .tint(pitchOn ? amber : .gray)
                } else {
                    Slider(value: pitchBinding, in: -12...12)
                        .tint(pitchOn ? amber : .gray)
                }
            }

            HStack(spacing: 8) {
                modeToggle("Stepped", isActive: layer.steppedPitch) {
                    audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].steppedPitch.toggle()
                    if audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].steppedPitch {
                        audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].pitchSemitones =
                            round(audio.channels[chIdx].slots[sIdx].layers[editLayerIdx].pitchSemitones)
                        audio.updatePitchNode(for: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    }
                    audio.scheduleAutosave()
                }
                Spacer()
                Text("VARISPEED")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.gray.opacity(0.75))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(panelDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
    }

    // MARK: - Right Channel Strip (CH SUM // L1-4)

    private var rightChannelStrip: some View {
        let ch = audio.channels[chIdx]
        let volBinding = Binding<Double>(
            get: { Double(audio.channels[chIdx].volume) },
            set: {
                audio.channels[chIdx].volume = Float($0)
                audio.applyMixStates()
                audio.scheduleAutosave()
            }
        )
        let panBinding = Binding<Double>(
            get: { Double(audio.channels[chIdx].pan) },
            set: {
                audio.channels[chIdx].pan = Float($0)
                audio.applyMixStates()
                audio.scheduleAutosave()
            }
        )
        let panLabel: String = {
            let v = Int(round(ch.pan * 100))
            if v == 0 { return "C" }
            return v < 0 ? "L\(-v)" : "R\(v)"
        }()

        return VStack(spacing: 8) {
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

            VStack(spacing: 2) {
                Text("CH SUM // L1-4")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(.gray)
                Button(action: {
                    volBinding.wrappedValue = Double(AudioEngine.unityFaderPosition)
                }) {
                    Text(AudioEngine.faderDbLabel(for: ch.volume))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(abs(ch.volume - AudioEngine.unityFaderPosition) < 0.01 ? .white.opacity(0.8) : amber)
                }
            }

            HStack(spacing: 12) {
                ChannelLEDMeterView(meters: audio.meters, amber: amber)
                    .frame(width: 10)

                VerticalFaderView(
                    value: volBinding,
                    unityPosition: Double(AudioEngine.unityFaderPosition),
                    amber: amber
                )
                .frame(width: 34)
            }
            .frame(maxHeight: .infinity)
            .padding(.vertical, 4)

            VStack(spacing: 4) {
                HStack {
                    Text("PAN")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Button(action: {
                        panBinding.wrappedValue = 0.0
                    }) {
                        Text(panLabel)
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(abs(ch.pan) > 0.01 ? amber : .white.opacity(0.8))
                    }
                }
                Slider(value: panBinding, in: -1...1)
                    .tint(amber)
            }
            .padding(.horizontal, 6)
        }
        .padding(8)
        .background(panelDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
    }
}