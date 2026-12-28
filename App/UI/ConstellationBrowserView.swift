import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Native iPadOS Folder Picker (Avoids Nested SwiftUI .fileImporter Collision)

private struct FolderDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onDismiss: onDismiss)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        let onDismiss: () -> Void

        init(onPick: @escaping (URL) -> Void, onDismiss: @escaping () -> Void) {
            self.onPick = onPick
            self.onDismiss = onDismiss
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let url = urls.first {
                onPick(url)
            }
            onDismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onDismiss()
        }
    }
}

// MARK: - Full-Screen Sound & Constellation Browser Overlay

private enum BrowserCanvasMode {
    case constellation
    case folderList
}

private enum BrowserSheet: String, Identifiable {
    case folderPicker
    case tagFilters

    var id: String { rawValue }
}

struct ConstellationBrowserView: View {
    @ObservedObject var audio: AudioEngine
    @ObservedObject var library: SampleLibraryManager
    @ObservedObject var previewBus: ConstellationPreviewBus
    let onClose: () -> Void

    @State private var canvasMode: BrowserCanvasMode = .constellation
    @State private var focusedGalaxy: SampleGalaxy? = nil
    @State private var traditionalWildMode: TraditionalWildMode = .all
    @State private var selectedAutoTags: Set<AcousticTag> = []
    @State private var selectedUserTags: Set<String> = []

    // 2-Column Folder Navigator State
    @State private var selectedFolderID: UUID? = nil
    @State private var currentSubpath: String = ""
    @State private var searchText: String = ""

    // Gyroscope Tilt Parallax & Sun Flare Pulse
    @AppStorage("drumba.constellation.gyroParallax") private var gyroParallaxEnabled: Bool = true
    @State private var sunPulseTrigger = UUID()

    @State private var selectedSample: SampleItem? = nil
    @State private var activeSheet: BrowserSheet? = nil

    private var theme: DrumbaThemePalette { DrumbaTheme.current }
    private var panelDark: Color { theme.panelFill }
    private var cardDark: Color { theme.cardFill }
    private var borderDark: Color { theme.panelBorder }
    private var amber: Color { theme.layerAccent }
    private var cyan: Color { theme.allAccent }

    private var chIdx: Int {
        min(max(audio.selectedChannelId, 0), max(0, audio.channels.count - 1))
    }

    private var activeSlot: AuditionSlot {
        audio.globalAuditionSlot
    }

    private var editLayerIdx: Int {
        guard !audio.channels.isEmpty else { return 0 }
        return min(max(audio.channels[chIdx].slots[activeSlot.rawValue].editLayerIndex, 0), AudioEngine.layerCount - 1)
    }

    private var filteredSamples: [SampleItem] {
        library.filteredSamples(
            selectedAutoTags: selectedAutoTags,
            selectedUserTags: selectedUserTags,
            traditionalWild: traditionalWildMode
        )
    }

    private var activeTagCount: Int {
        selectedAutoTags.count + selectedUserTags.count
    }

