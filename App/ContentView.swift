import SwiftUI
import UIKit
import AVFoundation
import UniformTypeIdentifiers

private struct ImportTarget {
    let channelIndex: Int
    let slot: AuditionSlot
    let layerIndex: Int
}

private struct MoveConflict: Identifiable {
    let source: AuditionSlotRef
    let destination: AuditionSlotRef
    var id: String { "\(source.id)->\(destination.id)" }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var audio = AudioEngine()

    @State private var showFileImporter = false
    @State private var importTarget: ImportTarget? = nil
    @State private var showVelocityZonesSheet = false
    @State private var showSaveKitSheet = false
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
        .preferredColorScheme(.dark)
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .inactive || newPhase == .background {
                audio.saveSessionNow()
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

    // MARK: - Top Header Bar

    private var topHeaderBar: some View {
        HStack(spacing: 12) {
            Button(action: {
                audio.isPlaying.toggle()
                if !audio.isPlaying {
                    audio.stopAll()
                }
            }) {
                Image(systemName: audio.isPlaying ? "stop.fill" : "play.fill")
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
                if !audio.savedKitNames.isEmpty {
                    Section("Saved Kits") {
                        ForEach(audio.savedKitNames, id: \.self) { name in
                            Button {
                                audio.loadKit(named: name)
                            } label: {
                                if audio.currentKitName == name {
                                    Label(name, systemImage: "checkmark")
                                } else {
                                    Text(name)
                                }
                            }
                        }
                    }
                    Divider()
                }
                Button {
                    showSaveKitSheet = true
                } label: {
                    Label("Save / Manage Kits...", systemImage: "square.and.arrow.down")
                }
                Button(role: .destructive) {
                    audio.resetToInitKit()
                } label: {
                    Label("Reset to Init Kit", systemImage: "arrow.counterclockwise")
                }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("KIT:")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(.gray)
                        Text(audio.currentKitName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10))
                        .foregroundColor(.gray)
                }
                .frame(maxWidth: 150, alignment: .leading)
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

// MARK: - Isolated High-Frequency Meter & Spectrum Views (Canvas-Backed)

private struct ChannelLEDMeterView: View {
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

private struct LiveSpectrumCanvasView: View {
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

// MARK: - Audition & Move Overlay (Cross-Bank Swap / Replace / + Loader)

private struct AuditionManagerOverlay: View {
    @ObservedObject var audio: AudioEngine
    let amber: Color
    let panelDark: Color
    let cardDark: Color
    let borderDark: Color
    let onRequestImport: (ImportTarget) -> Void
    let onClose: () -> Void

    @State private var moveSource: AuditionSlotRef? = nil
    @State private var pendingConflict: MoveConflict? = nil
    @State private var showConflictAlert: Bool = false

    private var rowIndices: Range<Int> {
        let start = audio.selectedBank * 8
        return start..<min(start + 8, audio.channels.count)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.76)
                .ignoresSafeArea()

            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let src = moveSource {
                            Text("MOVING: \(audio.shortRefLabel(src))")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundColor(amber)
                            Text("Tap any empty (+) slot to move, or any occupied slot (switch BANK 1 / 2 freely) to Swap or Replace.")
                                .font(.system(size: 11))
                                .foregroundColor(.white.opacity(0.85))
                        } else {
                            Text("AUDITION & MOVE")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundColor(.white)
                            Text("Tap any A, B, or C card to audition instantly. Tap MOVE to relocate, swap, or replace across both banks. Tap + to add a sample.")
                                .font(.system(size: 11))
                                .foregroundColor(.gray)
                        }
                    }

                    Spacer()

                    if moveSource != nil {
                        Button("Cancel Move") {
                            moveSource = nil
                        }
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.red.opacity(0.35))
                        .cornerRadius(6)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.red.opacity(0.75), lineWidth: 1))
                    }

                    Button("Done") {
                        moveSource = nil
                        onClose()
                    }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 7)
                    .background(amber)
                    .cornerRadius(6)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(moveSource != nil ? Color(red: 0.22, green: 0.16, blue: 0.08) : panelDark)
                .cornerRadius(10)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(moveSource != nil ? amber : borderDark, lineWidth: moveSource != nil ? 1.5 : 1)
                )

                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        bankToggle("BANK 1", bank: 0)
                        bankToggle("BANK 2", bank: 1)
                    }
                    .frame(width: 196)

                    ForEach(AuditionSlot.auditionColumns) { col in
                        Text(col.columnTitle)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(amber)
                            .frame(maxWidth: .infinity)
                    }
                }

                VStack(spacing: 6) {
                    ForEach(rowIndices, id: \.self) { chIdx in
                        HStack(spacing: 10) {
                            mainLaneCell(chIdx: chIdx)
                                .frame(width: 196)

                            ForEach(AuditionSlot.auditionColumns) { slot in
                                auditionCard(chIdx: chIdx, slot: slot)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .frame(maxHeight: .infinity)
                    }
                }
                .frame(maxHeight: .infinity)

                HStack(spacing: 10) {
                    let ch = audio.channels[min(max(audio.selectedChannelId, 0), max(0, audio.channels.count - 1))]
                    HStack(spacing: 4) {
                        Button(action: {
                            audio.channels[ch.id].isSoloed.toggle()
                            audio.applyMixStates()
                            audio.scheduleAutosave()
                        }) {
                            Text("SOLO")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(ch.isSoloed ? .black : .white.opacity(0.85))
                                .frame(maxWidth: .infinity, minHeight: 30)
                                .background(ch.isSoloed ? amber : panelDark)
                                .cornerRadius(6)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(ch.isSoloed ? amber : borderDark, lineWidth: 1))
                        }

                        Button(action: {
                            audio.channels[ch.id].isMuted.toggle()
                            audio.applyMixStates()
                            audio.scheduleAutosave()
                        }) {
                            Text("MUTE")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(ch.isMuted ? .white : .white.opacity(0.85))
                                .frame(maxWidth: .infinity, minHeight: 30)
                                .background(ch.isMuted ? Color.red.opacity(0.75) : panelDark)
                                .cornerRadius(6)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(ch.isMuted ? Color.red : borderDark, lineWidth: 1))
                        }
                    }
                    .frame(width: 196)

                    Spacer()

                    if let msg = audio.statusMessage {
                        Text(msg)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(.green)
                    } else if let err = audio.lastError {
                        Text(err)
                            .font(.system(size: 10))
                            .foregroundColor(.red)
                    }
                }
            }
            .padding(14)
        }
        .alert(
            "Slot Already Occupied",
            isPresented: $showConflictAlert,
            presenting: pendingConflict
        ) { conflict in
            Button("Swap") {
                audio.swapSlots(conflict.source, conflict.destination)
                moveSource = nil
                pendingConflict = nil
            }
            Button("Replace (Delete Old)", role: .destructive) {
                audio.replaceSlot(from: conflict.source, to: conflict.destination)
                moveSource = nil
                pendingConflict = nil
            }
            Button("Cancel", role: .cancel) {
                pendingConflict = nil
            }
        } message: { conflict in
            let srcName = audio.channels[conflict.source.channelIndex].slots[conflict.source.slot.rawValue].primarySampleName
            let dstName = audio.channels[conflict.destination.channelIndex].slots[conflict.destination.slot.rawValue].primarySampleName
            Text("Move '\(srcName)' from \(audio.shortRefLabel(conflict.source)) into \(audio.shortRefLabel(conflict.destination)) (currently '\(dstName)')?")
        }
    }

    private func bankToggle(_ title: String, bank: Int) -> some View {
        let isSelected = audio.selectedBank == bank
        return Button(action: {
            audio.selectedBank = bank
            audio.scheduleAutosave()
        }) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(isSelected ? amber : .gray)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(isSelected ? Color(red: 0.20, green: 0.15, blue: 0.09) : panelDark)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isSelected ? amber : borderDark, lineWidth: 1)
                )
        }
    }

    private func mainLaneCell(chIdx: Int) -> some View {
        let ch = audio.channels[chIdx]
        let ref = AuditionSlotRef(channelIndex: chIdx, slot: .main)
        let mainSlot = ch.slots[AuditionSlot.main.rawValue]
        let isSource = moveSource == ref
        let isMoving = moveSource != nil
        let isFlashing = audio.auditionFlash == ref
        let isSelected = audio.selectedChannelId == chIdx

        return HStack(spacing: 4) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(ch.name)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(mainSlot.hasAudio ? .white : .gray)
                        .lineLimit(1)
                    Text(mainSlot.hasAudio ? "CH \(chIdx + 1) · MAIN" : "CH \(chIdx + 1) · EMPTY")
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundColor(isMoving && !isSource ? amber : .gray)
                }
                Spacer(minLength: 2)
                if mainSlot.hasAudio {
                    MiniWaveformView(
                        bins: mainSlot.primaryWaveformBins,
                        color: Color(hex: ch.colorHex),
                        binStep: 3
                    )
                    .frame(width: 44, height: 22)
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray.opacity(0.7))
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                isSource ? amber.opacity(0.28)
                : (isFlashing ? amber.opacity(0.32) : (isSelected ? Color(red: 0.16, green: 0.14, blue: 0.11) : panelDark))
            )
            .cornerRadius(6)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(
                        isSource ? amber : (isMoving ? amber.opacity(0.55) : (isSelected ? Color(hex: ch.colorHex) : borderDark)),
                        style: StrokeStyle(lineWidth: isSource ? 2 : 1, dash: (isMoving && !isSource) ? [4, 3] : [])
                    )
            )
            .overlay(
                TouchDownOverlay {
                    handleSlotTap(ref, isOccupied: mainSlot.hasAudio)
                }
            )

            if mainSlot.hasAudio && !isMoving {
                Button(action: {
                    moveSource = ref
                }) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.white.opacity(0.8))
                        .frame(width: 24)
                        .frame(maxHeight: .infinity)
                        .background(cardDark)
                        .cornerRadius(5)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(borderDark, lineWidth: 1))
                }
            }
        }
    }

    @ViewBuilder
    private func auditionCard(chIdx: Int, slot: AuditionSlot) -> some View {
        let ch = audio.channels[chIdx]
        let ref = AuditionSlotRef(channelIndex: chIdx, slot: slot)
        let data = ch.slots[slot.rawValue]
        let isSource = moveSource == ref
        let isMoving = moveSource != nil
        let isFlashing = audio.auditionFlash == ref
        let waveColor = Color(hex: ch.colorHex)

        if !data.hasAudio {
            Button(action: {
                handleSlotTap(ref, isOccupied: false)
            }) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(isMoving ? amber.opacity(0.08) : panelDark.opacity(0.75))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(
                                    isMoving ? amber.opacity(0.85) : Color.white.opacity(0.18),
                                    style: StrokeStyle(lineWidth: isMoving ? 1.5 : 1, dash: [5, 4])
                                )
                        )

                    HStack(spacing: 6) {
                        Image(systemName: isMoving ? "arrow.down.to.line" : "plus.circle")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundColor(isMoving ? amber : .gray)
                        if isMoving {
                            Text("MOVE HERE")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(amber)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            ZStack(alignment: .bottomLeading) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(
                            isSource ? amber.opacity(0.22)
                            : (isFlashing ? amber.opacity(0.25) : panelDark)
                        )

                    MiniWaveformView(bins: data.primaryWaveformBins, color: waveColor, binStep: 2)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .opacity(isSource ? 0.55 : 0.92)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(
                            isSource ? amber : (isMoving ? amber.opacity(0.55) : borderDark),
                            style: StrokeStyle(lineWidth: isSource ? 2 : 1, dash: (isMoving && !isSource) ? [4, 3] : [])
                        )
                )
                .overlay(
                    TouchDownOverlay {
                        handleSlotTap(ref, isOccupied: true)
                    }
                )
                .contextMenu {
                    Button {
                        moveSource = ref
                    } label: {
                        Label("Move / Swap Slot", systemImage: "arrow.left.arrow.right")
                    }
                    Button {
                        onRequestImport(ImportTarget(channelIndex: chIdx, slot: slot, layerIndex: 0))
                    } label: {
                        Label("Replace with WAV...", systemImage: "folder")
                    }
                    Button(role: .destructive) {
                        audio.clearSlot(ref)
                    } label: {
                        Label("Clear Slot", systemImage: "trash")
                    }
                }

                Text(slot.label)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.black)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(isSource ? Color.cyan : amber)
                    .cornerRadius(3)
                    .padding(5)
                    .allowsHitTesting(false)

                VStack {
                    HStack {
                        Spacer()
                        Text(data.primarySampleName)
                            .font(.system(size: 8, weight: .medium))
                            .foregroundColor(.white.opacity(0.82))
                            .lineLimit(1)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.black.opacity(0.55))
                            .cornerRadius(3)
                    }
                    .padding(4)
                    Spacer()
                }
                .allowsHitTesting(false)

                if !isMoving {
                    HStack {
                        Spacer()
                        Button(action: {
                            moveSource = ref
                        }) {
                            HStack(spacing: 3) {
                                Text("MOVE")
                                Image(systemName: "arrow.left.arrow.right")
                                    .font(.system(size: 8))
                            }
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(amber)
                            .cornerRadius(4)
                        }
                    }
                    .padding(5)
                } else if isSource {
                    HStack {
                        Spacer()
                        Text("SELECTED")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundColor(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.cyan)
                            .cornerRadius(3)
                    }
                    .padding(5)
                    .allowsHitTesting(false)
                }
            }
        }
    }

    private func handleSlotTap(_ ref: AuditionSlotRef, isOccupied: Bool) {
        if let src = moveSource {
            if src == ref {
                moveSource = nil
            } else if !isOccupied {
                audio.moveSlot(from: src, to: ref)
                moveSource = nil
            } else {
                pendingConflict = MoveConflict(source: src, destination: ref)
                showConflictAlert = true
            }
            return
        }

        if isOccupied {
            audio.triggerChannel(ref.channelIndex, slotOverride: ref.slot)
            if audio.selectedChannelId != ref.channelIndex {
                audio.selectChannel(ref.channelIndex)
            }
        } else {
            DispatchQueue.main.async {
                onRequestImport(ImportTarget(channelIndex: ref.channelIndex, slot: ref.slot, layerIndex: 0))
            }
        }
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
            set: {
                audio.channels[channelIndex].slots[sIdx].autoSplitVelocity = $0
                audio.scheduleAutosave()
            }
        )
        let velVolBinding = Binding<Bool>(
            get: { audio.channels[channelIndex].slots[sIdx].velocityToVolume },
            set: {
                audio.channels[channelIndex].slots[sIdx].velocityToVolume = $0
                audio.scheduleAutosave()
            }
        )
        let testVelBinding = Binding<Double>(
            get: { Double(audio.channels[channelIndex].slots[sIdx].testVelocity) },
            set: {
                audio.channels[channelIndex].slots[sIdx].testVelocity = Int(round($0))
                audio.scheduleAutosave()
            }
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
                        set: { newVal in
                            let currentMax = audio.channels[channelIndex].slots[sIdx].layers[lIdx].velocityMax
                            audio.channels[channelIndex].slots[sIdx].layers[lIdx].velocityMin = min(max(1, newVal), currentMax)
                            audio.scheduleAutosave()
                        }
                    )
                    let maxBinding = Binding<Int>(
                        get: { audio.channels[channelIndex].slots[sIdx].layers[lIdx].velocityMax },
                        set: { newVal in
                            let currentMin = audio.channels[channelIndex].slots[sIdx].layers[lIdx].velocityMin
                            audio.channels[channelIndex].slots[sIdx].layers[lIdx].velocityMax = max(min(127, newVal), currentMin)
                            audio.scheduleAutosave()
                        }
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
                            audio.channels[channelIndex].slots[sIdx].testVelocity = vel
                            audio.triggerChannel(channelIndex, velocity: Float(vel) / 127.0)
                            audio.scheduleAutosave()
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

                    // Isolated spectrum canvas: 60Hz FFT updates do not redraw EQ handles or badges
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

// MARK: - Vertical Fader (CH SUM // L1-4 with 0 dB Unity Tick & Double-Tap Reset)

struct VerticalFaderView: View {
    @Binding var value: Double
    var unityPosition: Double = Double(AudioEngine.unityFaderPosition)
    let amber: Color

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
                DragGesture(minimumDistance: 0).onChanged { drag in
                    let pct = 1.0 - min(max(Double(drag.location.y / h), 0.0), 1.0)
                    value = pct
                }
            )
            .onTapGesture(count: 2) {
                value = unityPosition
            }
        }
    }
}

// MARK: - Zero-Latency Multi-Touch Press Overlay (Fires on Contact)

private struct TouchDownOverlay: UIViewRepresentable {
    let onTouchDown: () -> Void

    func makeUIView(context: Context) -> TouchDownUIView {
        let view = TouchDownUIView()
        view.onTouchDown = onTouchDown
        return view
    }

    func updateUIView(_ uiView: TouchDownUIView, context: Context) {
        uiView.onTouchDown = onTouchDown
    }

    final class TouchDownUIView: UIView {
        var onTouchDown: (() -> Void)?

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
            onTouchDown?()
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