    var body: some View {
        ZStack {
            Color(red: 0.05, green: 0.055, blue: 0.07)
                .ignoresSafeArea()

            VStack(spacing: 8) {
                topBrowserToolbar

                HStack(spacing: 10) {
                    leftChannelSidebar
                        .frame(width: 184)

                    VStack(spacing: 8) {
                        // Main Canvas Viewport (3D Constellation OR 2-Column Folder Tree)
                        Group {
                            if canvasMode == .constellation {
                                ConstellationStarfieldView(
                                    samples: filteredSamples,
                                    selectedSample: selectedSample,
                                    focusedGalaxy: $focusedGalaxy,
                                    gyroEnabled: gyroParallaxEnabled,
                                    sunPulseTrigger: sunPulseTrigger,
                                    hasLinkedFolders: !library.linkedFolders.isEmpty,
                                    isScanning: library.isScanning,
                                    scanProgress: library.scanProgress,
                                    scanStatusText: library.scanStatusText,
                                    onAuditionSample: { item, force in
                                        selectAndAudition(item, forcePlay: force)
                                    },
                                    onTriggerSunRandom: {
                                        jumpToRandomSample()
                                    },
                                    onRequestLinkFolder: {
                                        activeSheet = .folderPicker
                                    }
                                )
                            } else {
                                BrowserFolderListView(
                                    library: library,
                                    previewBus: previewBus,
                                    baseSamples: filteredSamples,
                                    selectedSample: selectedSample,
                                    selectedFolderID: $selectedFolderID,
                                    currentSubpath: $currentSubpath,
                                    searchText: $searchText,
                                    onSelectSample: { item in
                                        selectAndAudition(item, forcePlay: false)
                                    },
                                    onRequestLinkFolder: {
                                        activeSheet = .folderPicker
                                    }
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .cornerRadius(10)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(borderDark, lineWidth: 1)
                        )

                        // Equal-Height Bottom Cards (Always Visible in Both Constellation & Files Views)
                        HStack(spacing: 10) {
                            layersCard
                            previewAndLoadCard
                        }
                        .frame(height: 204)
                    }
                }
            }
            .padding(10)
        }
        .onAppear {
            library.beginBrowserSession()
            if selectedSample == nil, let first = filteredSamples.first {
                selectedSample = first
            }
        }
        .onDisappear {
            previewBus.stop()
            library.endBrowserSession()
        }
        .onChange(of: library.samples.count) { _, _ in
            if selectedSample == nil, let first = filteredSamples.first {
                selectedSample = first
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .folderPicker:
                FolderDocumentPicker(
                    onPick: { folderURL in
                        library.linkFolder(at: folderURL)
                    },
                    onDismiss: {
                        activeSheet = nil
                    }
                )
                .ignoresSafeArea()

            case .tagFilters:
                QuickTagFilterSheet(
                    library: library,
                    selectedAutoTags: $selectedAutoTags,
                    selectedUserTags: $selectedUserTags,
                    traditionalWild: traditionalWildMode
                )
            }
        }
    }

    // MARK: - Top Toolbar (CONSTELLATION | FILES | TAGS)

    private var topBrowserToolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                Text("DRUM KITS")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(.gray.opacity(0.55))
                    .padding(.horizontal, 12)
                    .frame(height: 30)

                Text("ONE-SHOTS")
                    .font(.system(size: 10.5, weight: .heavy))
                    .foregroundColor(amber)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Color(red: 0.22, green: 0.16, blue: 0.09))
                    .cornerRadius(6)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(amber.opacity(0.85), lineWidth: 1))
            }
            .padding(3)
            .background(panelDark)
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderDark, lineWidth: 1))

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                Button {
                    traditionalWildMode = traditionalWildMode.next
                } label: {
                    Text(traditionalWildMode.rawValue)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(traditionalWildMode == .all ? .white.opacity(0.88) : .black)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(traditionalWildMode == .all ? cardDark : cyan)
                        .cornerRadius(7)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(traditionalWildMode == .all ? borderDark : cyan, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)

                Button {
                    jumpToRandomSample()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "shuffle")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("RANDOM")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(cardDark)
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(filteredSamples.isEmpty)
            }

            // Canvas Toggle: CONSTELLATION | FILES
            HStack(spacing: 4) {
                Button {
                    canvasMode = .constellation
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .bold))
                        Text("CONSTELLATION")
                            .font(.system(size: 10.5, weight: .heavy))
                    }
                    .foregroundColor(canvasMode == .constellation ? amber : .white.opacity(0.75))
                    .padding(.horizontal, 13)
                    .frame(height: 34)
                    .background(canvasMode == .constellation ? Color(red: 0.22, green: 0.16, blue: 0.09) : cardDark)
                    .cornerRadius(7)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(canvasMode == .constellation ? amber : borderDark, lineWidth: canvasMode == .constellation ? 1.3 : 1)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    canvasMode = (canvasMode == .folderList) ? .constellation : .folderList
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("FILES")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundColor(canvasMode == .folderList ? amber : .white.opacity(0.82))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(canvasMode == .folderList ? Color(red: 0.22, green: 0.16, blue: 0.09) : cardDark)
                    .cornerRadius(7)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(canvasMode == .folderList ? amber : borderDark, lineWidth: canvasMode == .folderList ? 1.3 : 1)
                    )
                }
                .buttonStyle(.plain)
            }

            // TAGS Filter Button
            Button {
                activeSheet = .tagFilters
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "tag.fill")
                        .font(.system(size: 10))
                    Text(activeTagCount > 0 ? "TAGS (\(activeTagCount))" : "TAGS")
                        .font(.system(size: 10.5, weight: .bold))
                }
                .foregroundColor(activeTagCount > 0 ? .black : .white.opacity(0.88))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(activeTagCount > 0 ? cyan : cardDark)
                .cornerRadius(7)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(activeTagCount > 0 ? cyan : borderDark, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if let libErr = library.lastLibraryError {
                Text(libErr)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(.red)
                    .lineLimit(1)
                    .frame(maxWidth: 150, alignment: .trailing)
            } else if !library.scanStatusText.isEmpty {
                Text(library.scanStatusText)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(library.isScanning ? amber : .gray)
                    .lineLimit(1)
            }

            Button {
                previewBus.stop()
                onClose()
            } label: {
                Text("DONE")
                    .font(.system(size: 11.5, weight: .heavy))
                    .foregroundColor(.black)
                    .padding(.horizontal, 18)
                    .frame(height: 34)
                    .background(amber)
                    .cornerRadius(7)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(panelDark)
        .cornerRadius(9)
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(borderDark, lineWidth: 1))
    }

    // MARK: - Left Channel Sidebar (MAIN / A / B / C + BANK 1 / 2 + 8 Lanes + Link Folder & Options Wrench)

    private var leftChannelSidebar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(AuditionSlot.allCases) { slot in
                    let isSelected = audio.globalAuditionSlot == slot
                    Button {
                        audio.setGlobalAuditionSlot(slot)
                    } label: {
                        Text(slot.label)
                            .font(.system(size: slot == .main ? 10 : 12, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundColor(isSelected ? .black : .white.opacity(0.85))
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(isSelected ? amber : Color(red: 0.17, green: 0.18, blue: 0.21))
                            .cornerRadius(5)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(isSelected ? amber : borderDark, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(5)
            .background(panelDark)
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderDark, lineWidth: 1))

            HStack(spacing: 4) {
                browserBankButton(title: "BANK 1", bank: 0)
                browserBankButton(title: "BANK 2", bank: 1)
            }

            VStack(spacing: 4) {
                ForEach((audio.selectedBank * 8)..<(audio.selectedBank * 8 + 8), id: \.self) { idx in
                    if idx < audio.channels.count {
                        browserChannelLane(idx: idx)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 5) {
                Button {
                    activeSheet = .folderPicker
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .heavy))
                        Text("Link Folder")
                            .font(.system(size: 11.5, weight: .bold))
                            .lineLimit(1)
                    }
                    .foregroundColor(.white.opacity(0.92))
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .background(cardDark)
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
                }
                .buttonStyle(.plain)

                // Wrench Options Menu: Gyro Parallax, Filename Hints, Rescan & Unlink
                Menu {
                    Section("Constellation Engine") {
                        Button {
                            gyroParallaxEnabled.toggle()
                        } label: {
                            if gyroParallaxEnabled {
                                Label("Gyro Tilt Parallax", systemImage: "checkmark")
                            } else {
                                Text("Gyro Tilt Parallax")
                            }
                        }

                        Button {
                            library.setUseFilenameHints(!library.useFilenameHints)
                        } label: {
                            if library.useFilenameHints {
                                Label("Use Filename & Folder Hints", systemImage: "checkmark")
                            } else {
                                Text("Use Filename & Folder Hints")
                            }
                        }
                    }

                    Divider()

                    if library.linkedFolders.isEmpty {
                        Text("No folders linked")
                    } else {
                        Section("Linked Folders") {
                            ForEach(library.linkedFolders) { folder in
                                Button(role: .destructive) {
                                    if selectedFolderID == folder.id {
                                        selectedFolderID = nil
                                        currentSubpath = ""
                                    }
                                    library.unlinkFolder(id: folder.id)
                                } label: {
                                    Label("Unlink \(folder.displayName) (\(folder.sampleCount))", systemImage: "trash")
                                }
                            }
                        }
                        Divider()
                        Button {
                            library.rescanAllFolders(forceReanalyze: true)
                        } label: {
                            Label("Re-Analyze All Folders", systemImage: "arrow.clockwise")
                        }
                    }
                } label: {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 12))
                        .foregroundColor(.gray)
                        .frame(width: 36, height: 36)
                        .background(cardDark)
                        .cornerRadius(7)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
                }
            }
        }
    }

    private func browserBankButton(title: String, bank: Int) -> some View {
        let isSelected = audio.selectedBank == bank
        return Button {
            audio.selectBank(bank, autoSelectChannel: true)
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundColor(isSelected ? .black : .gray)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(isSelected ? amber : panelDark)
                .cornerRadius(6)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(isSelected ? amber : borderDark, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func browserChannelLane(idx: Int) -> some View {
        let ch = audio.channels[idx]
        let slotData = ch.slots[activeSlot.rawValue]
        let isSelected = audio.selectedChannelId == idx
        let isTriggered = audio.activePads.contains(idx)

        return HStack(spacing: 6) {
            Text("\(idx + 1)")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(isSelected ? amber : .gray)
                .frame(width: 14, alignment: .leading)

            Text(ch.name)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundColor(slotData.activeLayerCount == 0 ? .gray : .white)
                .lineLimit(1)

            Spacer(minLength: 4)

            if isSelected {
                Circle()
                    .fill(amber)
                    .frame(width: 5, height: 5)
            }

            ChannelPadVUMeter(
                meters: audio.meters,
                channelIndex: idx,
                accentColor: ch.isMuted ? Color.gray.opacity(0.4) : Color(hex: ch.colorHex)
            )
            .frame(width: 8, height: 24)
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            isTriggered
                ? amber.opacity(0.28)
                : (isSelected ? Color(red: 0.19, green: 0.15, blue: 0.10) : panelDark)
        )
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isSelected ? amber : borderDark, lineWidth: isSelected ? 1.4 : 1)
        )
        .overlay(
            TouchDownOverlay(
                onTouchDown: {
                    if audio.selectedChannelId != idx {
                        audio.selectChannel(idx)
                    }
                    audio.triggerChannel(idx)
                },
                onTouchUp: {
                    audio.releaseChannel(idx)
                }
            )
        )
    }

    // MARK: - Bottom-Left Card: Active Channel & Slot Layers

    private var layersCard: some View {
        let ch = audio.channels[chIdx]
        let slotData = ch.slots[activeSlot.rawValue]

        return VStack(spacing: 7) {
            HStack {
                Text("\(ch.name) · \(activeSlot.label) LAYERS")
                    .font(.system(size: 11.5, weight: .heavy))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer()

                Text("ALL")
                    .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(cyan)
                    .padding(.horizontal, 12)
                    .frame(height: 26)
                    .background(cyan.opacity(0.16))
                    .cornerRadius(6)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(cyan.opacity(0.8), lineWidth: 1.2))
                    .overlay(
                        TouchDownOverlay {
                            previewBus.stop()
                            audio.triggerAllLayersInSlot(channelIndex: chIdx, slot: activeSlot)
                        }
                    )
            }

            VStack(spacing: 5) {
                ForEach(0..<AudioEngine.layerCount, id: \.self) { lIdx in
                    let layer = slotData.layers[lIdx]
                    let isTarget = (lIdx == editLayerIdx)

                    HStack(spacing: 8) {
                        Text("L\(lIdx + 1)")
                            .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(isTarget ? amber : .gray)
                            .frame(width: 20, alignment: .leading)

                        Text(layer.hasAudio ? layer.sampleName : "Empty")
                            .font(.system(size: 11.5, weight: isTarget ? .bold : .medium))
                            .foregroundColor(layer.hasAudio ? .white : .gray.opacity(0.65))
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if layer.hasAudio {
                            Circle()
                                .fill(isTarget ? amber : Color.white.opacity(0.32))
                                .frame(width: 6, height: 6)
                        } else {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(isTarget ? amber : .gray.opacity(0.6))
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(
                                isTarget
                                    ? Color(red: 0.22, green: 0.16, blue: 0.09)
                                    : (layer.hasAudio ? Color.white.opacity(0.05) : Color.black.opacity(0.24))
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(
                                isTarget ? amber : (layer.hasAudio ? borderDark : borderDark.opacity(0.55)),
                                style: StrokeStyle(lineWidth: isTarget ? 1.4 : 1.0, dash: layer.hasAudio || isTarget ? [] : [4, 3])
                            )
                    )
                    .overlay(
                        TouchDownOverlay {
                            audio.setEditLayerIndex(lIdx, for: chIdx, slot: activeSlot)
                            if layer.hasAudio {
                                previewBus.stop()
                                audio.triggerSpecificLayer(lIdx, channelIndex: chIdx, slot: activeSlot)
                            }
                        }
                    )
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(cardDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
    }

    // MARK: - Bottom-Right Card: PREVIEW & LOAD

    private var previewAndLoadCard: some View {
        let s = previewBus.settings
        let hpfNorm = logNorm(freq: s.hpfFreqHz, minHz: 20.0, maxHz: 18_000.0)
        let lpfNorm = logNorm(freq: s.lpfFreqHz, minHz: 40.0, maxHz: 20_000.0)

        return VStack(spacing: 7) {
            HStack(spacing: 8) {
                Text("PREVIEW & LOAD")
                    .font(.system(size: 11.5, weight: .heavy))
                    .foregroundColor(.white)

                if let sample = selectedSample {
                    Text(sample.displayTitle)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(amber.opacity(0.9))
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    previewBus.resetFlat()
                } label: {
                    Text("FLAT")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(s.hasAnyActiveSetting ? amber : .gray)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(s.hasAnyActiveSetting ? amber.opacity(0.16) : panelDark)
                        .cornerRadius(5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(s.hasAnyActiveSetting ? amber.opacity(0.75) : borderDark, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }

            Button {
                if let sample = selectedSample {
                    selectAndAudition(sample, forcePlay: true)
                }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.wellFill)
                    if let sample = selectedSample {
                        MiniWaveformSpark(bins: sample.waveformBins, color: amber)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                    } else {
                        Text("Select a star or file to preview")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.gray.opacity(0.7))
                    }
                }
                .frame(height: 36)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark.opacity(0.8), lineWidth: 1))
            }
            .buttonStyle(.plain)

            VStack(spacing: 4) {
                previewSliderRow(
                    title: "PITCH",
                    valueText: abs(s.pitchSemitones) < 0.05 ? "0.0 st" : String(format: "%+.1f st", s.pitchSemitones),
                    isHighlighted: s.isPitchActive,
                    value: Double(s.pitchSemitones),
                    range: -12.0...12.0,
                    onChange: { previewBus.setPitch(Float($0)) },
                    onReset: { previewBus.setPitch(0.0) }
                )

                previewSliderRow(
                    title: "HPF",
                    valueText: s.isHpfActive ? formatFreq(s.hpfFreqHz) : "OFF",
                    isHighlighted: s.isHpfActive,
                    value: hpfNorm,
                    range: 0.0...1.0,
                    onChange: { previewBus.setHPF(freqFromLogNorm($0, minHz: 20.0, maxHz: 18_000.0)) },
                    onReset: { previewBus.setHPF(20.0) }
                )

                previewSliderRow(
                    title: "LPF",
                    valueText: s.isLpfActive ? formatFreq(s.lpfFreqHz) : "OFF",
                    isHighlighted: s.isLpfActive,
                    value: lpfNorm,
                    range: 0.0...1.0,
                    onChange: { previewBus.setLPF(freqFromLogNorm($0, minHz: 40.0, maxHz: 20_000.0)) },
                    onReset: { previewBus.setLPF(20_000.0) }
                )
            }

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    Button {
                        previewBus.applySettingsOnLoad = false
                    } label: {
                        Text("RAW")
                            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(!previewBus.applySettingsOnLoad ? .black : .gray)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(!previewBus.applySettingsOnLoad ? Color.white.opacity(0.88) : Color.clear)
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)

                    Button {
                        previewBus.applySettingsOnLoad = true
                    } label: {
                        Text("APPLY SETTINGS")
                            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundColor(previewBus.applySettingsOnLoad ? .black : .gray)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(previewBus.applySettingsOnLoad ? cyan : Color.clear)
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                }
                .padding(2)
                .background(panelDark)
                .cornerRadius(7)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))

                Button {
                    commitSelectedSampleToActiveLayer()
                } label: {
                    Text("LOAD TO L\(editLayerIdx + 1)")
                        .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                        .foregroundColor(selectedSample != nil ? .black : .gray)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(selectedSample != nil ? amber : panelDark)
                        .cornerRadius(7)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(selectedSample != nil ? amber : borderDark, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .disabled(selectedSample == nil)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(cardDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
    }

    private func previewSliderRow(
        title: String,
        valueText: String,
        isHighlighted: Bool,
        value: Double,
        range: ClosedRange<Double>,
        onChange: @escaping (Double) -> Void,
        onReset: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundColor(.gray)
                .frame(width: 38, alignment: .leading)

            DrumbaAccentSlider(
                value: value,
                range: range,
                accentColor: isHighlighted ? amber : Color.gray.opacity(0.7),
                isDisabled: false,
                trackHeight: 5.0,
                thumbSize: 16.0,
                controlHeight: 24.0,
                onChange: onChange,
                onDoubleTapReset: onReset
            )

            Button(action: onReset) {
                Text(valueText)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(isHighlighted ? amber : .white.opacity(0.75))
                    .frame(width: 52, alignment: .trailing)
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Actions & Log Frequency Math

    private func selectAndAudition(_ sample: SampleItem, forcePlay: Bool) {
        selectedSample = sample
        guard let url = library.resolveFileURL(for: sample) else { return }
        previewBus.audition(sample: sample, fileURL: url, forcePlay: forcePlay)
    }

    private func jumpToRandomSample() {
        let basePool = filteredSamples
        let pool: [SampleItem] = {
            if canvasMode == .constellation, let focused = focusedGalaxy {
                let gPool = basePool.filter { $0.galaxy == focused }
                return gPool.isEmpty ? basePool : gPool
            }
            return basePool
        }()
        guard !pool.isEmpty else { return }
        let candidates = pool.count > 1 ? pool.filter { $0.id != selectedSample?.id } : pool
        if let picked = candidates.randomElement() {
            selectAndAudition(picked, forcePlay: true)
            sunPulseTrigger = UUID()
        }
    }

    private func commitSelectedSampleToActiveLayer() {
        guard let sample = selectedSample,
              let url = library.resolveFileURL(for: sample) else {
            audio.reportError("Sample file unavailable—check linked folder.")
            return
        }
        previewBus.stop()
        audio.loadSampleFromBrowser(
            fileURL: url,
            toChannel: chIdx,
            slot: activeSlot,
            layerIndex: editLayerIdx,
            applyPreviewSettings: previewBus.applySettingsOnLoad,
            previewSettings: previewBus.settings
        )
        audio.triggerSpecificLayer(editLayerIdx, channelIndex: chIdx, slot: activeSlot)
    }

    private func logNorm(freq: Float, minHz: Float, maxHz: Float) -> Double {
        let clamped = min(max(Double(freq), Double(minHz)), Double(maxHz))
        return log10(clamped / Double(minHz)) / log10(Double(maxHz) / Double(minHz))
    }

    private func freqFromLogNorm(_ norm: Double, minHz: Float, maxHz: Float) -> Float {
        let t = min(max(norm, 0.0), 1.0)
        return Float(Double(minHz) * pow(Double(maxHz) / Double(minHz), t))
    }

    private func formatFreq(_ hz: Float) -> String {
        if hz >= 1000.0 {
            return String(format: "%.1fkHz", hz / 1000.0)
        }
        return "\(Int(round(hz)))Hz"
    }
}

// MARK: - Quick Tag Filters Sheet (Expanded with Full Custom User Tag Manager Next)

private struct QuickTagFilterSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: SampleLibraryManager
    @Binding var selectedAutoTags: Set<AcousticTag>
    @Binding var selectedUserTags: Set<String>
    let traditionalWild: TraditionalWildMode

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    private var matchCount: Int {
        library.filteredSamples(
            selectedAutoTags: selectedAutoTags,
            selectedUserTags: selectedUserTags,
            traditionalWild: traditionalWild
        ).count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(AcousticTagCategory.allCases) { category in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(category.rawValue)
                                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                .foregroundColor(categoryColor(category))

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                                ForEach(AcousticTag.tags(in: category)) { tag in
                                    let isOn = selectedAutoTags.contains(tag)
                                    Button {
                                        if isOn { selectedAutoTags.remove(tag) }
                                        else { selectedAutoTags.insert(tag) }
                                    } label: {
                                        Text(tag.rawValue)
                                            .font(.system(size: 11.5, weight: .bold))
                                            .foregroundColor(isOn ? .black : .white.opacity(0.88))
                                            .frame(maxWidth: .infinity, minHeight: 32)
                                            .background(isOn ? categoryColor(category) : theme.cardFill)
                                            .cornerRadius(16)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 16)
                                                    .stroke(categoryColor(category).opacity(isOn ? 1.0 : 0.45), lineWidth: 1)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    if !library.customTagCatalog.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("MY TAGS")
                                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                .foregroundColor(theme.layerAccent)

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 8)], spacing: 8) {
                                ForEach(library.customTagCatalog, id: \.self) { tag in
                                    let isOn = selectedUserTags.contains(tag)
                                    Button {
                                        if isOn { selectedUserTags.remove(tag) }
                                        else { selectedUserTags.insert(tag) }
                                    } label: {
                                        Text(tag)
                                            .font(.system(size: 11.5, weight: .bold))
                                            .foregroundColor(isOn ? .black : .white.opacity(0.88))
                                            .frame(maxWidth: .infinity, minHeight: 32)
                                            .background(isOn ? theme.layerAccent : theme.cardFill)
                                            .cornerRadius(16)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 16)
                                                    .stroke(theme.layerAccent.opacity(isOn ? 1.0 : 0.45), lineWidth: 1)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(18)
            }
            .background(Color(red: 0.07, green: 0.075, blue: 0.09))
            .navigationTitle("Tag Filters (\(matchCount) Matches)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear All") {
                        selectedAutoTags.removeAll()
                        selectedUserTags.removeAll()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.bold)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func categoryColor(_ category: AcousticTagCategory) -> Color {
        switch category {
        case .type:       return Color(red: 0.85, green: 0.38, blue: 0.96)
        case .timbre:     return theme.allAccent
        case .processing: return Color(red: 0.34, green: 0.64, blue: 1.00)
        }
    }
}