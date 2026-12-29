import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct FolderDocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onDismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick, onDismiss: onDismiss) }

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
            if let url = urls.first { onPick(url) }
            onDismiss()
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { onDismiss() }
    }
}

private enum BrowserCanvasMode {
    case constellation
    case folderList
}

private enum BrowserSheet: Identifiable {
    case folderPicker
    case tagManager
    case quickTagSample(UUID)
    case kitTagManager
    case quickTagKit(String)
    case saveKit
    case diagnostics

    var id: String {
        switch self {
        case .folderPicker:             return "folderPicker"
        case .tagManager:               return "tagManager"
        case .quickTagSample(let uid):  return "quickTag-\(uid.uuidString)"
        case .kitTagManager:            return "kitTagManager"
        case .quickTagKit(let name):    return "quickTagKit-\(name)"
        case .saveKit:                  return "saveKit"
        case .diagnostics:              return "diagnostics"
        }
    }
}

struct ConstellationBrowserView: View {
    @ObservedObject var audio: AudioEngine
    @ObservedObject var library: SampleLibraryManager
    @ObservedObject var previewBus: ConstellationPreviewBus
    @Binding var activeTab: BrowserLibraryTab
    let onClose: () -> Void

    @State private var canvasMode: BrowserCanvasMode = .constellation
    @State private var focusedGalaxy: SampleGalaxy? = nil
    @State private var selectedAutoTags: Set<AcousticTag> = []
    @State private var selectedUserTags: Set<String> = []

    @State private var selectedFolderID: UUID? = nil
    @State private var currentSubpath: String = ""
    @State private var searchText: String = ""

    // Drum Kits Constellation, Inspect & Native Files state
    @State private var selectedKit: SavedKitSummary? = nil
    @State private var inspectedKit: SavedKitSummary? = nil
    @State private var inspectedKitState: KitState? = nil
    @State private var selectedInspectChannel: Int = 0
    @State private var selectedKitTags: Set<String> = []
    @State private var kitSearchText: String = ""
    @State private var kitRandomPulseTrigger = UUID()

    @AppStorage("drumba.constellation.gyroParallax") private var gyroParallaxEnabled: Bool = true
    @AppStorage("drumba.constellation.viewStyle") private var viewStyleRaw: String = ConstellationViewStyle.pixel.rawValue

    @State private var sunPulseTrigger = UUID()
    @State private var selectedSample: SampleItem? = nil
    @State private var activeSheet: BrowserSheet? = nil

    private var viewStyleBinding: Binding<ConstellationViewStyle> {
        Binding(
            get: { ConstellationViewStyle(rawValue: viewStyleRaw) ?? .pixel },
            set: { viewStyleRaw = $0.rawValue }
        )
    }

    private var theme: DrumbaThemePalette { DrumbaTheme.current }
    private var panelDark: Color { theme.panelFill }
    private var cardDark: Color { theme.cardFill }
    private var borderDark: Color { theme.panelBorder }
    private var amber: Color { theme.layerAccent }
    private var cyan: Color { theme.allAccent }

    private var chIdx: Int { min(max(audio.selectedChannelId, 0), max(0, audio.channels.count - 1)) }
    private var activeSlot: AuditionSlot { audio.globalAuditionSlot }
    private var editLayerIdx: Int {
        guard !audio.channels.isEmpty else { return 0 }
        return min(max(audio.channels[chIdx].slots[activeSlot.rawValue].editLayerIndex, 0), AudioEngine.layerCount - 1)
    }

    private var filteredSamples: [SampleItem] {
        library.filteredSamples(
            selectedAutoTags: selectedAutoTags,
            selectedUserTags: selectedUserTags,
            traditionalWild: .all
        )
    }

    private var filteredKits: [SavedKitSummary] {
        let query = kitSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return audio.savedKitSummaries.filter { kit in
            if !selectedKitTags.isEmpty && !selectedKitTags.isSubset(of: Set(kit.userTags)) {
                return false
            }
            if !query.isEmpty {
                let mName = kit.name.lowercased().contains(query)
                let mTag = kit.userTags.contains { $0.lowercased().contains(query) }
                if !mName && !mTag { return false }
            }
            return true
        }
    }

    private var activeTagCount: Int {
        activeTab == .oneShots
            ? (selectedAutoTags.count + selectedUserTags.count)
            : selectedKitTags.count
    }

    var body: some View {
        ZStack {
            Color(red: 0.05, green: 0.055, blue: 0.07).ignoresSafeArea()

            VStack(spacing: 8) {
                topBrowserToolbar

                HStack(spacing: 10) {
                    leftChannelSidebar.frame(width: 184)

                    VStack(spacing: 8) {
                        Group {
                            if activeTab == .oneShots {
                                if canvasMode == .constellation {
                                    ConstellationStarfieldView(
                                        samples: filteredSamples,
                                        libraryRevision: library.libraryRevision,
                                        selectedSample: selectedSample,
                                        focusedGalaxy: $focusedGalaxy,
                                        viewStyle: viewStyleBinding,
                                        gyroEnabled: gyroParallaxEnabled,
                                        sunPulseTrigger: sunPulseTrigger,
                                        hasLinkedFolders: !library.linkedFolders.isEmpty,
                                        isScanning: library.isScanning,
                                        scanProgress: library.scanProgress,
                                        scanStatusText: library.scanStatusText,
                                        onAuditionSample: { item, force in selectAndAudition(item, forcePlay: force) },
                                        onTriggerSunRandom: { jumpToRandomOneShot() },
                                        onRequestLinkFolder: { activeSheet = .folderPicker }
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
                                        onSelectSample: { item in selectAndAudition(item, forcePlay: false) },
                                        onMoveSample: { item, target in moveSample(item, to: target) },
                                        onRequestQuickTag: { item in activeSheet = .quickTagSample(item.id) },
                                        onRequestLinkFolder: { activeSheet = .folderPicker }
                                    )
                                }
                            } else {
                                if canvasMode == .constellation {
                                    DrumKitConstellationView(
                                        kits: filteredKits,
                                        totalSavedKitCount: audio.savedKitSummaries.count,
                                        selectedKit: selectedKit,
                                        inspectedKit: inspectedKit,
                                        inspectedKitState: inspectedKitState,
                                        selectedInspectChannel: selectedInspectChannel,
                                        viewStyle: viewStyleBinding,
                                        gyroEnabled: gyroParallaxEnabled,
                                        randomPulseTrigger: kitRandomPulseTrigger,
                                        onSelectKit: { kit in selectedKit = kit },
                                        onEnterInspect: { kit in enterKitInspect(kit) },
                                        onExitInspect: { exitKitInspect() },
                                        onSelectAndAuditionChannel: { ch in selectAndAuditionInspectChannel(ch) },
                                        onRequestSaveKit: { activeSheet = .saveKit }
                                    )
                                } else {
                                    DrumKitFilesListView(
                                        kits: filteredKits,
                                        totalSavedKitCount: audio.savedKitSummaries.count,
                                        selectedKit: selectedKit,
                                        currentLoadedKitName: audio.currentKitName,
                                        searchText: $kitSearchText,
                                        onSelectKit: { kit in selectedKit = kit },
                                        onInspectKit: { kit in
                                            canvasMode = .constellation
                                            enterKitInspect(kit)
                                        },
                                        onLoadKit: { kit in
                                            previewBus.stop()
                                            audio.loadKit(named: kit.name)
                                        },
                                        onQuickTagKit: { kit in activeSheet = .quickTagKit(kit.name) },
                                        onDeleteKit: { kit in deleteSavedKit(kit) },
                                        onRequestSaveKit: { activeSheet = .saveKit }
                                    )
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .cornerRadius(10)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))

                        HStack(spacing: 10) {
                            layersCard
                            if activeTab == .oneShots {
                                previewAndLoadCard
                            } else {
                                drumKitPreviewAndLoadCard
                            }
                        }
                        .frame(height: 204)
                    }
                }
            }
            .padding(10)
        }
        .onAppear {
            library.beginBrowserSession()
            audio.refreshSavedKitList()
            if selectedSample == nil, let first = filteredSamples.first { selectedSample = first }
            if selectedKit == nil, let firstKit = filteredKits.first { selectedKit = firstKit }
        }
        .onDisappear {
            previewBus.stop()
            library.endBrowserSession()
        }
        .onChange(of: activeTab) { _, newTab in
            previewBus.stop()
            if newTab == .drumKits {
                audio.refreshSavedKitList()
                if selectedKit == nil, let first = filteredKits.first {
                    selectedKit = first
                }
            }
        }
        .onChange(of: library.libraryRevision) { _, _ in
            if let current = selectedSample,
               let refreshed = library.samples.first(where: { $0.id == current.id }) {
                selectedSample = refreshed
            } else if selectedSample == nil, let first = filteredSamples.first {
                selectedSample = first
            }
        }
        .onChange(of: audio.savedKitSummaries) { _, updated in
            if let sel = selectedKit {
                selectedKit = updated.first(where: { $0.name == sel.name }) ?? filteredKits.first
            } else {
                selectedKit = filteredKits.first
            }
            if let insp = inspectedKit {
                if let refreshed = updated.first(where: { $0.name == insp.name }) {
                    inspectedKit = refreshed
                } else {
                    exitKitInspect()
                }
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .folderPicker:
                FolderDocumentPicker(onPick: { library.linkFolder(at: $0) }, onDismiss: { activeSheet = nil }).ignoresSafeArea()
            case .tagManager:
                TagFilterAndManagerSheet(
                    library: library,
                    selectedAutoTags: $selectedAutoTags,
                    selectedUserTags: $selectedUserTags
                )
            case .quickTagSample(let sampleID):
                SampleQuickTagSheet(library: library, sampleID: sampleID)
            case .kitTagManager:
                KitTagFilterAndManagerSheet(
                    audio: audio,
                    selectedKitTags: $selectedKitTags
                )
            case .quickTagKit(let kitName):
                KitQuickTagSheet(audio: audio, kitName: kitName)
            case .saveKit:
                SaveKitWithTagsSheet(audio: audio, amber: amber)
            case .diagnostics:
                CrashDiagnosticsSheet(library: library, audio: audio)
            }
        }
    }

    // MARK: - Top Toolbar (DRUM KITS | ONE-SHOTS · Floating STORE Island · RANDOM | CONSTELLATION | FILES | TAGS · DONE)

    private var topBrowserToolbar: some View {
        let isRandomDisabled = activeTab == .oneShots
            ? filteredSamples.isEmpty
            : (inspectedKit == nil && filteredKits.isEmpty)

        return HStack(spacing: 8) {
            // Left: Active Library Mode Switcher
            HStack(spacing: 2) {
                libraryTabButton(.drumKits)
                libraryTabButton(.oneShots)
            }
            .padding(3)
            .background(panelDark)
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderDark, lineWidth: 1))

            Spacer(minLength: 10)

            // Isolated Floating STORE Island Button (Between ONE-SHOTS and RANDOM)
            Button {
                audio.notifyStatus("Black Hole Store — coming soon")
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "circle.circle.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(amber)
                    Text("STORE")
                        .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                        .tracking(0.8)
                        .foregroundColor(.white.opacity(0.92))
                }
                .padding(.horizontal, 13)
                .frame(height: 34)
                .background(Color(red: 0.14, green: 0.12, blue: 0.10))
                .cornerRadius(17)
                .overlay(
                    RoundedRectangle(cornerRadius: 17)
                        .stroke(amber.opacity(0.65), lineWidth: 1.1)
                )
            }
            .buttonStyle(.plain)

            Spacer(minLength: 10)

            // Centered Navigation Cluster
            HStack(spacing: 5) {
                Button { jumpToRandom() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "shuffle").font(.system(size: 10.5, weight: .bold))
                        Text("RANDOM").font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(cardDark)
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isRandomDisabled)

                Button { canvasMode = .constellation } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles").font(.system(size: 11, weight: .bold))
                        Text("CONSTELLATION").font(.system(size: 10.5, weight: .heavy))
                    }
                    .foregroundColor(canvasMode == .constellation ? amber : .white.opacity(0.75))
                    .padding(.horizontal, 13)
                    .frame(height: 34)
                    .background(canvasMode == .constellation ? Color(red: 0.22, green: 0.16, blue: 0.09) : cardDark)
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(canvasMode == .constellation ? amber : borderDark, lineWidth: canvasMode == .constellation ? 1.3 : 1))
                }
                .buttonStyle(.plain)

                Button { canvasMode = (canvasMode == .folderList) ? .constellation : .folderList } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder.fill").font(.system(size: 11.5, weight: .semibold))
                        Text("FILES").font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundColor(canvasMode == .folderList ? amber : .white.opacity(0.82))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(canvasMode == .folderList ? Color(red: 0.22, green: 0.16, blue: 0.09) : cardDark)
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(canvasMode == .folderList ? amber : borderDark, lineWidth: canvasMode == .folderList ? 1.3 : 1))
                }
                .buttonStyle(.plain)

                Button {
                    activeSheet = (activeTab == .oneShots) ? .tagManager : .kitTagManager
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "tag.fill").font(.system(size: 10))
                        Text(activeTagCount > 0 ? "TAGS (\(activeTagCount))" : "TAGS").font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundColor(activeTagCount > 0 ? .black : .white.opacity(0.88))
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(activeTagCount > 0 ? cyan : cardDark)
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(activeTagCount > 0 ? cyan : borderDark, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 8)

            // Status / Errors + DONE
            if let libErr = library.lastLibraryError, activeTab == .oneShots {
                Text(libErr).font(.system(size: 9.5, weight: .semibold)).foregroundColor(.red).lineLimit(1).frame(maxWidth: 140, alignment: .trailing)
            } else if let msg = audio.statusMessage {
                Text(msg).font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundColor(.green).lineLimit(1).frame(maxWidth: 140, alignment: .trailing)
            } else if activeTab == .oneShots, !library.scanStatusText.isEmpty {
                Text(library.scanStatusText).font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundColor(library.isScanning ? amber : .gray).lineLimit(1)
            } else if activeTab == .drumKits {
                Text("\(filteredKits.count) kits").font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundColor(.gray).lineLimit(1)
            }

            Button { previewBus.stop(); onClose() } label: {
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

    private func libraryTabButton(_ tab: BrowserLibraryTab) -> some View {
        let isActive = (activeTab == tab)
        return Button {
            activeTab = tab
        } label: {
            Text(tab.rawValue)
                .font(.system(size: 10.5, weight: isActive ? .heavy : .bold))
                .foregroundColor(isActive ? amber : .white.opacity(0.65))
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(isActive ? Color(red: 0.22, green: 0.16, blue: 0.09) : Color.clear)
                .cornerRadius(6)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(isActive ? amber.opacity(0.85) : Color.clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Left Channel Sidebar

    private var leftChannelSidebar: some View {
        let externalFolders = library.linkedFolders.filter { !SampleLibraryManager.isInternalFolder($0.id) }

        return VStack(spacing: 6) {
            HStack(spacing: 4) {
                ForEach(AuditionSlot.allCases) { slot in
                    let isSelected = audio.globalAuditionSlot == slot
                    Button { audio.setGlobalAuditionSlot(slot) } label: {
                        Text(slot.label)
                            .font(.system(size: slot == .main ? 10 : 12, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundColor(isSelected ? .black : .white.opacity(0.85))
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .background(isSelected ? amber : Color(red: 0.17, green: 0.18, blue: 0.21))
                            .cornerRadius(5)
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(isSelected ? amber : borderDark, lineWidth: 1))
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
                    if idx < audio.channels.count { browserChannelLane(idx: idx) }
                }
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 5) {
                if activeTab == .oneShots {
                    Button { activeSheet = .folderPicker } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus").font(.system(size: 11, weight: .heavy))
                            Text("Link Folder").font(.system(size: 11.5, weight: .bold)).lineLimit(1)
                        }
                        .foregroundColor(.white.opacity(0.92))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(cardDark)
                        .cornerRadius(7)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button { activeSheet = .saveKit } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.down").font(.system(size: 11, weight: .heavy))
                            Text("Save Kit").font(.system(size: 11.5, weight: .bold)).lineLimit(1)
                        }
                        .foregroundColor(.white.opacity(0.92))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(cardDark)
                        .cornerRadius(7)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                Menu {
                    Section("Constellation") {
                        Button { gyroParallaxEnabled.toggle() } label: {
                            if gyroParallaxEnabled { Label("Gyro Tilt Parallax", systemImage: "checkmark") }
                            else { Text("Gyro Tilt Parallax") }
                        }

                        if activeTab == .oneShots {
                            Button { library.setUseFilenameHints(!library.useFilenameHints) } label: {
                                if library.useFilenameHints { Label("Use Filename Hints", systemImage: "checkmark") }
                                else { Text("Use Filename Hints") }
                            }
                        }
                    }

                    Section("Safety & Diagnostics") {
                        Button {
                            activeSheet = .diagnostics
                        } label: {
                            Label("Diagnostics & Crash Logs", systemImage: "shield.lefthalf.filled")
                        }
                    }

                    if activeTab == .oneShots {
                        Divider()
                        if externalFolders.isEmpty {
                            Text("No external folders linked")
                        } else {
                            Section("Linked Folders") {
                                ForEach(externalFolders) { folder in
                                    Button(role: .destructive) {
                                        if selectedFolderID == folder.id {
                                            selectedFolderID = nil
                                            currentSubpath = ""
                                        }
                                        library.unlinkFolder(id: folder.id)
                                    } label: { Label("Unlink \(folder.displayName) (\(folder.sampleCount))", systemImage: "trash") }
                                }
                            }
                        }
                        if !library.linkedFolders.isEmpty {
                            Divider()
                            Button { library.rescanAllFolders(forceReanalyze: true) } label: { Label("Re-Analyze All Folders", systemImage: "arrow.clockwise") }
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
        return Button { audio.selectBank(bank, autoSelectChannel: true) } label: {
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
            Text("\(idx + 1)").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundColor(isSelected ? amber : .gray).frame(width: 14, alignment: .leading)
            Text(ch.name).font(.system(size: 11.5, weight: .bold)).foregroundColor(slotData.activeLayerCount == 0 ? .gray : .white).lineLimit(1)
            Spacer(minLength: 4)
            if isSelected { Circle().fill(amber).frame(width: 5, height: 5) }

            ChannelPadVUMeter(meters: audio.meters, channelIndex: idx, accentColor: ch.isMuted ? Color.gray.opacity(0.4) : Color(hex: ch.colorHex))
                .frame(width: 8, height: 24)
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isTriggered ? amber.opacity(0.28) : (isSelected ? Color(red: 0.19, green: 0.15, blue: 0.10) : panelDark))
        .cornerRadius(6)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(isSelected ? amber : borderDark, lineWidth: isSelected ? 1.4 : 1))
        .overlay(TouchDownOverlay(onTouchDown: {
            if audio.selectedChannelId != idx { audio.selectChannel(idx) }
            audio.triggerChannel(idx)
        }, onTouchUp: { audio.releaseChannel(idx) }))
    }

    // MARK: - Bottom-Left Card: Active Channel Layers

    private var layersCard: some View {
        let ch = audio.channels[chIdx]
        let slotData = ch.slots[activeSlot.rawValue]

        return VStack(spacing: 7) {
            HStack {
                Text("\(ch.name) · \(activeSlot.label) LAYERS").font(.system(size: 11.5, weight: .heavy)).foregroundColor(.white).lineLimit(1)
                Spacer()
                Text("ALL")
                    .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(cyan)
                    .padding(.horizontal, 12)
                    .frame(height: 26)
                    .background(cyan.opacity(0.16))
                    .cornerRadius(6)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(cyan.opacity(0.8), lineWidth: 1.2))
                    .overlay(TouchDownOverlay {
                        previewBus.stop()
                        audio.triggerAllLayersInSlot(channelIndex: chIdx, slot: activeSlot)
                    })
            }

            VStack(spacing: 5) {
                ForEach(0..<AudioEngine.layerCount, id: \.self) { lIdx in
                    let layer = slotData.layers[lIdx]
                    let isTarget = (lIdx == editLayerIdx)

                    HStack(spacing: 8) {
                        Text("L\(lIdx + 1)").font(.system(size: 10.5, weight: .heavy, design: .monospaced)).foregroundColor(isTarget ? amber : .gray).frame(width: 20, alignment: .leading)
                        Text(layer.hasAudio ? layer.sampleName : "Empty").font(.system(size: 11.5, weight: isTarget ? .bold : .medium)).foregroundColor(layer.hasAudio ? .white : .gray.opacity(0.65)).lineLimit(1)
                        Spacer(minLength: 4)
                        if layer.hasAudio { Circle().fill(isTarget ? amber : Color.white.opacity(0.32)).frame(width: 6, height: 6) }
                        else { Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundColor(isTarget ? amber : .gray.opacity(0.6)) }
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isTarget ? Color(red: 0.22, green: 0.16, blue: 0.09) : (layer.hasAudio ? Color.white.opacity(0.05) : Color.black.opacity(0.24))))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(isTarget ? amber : (layer.hasAudio ? borderDark : borderDark.opacity(0.55)), style: StrokeStyle(lineWidth: isTarget ? 1.4 : 1.0, dash: layer.hasAudio || isTarget ? [] : [4, 3])))
                    .overlay(TouchDownOverlay {
                        audio.setEditLayerIndex(lIdx, for: chIdx, slot: activeSlot)
                        if layer.hasAudio {
                            previewBus.stop()
                            audio.triggerSpecificLayer(lIdx, channelIndex: chIdx, slot: activeSlot)
                        }
                    })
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

    // MARK: - Bottom-Right Card (One-Shots Mode): Preview & Load

    private var previewAndLoadCard: some View {
        let s = previewBus.settings
        let hpfNorm = logNorm(freq: s.hpfFreqHz, minHz: 20.0, maxHz: 18_000.0)
        let lpfNorm = logNorm(freq: s.lpfFreqHz, minHz: 40.0, maxHz: 20_000.0)

        return VStack(spacing: 7) {
            HStack(spacing: 5) {
                Text("PREVIEW & LOAD").font(.system(size: 11, weight: .heavy)).foregroundColor(.white).lineLimit(1)
                if let sample = selectedSample {
                    Text(sample.displayTitle)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(amber.opacity(0.9))
                        .lineLimit(1)
                }
                Spacer(minLength: 2)

                if let sample = selectedSample {
                    Button {
                        activeSheet = .quickTagSample(sample.id)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "tag.fill").font(.system(size: 8.5, weight: .bold))
                            Text(sample.userTags.isEmpty ? "+TAG" : "TAG(\(sample.userTags.count))")
                                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        }
                        .foregroundColor(sample.userTags.isEmpty ? .white.opacity(0.8) : .black)
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                        .background(sample.userTags.isEmpty ? panelDark : amber)
                        .cornerRadius(5)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(sample.userTags.isEmpty ? borderDark : amber, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Menu {
                        Section("Move \"\(sample.displayTitle)\" to Galaxy") {
                            ForEach(SampleGalaxy.allCases) { target in
                                Button {
                                    moveSample(sample, to: target)
                                } label: {
                                    if sample.galaxy == target {
                                        Label(target.displayTitle, systemImage: "checkmark")
                                    } else {
                                        Text(target.displayTitle)
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.left.arrow.right").font(.system(size: 8, weight: .bold))
                            Text(sample.galaxy.shortPickerLabel).font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                            Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                        }
                        .foregroundColor(sample.galaxy.midColor)
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                        .background(sample.galaxy.midColor.opacity(0.14))
                        .cornerRadius(5)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(sample.galaxy.midColor.opacity(0.65), lineWidth: 1))
                    }
                }

                Button { previewBus.resetFlat() } label: {
                    Text("FLAT")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(s.hasAnyActiveSetting ? amber : .gray)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(s.hasAnyActiveSetting ? amber.opacity(0.16) : panelDark)
                        .cornerRadius(5)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(s.hasAnyActiveSetting ? amber.opacity(0.75) : borderDark, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            Button {
                if let sample = selectedSample { selectAndAudition(sample, forcePlay: true) }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.wellFill)
                    if let sample = selectedSample { MiniWaveformSpark(bins: sample.waveformBins, color: amber).padding(.horizontal, 6).padding(.vertical, 3) }
                    else { Text("Select a star or file to preview").font(.system(size: 10, design: .monospaced)).foregroundColor(.gray.opacity(0.7)) }
                }
                .frame(height: 36)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark.opacity(0.8), lineWidth: 1))
            }
            .buttonStyle(.plain)

            VStack(spacing: 4) {
                previewSliderRow(title: "PITCH", valueText: abs(s.pitchSemitones) < 0.05 ? "0.0 st" : String(format: "%+.1f st", s.pitchSemitones), isHighlighted: s.isPitchActive, value: Double(s.pitchSemitones), range: -12.0...12.0, onChange: { previewBus.setPitch(Float($0)) }, onReset: { previewBus.setPitch(0.0) })
                previewSliderRow(title: "HPF", valueText: s.isHpfActive ? formatFreq(s.hpfFreqHz) : "OFF", isHighlighted: s.isHpfActive, value: hpfNorm, range: 0.0...1.0, onChange: { previewBus.setHPF(freqFromLogNorm($0, minHz: 20.0, maxHz: 18_000.0)) }, onReset: { previewBus.setHPF(20.0) })
                previewSliderRow(title: "LPF", valueText: s.isLpfActive ? formatFreq(s.lpfFreqHz) : "OFF", isHighlighted: s.isLpfActive, value: lpfNorm, range: 0.0...1.0, onChange: { previewBus.setLPF(freqFromLogNorm($0, minHz: 40.0, maxHz: 20_000.0)) }, onReset: { previewBus.setLPF(20_000.0) })
            }

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    Button { previewBus.applySettingsOnLoad = false } label: {
                        Text("RAW").font(.system(size: 9.5, weight: .heavy, design: .monospaced)).foregroundColor(!previewBus.applySettingsOnLoad ? .black : .gray).padding(.horizontal, 10).frame(height: 30).background(!previewBus.applySettingsOnLoad ? Color.white.opacity(0.88) : Color.clear).cornerRadius(5)
                    }.buttonStyle(.plain)
                    Button { previewBus.applySettingsOnLoad = true } label: {
                        Text("APPLY SETTINGS").font(.system(size: 9.5, weight: .heavy, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.8).foregroundColor(previewBus.applySettingsOnLoad ? .black : .gray).padding(.horizontal, 10).frame(height: 30).background(previewBus.applySettingsOnLoad ? cyan : Color.clear).cornerRadius(5)
                    }.buttonStyle(.plain)
                }
                .padding(2)
                .background(panelDark)
                .cornerRadius(7)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))

                Button { commitSelectedSampleToActiveLayer() } label: {
                    Text("LOAD TO L\(editLayerIdx + 1)")
                        .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                        .foregroundColor(selectedSample != nil ? .black : .gray)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(selectedSample != nil ? amber : panelDark)
                        .cornerRadius(7)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(selectedSample != nil ? amber : borderDark, lineWidth: 1))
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

    // MARK: - Bottom-Right Card (Drum Kits Mode): Milky Way Preview / 16-CH Inspect & Swap

    private var drumKitPreviewAndLoadCard: some View {
        let activeKit = inspectedKit ?? selectedKit

        return VStack(spacing: 8) {
            if let kit = inspectedKit, let state = inspectedKitState {
                let srcChName = selectedInspectChannel < kit.channelNames.count ? kit.channelNames[selectedInspectChannel] : "CH \(selectedInspectChannel + 1)"
                let savedCh = state.channels.first(where: { $0.id == selectedInspectChannel })
                let mainLayers = savedCh?.auditionSlots.first?.layers ?? []
                let activeLayerNames = mainLayers.filter {
                    $0.isEnabled && ($0.relativeSampleFile != nil || $0.syntheticStarterIndex != nil || $0.isSyntheticStarter)
                }.map(\.sampleName)
                let targetChName = audio.channels[chIdx].name

                // Inspect Header
                HStack(spacing: 6) {
                    Button { exitKitInspect() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left").font(.system(size: 9, weight: .heavy))
                            Text("KITS").font(.system(size: 9, weight: .heavy, design: .monospaced))
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(amber)
                        .cornerRadius(5)
                    }
                    .buttonStyle(.plain)

                    Text("\(kit.name)")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Button {
                        audio.auditionSavedKitChannel(kitState: state, sourceChannelIndex: selectedInspectChannel)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "play.fill").font(.system(size: 8.5))
                            Text("AUDITION").font(.system(size: 9, weight: .heavy, design: .monospaced))
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(cyan)
                        .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .disabled(activeLayerNames.isEmpty)
                }

                // Selected Channel Star Details + 16-Channel Quick Tap Grid
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("STAR CH \(selectedInspectChannel + 1): \(srcChName)")
                            .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(amber)
                            .lineLimit(1)
                        Spacer()
                        Text(activeLayerNames.isEmpty ? "Empty" : "\(activeLayerNames.count) Layer\(activeLayerNames.count == 1 ? "" : "s")")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.gray)
                    }

                    Text(activeLayerNames.isEmpty ? "No audio loaded on this channel." : activeLayerNames.joined(separator: "  ·  "))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(.white.opacity(0.75))
                        .lineLimit(1)

                    VStack(spacing: 4) {
                        inspectChannelStripRow(range: 0..<8, kit: kit)
                        inspectChannelStripRow(range: 8..<16, kit: kit)
                    }
                }
                .padding(8)
                .background(panelDark)
                .cornerRadius(7)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    Button {
                        audio.swapChannelFromSavedKit(
                            kitState: state,
                            sourceChannelIndex: selectedInspectChannel,
                            toTargetChannel: chIdx,
                            targetSlot: activeSlot
                        )
                    } label: {
                        Text("SWAP → CH \(chIdx + 1) \(targetChName) [\(activeSlot.label)]")
                            .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .foregroundColor(activeLayerNames.isEmpty ? .gray : .black)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .padding(.horizontal, 8)
                            .background(activeLayerNames.isEmpty ? panelDark : cyan)
                            .cornerRadius(7)
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(activeLayerNames.isEmpty ? borderDark : cyan, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(activeLayerNames.isEmpty)

                    Button {
                        previewBus.stop()
                        audio.loadKit(named: kit.name)
                    } label: {
                        Text("LOAD FULL KIT")
                            .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                            .foregroundColor(.black)
                            .padding(.horizontal, 14)
                            .frame(minHeight: 34)
                            .background(amber)
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                }
            } else if let kit = activeKit {
                // Macro Drum Kit Preview Card
                HStack(spacing: 6) {
                    Circle()
                        .fill(MilkyWayPalette.color(for: kit.colorIndex))
                        .frame(width: 9, height: 9)
                    Text("DRUM KIT PREVIEW")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundColor(.white)
                    Spacer(minLength: 4)

                    Button {
                        activeSheet = .quickTagKit(kit.name)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "tag.fill").font(.system(size: 8.5, weight: .bold))
                            Text(kit.userTags.isEmpty ? "+TAG" : "TAG(\(kit.userTags.count))")
                                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        }
                        .foregroundColor(kit.userTags.isEmpty ? .white.opacity(0.8) : .black)
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(kit.userTags.isEmpty ? panelDark : amber)
                        .cornerRadius(5)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(kit.userTags.isEmpty ? borderDark : amber, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(kit.name)
                            .font(.system(size: 14, weight: .heavy))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Spacer()
                        Text("\(kit.activeChannelCount) / 16 CH ACTIVE")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(MilkyWayPalette.color(for: kit.colorIndex))
                    }

                    if kit.userTags.isEmpty {
                        Text("No custom kit tags yet — tap +TAG to organize by genre or vibe.")
                            .font(.system(size: 10))
                            .foregroundColor(.gray)
                            .lineLimit(1)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(kit.userTags, id: \.self) { tag in
                                    Text(tag)
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundColor(amber)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(amber.opacity(0.16))
                                        .cornerRadius(4)
                                }
                            }
                        }
                    }

                    Text("Saved \(kit.savedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(.gray.opacity(0.85))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(panelDark)
                .cornerRadius(7)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    Button {
                        canvasMode = .constellation
                        enterKitInspect(kit)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "scope").font(.system(size: 11, weight: .bold))
                            Text("INSPECT 16 CH").font(.system(size: 11, weight: .heavy, design: .rounded))
                        }
                        .foregroundColor(amber)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(Color(red: 0.22, green: 0.16, blue: 0.09))
                        .cornerRadius(7)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(amber.opacity(0.85), lineWidth: 1.2))
                    }
                    .buttonStyle(.plain)

                    Button {
                        previewBus.stop()
                        audio.loadKit(named: kit.name)
                    } label: {
                        Text("LOAD FULL KIT")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(amber)
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    Text("No Saved Drum Kit Selected")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white.opacity(0.85))
                    Text("Save your current kit or tap any Milky Way galaxy to inspect its 16 channels.")
                        .font(.system(size: 10.5))
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.center)
                    Button { activeSheet = .saveKit } label: {
                        Text("Save Current Kit")
                            .font(.system(size: 11, weight: .heavy))
                            .foregroundColor(.black)
                            .padding(.horizontal, 16)
                            .frame(height: 32)
                            .background(amber)
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(cardDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
    }

    private func inspectChannelStripRow(range: Range<Int>, kit: SavedKitSummary) -> some View {
        HStack(spacing: 3) {
            ForEach(range, id: \.self) { idx in
                let isSel = (idx == selectedInspectChannel)
                let hasAudio = idx < kit.channelHasAudio.count ? kit.channelHasAudio[idx] : false
                Button {
                    selectAndAuditionInspectChannel(idx)
                } label: {
                    Text("\(idx + 1)")
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .foregroundColor(isSel ? .black : (hasAudio ? .white.opacity(0.88) : .gray.opacity(0.45)))
                        .frame(maxWidth: .infinity, minHeight: 21)
                        .background(isSel ? amber : (hasAudio ? Color.white.opacity(0.08) : Color.black.opacity(0.28)))
                        .cornerRadius(4)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(isSel ? amber : Color.white.opacity(0.08), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func previewSliderRow(title: String, valueText: String, isHighlighted: Bool, value: Double, range: ClosedRange<Double>, onChange: @escaping (Double) -> Void, onReset: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundColor(.gray).frame(width: 38, alignment: .leading)
            DrumbaAccentSlider(value: value, range: range, accentColor: isHighlighted ? amber : Color.gray.opacity(0.7), isDisabled: false, trackHeight: 5.0, thumbSize: 16.0, controlHeight: 24.0, onChange: onChange, onDoubleTapReset: onReset)
            Button(action: onReset) { Text(valueText).font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundColor(isHighlighted ? amber : .white.opacity(0.75)).frame(width: 52, alignment: .trailing) }.buttonStyle(.plain)
        }
    }

    // MARK: - Actions

    private func selectAndAudition(_ sample: SampleItem, forcePlay: Bool) {
        selectedSample = sample
        guard let url = library.resolveFileURL(for: sample) else { return }
        previewBus.audition(sample: sample, fileURL: url, forcePlay: forcePlay)
    }

    private func moveSample(_ sample: SampleItem, to target: SampleGalaxy) {
        guard sample.galaxy != target else { return }
        if let updated = library.moveSample(id: sample.id, to: target) {
            if selectedSample?.id == updated.id {
                selectedSample = updated
            }
        }
    }

    private func enterKitInspect(_ kit: SavedKitSummary) {
        selectedKit = kit
        inspectedKit = kit
        inspectedKitState = audio.loadKitForInspect(named: kit.name)
        let firstActive = kit.channelHasAudio.firstIndex(of: true) ?? 0
        selectedInspectChannel = firstActive
        if let st = inspectedKitState {
            audio.auditionSavedKitChannel(kitState: st, sourceChannelIndex: firstActive)
        }
    }

    private func exitKitInspect() {
        previewBus.stop()
        inspectedKit = nil
        inspectedKitState = nil
    }

    private func selectAndAuditionInspectChannel(_ chIndex: Int) {
        selectedInspectChannel = min(max(chIndex, 0), DrumbaConstants.channelCount - 1)
        if let st = inspectedKitState {
            audio.auditionSavedKitChannel(kitState: st, sourceChannelIndex: selectedInspectChannel)
        }
    }

    private func deleteSavedKit(_ kit: SavedKitSummary) {
        if inspectedKit?.name == kit.name {
            exitKitInspect()
        }
        audio.deleteKit(named: kit.name)
    }

    private func jumpToRandom() {
        if activeTab == .oneShots {
            jumpToRandomOneShot()
        } else {
            jumpToRandomDrumKitOrChannel()
        }
    }

    private func jumpToRandomOneShot() {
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

    private func jumpToRandomDrumKitOrChannel() {
        if let kit = inspectedKit {
            let activeIndices = (0..<DrumbaConstants.channelCount).filter {
                $0 < kit.channelHasAudio.count && kit.channelHasAudio[$0]
            }
            let pool = activeIndices.isEmpty ? Array(0..<DrumbaConstants.channelCount) : activeIndices
            let candidates = pool.count > 1 ? pool.filter { $0 != selectedInspectChannel } : pool
            if let picked = candidates.randomElement() {
                selectAndAuditionInspectChannel(picked)
                kitRandomPulseTrigger = UUID()
            }
        } else {
            let pool = filteredKits
            guard !pool.isEmpty else { return }
            let candidates = pool.count > 1 ? pool.filter { $0.name != selectedKit?.name } : pool
            if let picked = candidates.randomElement() {
                selectedKit = picked
                kitRandomPulseTrigger = UUID()
            }
        }
    }

    private func commitSelectedSampleToActiveLayer() {
        guard let sample = selectedSample, let url = library.resolveFileURL(for: sample) else {
            audio.reportError("Sample file unavailable—check linked folder.")
            return
        }
        previewBus.stop()
        audio.loadSampleFromBrowser(fileURL: url, toChannel: chIdx, slot: activeSlot, layerIndex: editLayerIdx, applyPreviewSettings: previewBus.applySettingsOnLoad, previewSettings: previewBus.settings)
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
        if hz >= 1000.0 { return String(format: "%.1fkHz", hz / 1000.0) }
        return "\(Int(round(hz)))Hz"
    }
}

// MARK: - Native Drum Kits FILES List View (No External Scanning — Instant Search, Tags, Inspect & Load)

private struct DrumKitFilesListView: View {
    let kits: [SavedKitSummary]
    let totalSavedKitCount: Int
    let selectedKit: SavedKitSummary?
    let currentLoadedKitName: String
    @Binding var searchText: String

    let onSelectKit: (SavedKitSummary) -> Void
    let onInspectKit: (SavedKitSummary) -> Void
    let onLoadKit: (SavedKitSummary) -> Void
    let onQuickTagKit: (SavedKitSummary) -> Void
    let onDeleteKit: (SavedKitSummary) -> Void
    let onRequestSaveKit: () -> Void

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("SAVED DRUM KITS (\(kits.count))")
                    .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(.gray)

                Spacer()

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").font(.system(size: 10.5)).foregroundColor(.gray)
                    TextField("Search kits or tags...", text: $searchText)
                        .font(.system(size: 11.5))
                        .foregroundColor(.white)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundColor(.gray)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .frame(width: 210, height: 28)
                .background(Color.black.opacity(0.45))
                .cornerRadius(6)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.panelBorder, lineWidth: 1))
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .background(theme.panelFill)

            Rectangle().fill(theme.panelBorder).frame(height: 1)

            if totalSavedKitCount == 0 {
                VStack(spacing: 10) {
                    Image(systemName: "square.and.arrow.down").font(.system(size: 26)).foregroundColor(theme.layerAccent)
                    Text("No Saved Drum Kits Yet").font(.system(size: 13.5, weight: .bold)).foregroundColor(.white)
                    Button(action: onRequestSaveKit) {
                        Text("Save Current Kit")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 16)
                            .frame(height: 34)
                            .background(theme.layerAccent)
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if kits.isEmpty {
                VStack(spacing: 6) {
                    Text("No matching drum kits").font(.system(size: 13, weight: .bold)).foregroundColor(.white)
                    Text("Clear your search or kit tag filters to see all saved kits.").font(.system(size: 11)).foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 5) {
                        ForEach(kits) { kit in
                            let isSelected = (selectedKit?.name == kit.name)
                            let isLoaded = (currentLoadedKitName == kit.name)

                            HStack(spacing: 10) {
                                Circle()
                                    .fill(MilkyWayPalette.color(for: kit.colorIndex))
                                    .frame(width: 10, height: 10)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(kit.name)
                                            .font(.system(size: 12.5, weight: isSelected ? .heavy : .semibold))
                                            .foregroundColor(isSelected ? theme.layerAccent : .white)
                                            .lineLimit(1)

                                        if isLoaded {
                                            Text("ACTIVE")
                                                .font(.system(size: 8, weight: .heavy, design: .monospaced))
                                                .foregroundColor(.black)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(theme.allAccent)
                                                .cornerRadius(3)
                                        }
                                    }

                                    Text("\(kit.activeChannelCount) active channels · Saved \(kit.savedAt.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundColor(.gray)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 8)

                                HStack(spacing: 4) {
                                    ForEach(kit.userTags.prefix(3), id: \.self) { tag in
                                        Text(tag)
                                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                            .foregroundColor(theme.layerAccent)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(theme.layerAccent.opacity(0.16))
                                            .cornerRadius(4)
                                    }
                                }

                                Button { onInspectKit(kit) } label: {
                                    Text("INSPECT")
                                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                        .foregroundColor(theme.layerAccent)
                                        .padding(.horizontal, 9)
                                        .frame(height: 28)
                                        .background(Color(red: 0.22, green: 0.16, blue: 0.09))
                                        .cornerRadius(5)
                                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(theme.layerAccent.opacity(0.75), lineWidth: 1))
                                }
                                .buttonStyle(.plain)

                                Button { onLoadKit(kit) } label: {
                                    Text("LOAD")
                                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 10)
                                        .frame(height: 28)
                                        .background(theme.layerAccent)
                                        .cornerRadius(5)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 50)
                            .background(RoundedRectangle(cornerRadius: 7).fill(isSelected ? theme.layerAccent.opacity(0.14) : theme.cardFill.opacity(0.72)))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(isSelected ? theme.layerAccent.opacity(0.85) : Color.white.opacity(0.06), lineWidth: isSelected ? 1.2 : 1))
                            .contentShape(Rectangle())
                            .onTapGesture { onSelectKit(kit) }
                            .contextMenu {
                                Button { onInspectKit(kit) } label: { Label("Inspect 16 Channels", systemImage: "scope") }
                                Button { onLoadKit(kit) } label: { Label("Load Full Kit", systemImage: "square.and.arrow.up") }
                                Button { onQuickTagKit(kit) } label: { Label("Edit Kit Tags...", systemImage: "tag.fill") }
                                Divider()
                                Button(role: .destructive) { onDeleteKit(kit) } label: { Label("Delete Kit", systemImage: "trash") }
                            }
                        }
                    }
                    .padding(10)
                }
            }
        }
        .background(Color(red: 0.055, green: 0.06, blue: 0.075))
    }
}

// MARK: - Drum Kit Quick Tagging Sheet

private struct KitQuickTagSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var audio: AudioEngine
    let kitName: String

    @State private var newTagText: String = ""

    private var theme: DrumbaThemePalette { DrumbaTheme.current }
    private var currentTags: [String] { audio.kitTagCatalog.tagsByKitName[kitName] ?? [] }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(kitName)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                        Text("Native Drum Kit · Custom User Tags")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(theme.layerAccent)
                    }

                    HStack(spacing: 8) {
                        TextField("New kit tag (e.g. Boom Bap, Trap, Vinyl, Live)...", text: $newTagText)
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .background(Color.black.opacity(0.45))
                            .cornerRadius(8)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.panelBorder, lineWidth: 1))
                            .onSubmit { addAndAttach() }

                        Button("Add") { addAndAttach() }
                            .font(.system(size: 12.5, weight: .heavy))
                            .foregroundColor(.black)
                            .padding(.horizontal, 16)
                            .frame(height: 38)
                            .background(newTagText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.gray.opacity(0.4) : theme.layerAccent)
                            .cornerRadius(8)
                            .disabled(newTagText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("MY KIT TAGS")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .foregroundColor(theme.layerAccent)

                        if audio.kitTagCatalog.catalogTags.isEmpty {
                            Text("No custom kit tags yet. Type one above to create and attach it.")
                                .font(.system(size: 12))
                                .foregroundColor(.gray)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                                ForEach(audio.kitTagCatalog.catalogTags, id: \.self) { tag in
                                    let isOn = currentTags.contains(tag)
                                    Button {
                                        audio.toggleKitTag(tag, onKitNamed: kitName)
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: isOn ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 11))
                                            Text(tag).font(.system(size: 12, weight: .bold)).lineLimit(1)
                                        }
                                        .foregroundColor(isOn ? .black : .white.opacity(0.88))
                                        .frame(maxWidth: .infinity, minHeight: 34)
                                        .padding(.horizontal, 8)
                                        .background(isOn ? theme.layerAccent : theme.cardFill)
                                        .cornerRadius(17)
                                        .overlay(RoundedRectangle(cornerRadius: 17).stroke(theme.layerAccent.opacity(isOn ? 1.0 : 0.45), lineWidth: 1))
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
            .navigationTitle("Tag Drum Kit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.bold)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func addAndAttach() {
        guard let created = audio.createKitTag(newTagText) else { return }
        if !currentTags.contains(created) {
            audio.toggleKitTag(created, onKitNamed: kitName)
        }
        newTagText = ""
    }
}

// MARK: - Drum Kit Tag Filter & Manager Sheet

private struct KitTagFilterAndManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var audio: AudioEngine
    @Binding var selectedKitTags: Set<String>

    @State private var newTagInput: String = ""
    @State private var renamingTag: String? = nil
    @State private var renameDraft: String = ""

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    private var matchCount: Int {
        audio.savedKitSummaries.filter {
            selectedKitTags.isEmpty || selectedKitTags.isSubset(of: Set($0.userTags))
        }.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("FILTER KITS BY TAG")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .foregroundColor(theme.allAccent)

                        if audio.kitTagCatalog.catalogTags.isEmpty {
                            Text("Create custom tags below (e.g. Boom Bap, Trap, House, Dusty) to filter your Milky Way drum kits.")
                                .font(.system(size: 12))
                                .foregroundColor(.gray)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 105), spacing: 8)], spacing: 8) {
                                ForEach(audio.kitTagCatalog.catalogTags, id: \.self) { tag in
                                    let isOn = selectedKitTags.contains(tag)
                                    let count = audio.kitCount(forTag: tag)
                                    Button {
                                        if isOn { selectedKitTags.remove(tag) }
                                        else { selectedKitTags.insert(tag) }
                                    } label: {
                                        Text("\(tag) (\(count))")
                                            .font(.system(size: 11.5, weight: .bold))
                                            .lineLimit(1)
                                            .foregroundColor(isOn ? .black : .white.opacity(0.88))
                                            .frame(maxWidth: .infinity, minHeight: 34)
                                            .padding(.horizontal, 8)
                                            .background(isOn ? theme.allAccent : theme.cardFill)
                                            .cornerRadius(17)
                                            .overlay(RoundedRectangle(cornerRadius: 17).stroke(theme.allAccent.opacity(isOn ? 1.0 : 0.45), lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("CREATE KIT TAG")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .foregroundColor(theme.layerAccent)

                        HStack(spacing: 8) {
                            TextField("e.g. Boom Bap, Dark Trap, Lo-Fi, Live...", text: $newTagInput)
                                .font(.system(size: 13))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 38)
                                .background(Color.black.opacity(0.45))
                                .cornerRadius(8)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.panelBorder, lineWidth: 1))
                                .onSubmit { createNewKitTag() }

                            Button("Create") { createNewKitTag() }
                                .font(.system(size: 12.5, weight: .heavy))
                                .foregroundColor(.black)
                                .padding(.horizontal, 16)
                                .frame(height: 38)
                                .background(newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.gray.opacity(0.4) : theme.layerAccent)
                                .cornerRadius(8)
                                .disabled(newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }

                    if !audio.kitTagCatalog.catalogTags.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("MANAGE KIT TAGS")
                                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                .foregroundColor(.gray)

                            ForEach(audio.kitTagCatalog.catalogTags, id: \.self) { tag in
                                HStack(spacing: 10) {
                                    Image(systemName: "tag.fill").font(.system(size: 11)).foregroundColor(theme.layerAccent)
                                    Text(tag).font(.system(size: 13, weight: .bold)).foregroundColor(.white)
                                    Spacer()
                                    Text("\(audio.kitCount(forTag: tag)) kits").font(.system(size: 11, design: .monospaced)).foregroundColor(.gray)

                                    Button {
                                        renamingTag = tag
                                        renameDraft = tag
                                    } label: {
                                        Image(systemName: "pencil")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundColor(.white.opacity(0.8))
                                            .frame(width: 30, height: 30)
                                            .background(Color.white.opacity(0.08))
                                            .cornerRadius(6)
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        selectedKitTags.remove(tag)
                                        audio.deleteKitTag(tag)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundColor(.red)
                                            .frame(width: 30, height: 30)
                                            .background(Color.red.opacity(0.14))
                                            .cornerRadius(6)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 44)
                                .background(theme.cardFill)
                                .cornerRadius(8)
                            }
                        }
                    }
                }
                .padding(18)
            }
            .background(Color(red: 0.07, green: 0.075, blue: 0.09))
            .navigationTitle("Kit Tags (\(matchCount) Matches)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear All") { selectedKitTags.removeAll() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.bold)
                }
            }
            .alert("Rename Kit Tag", isPresented: Binding(
                get: { renamingTag != nil },
                set: { if !$0 { renamingTag = nil } }
            )) {
                TextField("New tag name", text: $renameDraft)
                Button("Cancel", role: .cancel) { renamingTag = nil }
                Button("Rename") {
                    if let old = renamingTag {
                        let clean = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty {
                            let wasSel = selectedKitTags.remove(old) != nil
                            audio.renameKitTag(old, to: clean)
                            if wasSel { selectedKitTags.insert(clean) }
                        }
                    }
                    renamingTag = nil
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func createNewKitTag() {
        _ = audio.createKitTag(newTagInput)
        newTagInput = ""
    }
}

// MARK: - One-Shot Quick Per-Sample Tagging Sheet

private struct SampleQuickTagSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: SampleLibraryManager
    let sampleID: UUID

    @State private var newTagText: String = ""

    private var theme: DrumbaThemePalette { DrumbaTheme.current }
    private var sample: SampleItem? { library.samples.first(where: { $0.id == sampleID }) }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let sample {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(sample.fileName)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)
                            Text("\(sample.galaxy.displayTitle) · \(sample.formattedInfo)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(sample.galaxy.midColor)
                        }

                        HStack(spacing: 8) {
                            TextField("New tag (e.g. Boom Bap, Fave, Dusty)...", text: $newTagText)
                                .font(.system(size: 13))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 38)
                                .background(Color.black.opacity(0.45))
                                .cornerRadius(8)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.panelBorder, lineWidth: 1))
                                .onSubmit { addAndAttachTag() }

                            Button("Add") { addAndAttachTag() }
                                .font(.system(size: 12.5, weight: .heavy))
                                .foregroundColor(.black)
                                .padding(.horizontal, 16)
                                .frame(height: 38)
                                .background(newTagText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.gray.opacity(0.4) : theme.layerAccent)
                                .cornerRadius(8)
                                .disabled(newTagText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("MY TAGS")
                                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                .foregroundColor(theme.layerAccent)

                            if library.customTagCatalog.isEmpty {
                                Text("No custom tags yet. Type one above to create and attach it.")
                                    .font(.system(size: 12))
                                    .foregroundColor(.gray)
                            } else {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                                    ForEach(library.customTagCatalog, id: \.self) { tag in
                                        let isOn = sample.userTags.contains(tag)
                                        Button {
                                            library.toggleUserTag(tag, onSampleID: sample.id)
                                        } label: {
                                            HStack(spacing: 5) {
                                                Image(systemName: isOn ? "checkmark.circle.fill" : "plus.circle").font(.system(size: 11))
                                                Text(tag).font(.system(size: 12, weight: .bold)).lineLimit(1)
                                            }
                                            .foregroundColor(isOn ? .black : .white.opacity(0.88))
                                            .frame(maxWidth: .infinity, minHeight: 34)
                                            .padding(.horizontal, 8)
                                            .background(isOn ? theme.layerAccent : theme.cardFill)
                                            .cornerRadius(17)
                                            .overlay(RoundedRectangle(cornerRadius: 17).stroke(theme.layerAccent.opacity(isOn ? 1.0 : 0.45), lineWidth: 1))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            Text("AUTO-DETECTED ACOUSTIC TAGS")
                                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                .foregroundColor(.gray)

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], spacing: 6) {
                                ForEach(sample.autoTags, id: \.self) { tag in
                                    Text(tag.rawValue)
                                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                        .foregroundColor(.white.opacity(0.7))
                                        .frame(maxWidth: .infinity, minHeight: 28)
                                        .background(Color.white.opacity(0.06))
                                        .cornerRadius(6)
                                }
                            }
                        }
                    }
                    .padding(18)
                }
            }
            .background(Color(red: 0.07, green: 0.075, blue: 0.09))
            .navigationTitle("Tag Sample")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.bold)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func addAndAttachTag() {
        guard let created = library.createCustomTag(newTagText) else { return }
        if let s = sample, !s.userTags.contains(created) {
            library.toggleUserTag(created, onSampleID: s.id)
        }
        newTagText = ""
    }
}

// MARK: - One-Shots Full Tag Filter & Custom Tag Manager Sheet

private enum TagSheetTab: String, CaseIterable, Identifiable {
    case filter = "Filter"
    case manage = "Manage My Tags"
    var id: String { rawValue }
}

private struct TagFilterAndManagerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: SampleLibraryManager
    @Binding var selectedAutoTags: Set<AcousticTag>
    @Binding var selectedUserTags: Set<String>

    @State private var activeTab: TagSheetTab = .filter
    @State private var newTagInput: String = ""
    @State private var selectedBulkFolderID: UUID? = nil
    @State private var selectedBulkTag: String = ""
    @State private var renamingTag: String? = nil
    @State private var renameDraft: String = ""

    private var theme: DrumbaThemePalette { DrumbaTheme.current }
    private var matchCount: Int {
        library.filteredSamples(
            selectedAutoTags: selectedAutoTags,
            selectedUserTags: selectedUserTags,
            traditionalWild: .all
        ).count
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Mode", selection: $activeTab) {
                    ForEach(TagSheetTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)

                if activeTab == .filter {
                    filterTabContent
                } else {
                    manageTabContent
                }
            }
            .background(Color(red: 0.07, green: 0.075, blue: 0.09))
            .navigationTitle(activeTab == .filter ? "Tag Filters (\(matchCount) Matches)" : "Manage Custom Tags")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if activeTab == .filter {
                        Button("Clear All") {
                            selectedAutoTags.removeAll()
                            selectedUserTags.removeAll()
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.bold)
                }
            }
            .alert("Rename Tag", isPresented: Binding(
                get: { renamingTag != nil },
                set: { if !$0 { renamingTag = nil } }
            )) {
                TextField("New tag name", text: $renameDraft)
                Button("Cancel", role: .cancel) { renamingTag = nil }
                Button("Rename") {
                    if let old = renamingTag {
                        let clean = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty {
                            let wasSelected = selectedUserTags.remove(old) != nil
                            library.renameCustomTag(old, to: clean)
                            if wasSelected { selectedUserTags.insert(clean) }
                        }
                    }
                    renamingTag = nil
                }
            }
            .onAppear {
                if selectedBulkFolderID == nil {
                    selectedBulkFolderID = library.linkedFolders.first?.id
                }
                if selectedBulkTag.isEmpty {
                    selectedBulkTag = library.customTagCatalog.first ?? ""
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var filterTabContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("MY TAGS")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .foregroundColor(theme.layerAccent)
                        Spacer()
                        Button("+ Manage") { activeTab = .manage }
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(theme.layerAccent)
                    }

                    if library.customTagCatalog.isEmpty {
                        Text("No custom tags yet — tap \"+ Manage\" or \"+TAG\" on any sample to create one.")
                            .font(.system(size: 11.5))
                            .foregroundColor(.gray)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                            ForEach(library.customTagCatalog, id: \.self) { tag in
                                let isOn = selectedUserTags.contains(tag)
                                let count = library.sampleCount(forUserTag: tag)
                                Button {
                                    if isOn { selectedUserTags.remove(tag) }
                                    else { selectedUserTags.insert(tag) }
                                } label: {
                                    Text("\(tag) (\(count))")
                                        .font(.system(size: 11.5, weight: .bold))
                                        .lineLimit(1)
                                        .foregroundColor(isOn ? .black : .white.opacity(0.88))
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                        .padding(.horizontal, 8)
                                        .background(isOn ? theme.layerAccent : theme.cardFill)
                                        .cornerRadius(16)
                                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(theme.layerAccent.opacity(isOn ? 1.0 : 0.45), lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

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
                                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(categoryColor(category).opacity(isOn ? 1.0 : 0.45), lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private var manageTabContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("CREATE CUSTOM TAG")
                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        .foregroundColor(theme.layerAccent)

                    HStack(spacing: 8) {
                        TextField("e.g. Boom Bap, Favorite, Dark Trap, Vinyl...", text: $newTagInput)
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .background(Color.black.opacity(0.45))
                            .cornerRadius(8)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.panelBorder, lineWidth: 1))
                            .onSubmit { createNewTag() }

                        Button("Create") { createNewTag() }
                            .font(.system(size: 12.5, weight: .heavy))
                            .foregroundColor(.black)
                            .padding(.horizontal, 16)
                            .frame(height: 38)
                            .background(newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.gray.opacity(0.4) : theme.layerAccent)
                            .cornerRadius(8)
                            .disabled(newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if !library.linkedFolders.isEmpty && !library.customTagCatalog.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("BULK TAG LINKED FOLDER")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .foregroundColor(theme.allAccent)

                        HStack(spacing: 10) {
                            Picker("Folder", selection: $selectedBulkFolderID) {
                                ForEach(library.linkedFolders) { f in
                                    Text("\(f.displayName) (\(f.sampleCount))").tag(Optional(f.id))
                                }
                            }
                            .pickerStyle(.menu)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(theme.cardFill)
                            .cornerRadius(8)

                            Picker("Tag", selection: $selectedBulkTag) {
                                ForEach(library.customTagCatalog, id: \.self) { t in
                                    Text(t).tag(t)
                                }
                            }
                            .pickerStyle(.menu)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(theme.cardFill)
                            .cornerRadius(8)
                        }

                        HStack(spacing: 8) {
                            Button {
                                if let fID = selectedBulkFolderID, !selectedBulkTag.isEmpty {
                                    library.applyUserTag(selectedBulkTag, toFolderID: fID)
                                }
                            } label: {
                                Text("Apply to All Files in Folder")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.black)
                                    .frame(maxWidth: .infinity, minHeight: 36)
                                    .background(theme.allAccent)
                                    .cornerRadius(8)
                            }
                            .buttonStyle(.plain)

                            Button {
                                if let fID = selectedBulkFolderID, !selectedBulkTag.isEmpty {
                                    library.removeUserTag(selectedBulkTag, fromFolderID: fID)
                                }
                            } label: {
                                Text("Remove")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.red)
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 36)
                                    .background(Color.red.opacity(0.14))
                                    .cornerRadius(8)
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.red.opacity(0.4), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(12)
                    .background(theme.panelFill)
                    .cornerRadius(10)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.panelBorder, lineWidth: 1))
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("SAVED CUSTOM TAGS (\(library.customTagCatalog.count))")
                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        .foregroundColor(.gray)

                    if library.customTagCatalog.isEmpty {
                        Text("No custom tags created yet.")
                            .font(.system(size: 12))
                            .foregroundColor(.gray)
                    } else {
                        ForEach(library.customTagCatalog, id: \.self) { tag in
                            HStack(spacing: 10) {
                                Image(systemName: "tag.fill").font(.system(size: 11)).foregroundColor(theme.layerAccent)
                                Text(tag).font(.system(size: 13, weight: .bold)).foregroundColor(.white)
                                Spacer()
                                Text("\(library.sampleCount(forUserTag: tag)) files").font(.system(size: 11, design: .monospaced)).foregroundColor(.gray)

                                Button {
                                    renamingTag = tag
                                    renameDraft = tag
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(.white.opacity(0.8))
                                        .frame(width: 30, height: 30)
                                        .background(Color.white.opacity(0.08))
                                        .cornerRadius(6)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    selectedUserTags.remove(tag)
                                    library.deleteCustomTag(tag)
                                    if selectedBulkTag == tag {
                                        selectedBulkTag = library.customTagCatalog.first ?? ""
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(.red)
                                        .frame(width: 30, height: 30)
                                        .background(Color.red.opacity(0.14))
                                        .cornerRadius(6)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 44)
                            .background(theme.cardFill)
                            .cornerRadius(8)
                        }
                    }
                }
            }
            .padding(18)
        }
    }

    private func createNewTag() {
        if let created = library.createCustomTag(newTagInput) {
            if selectedBulkTag.isEmpty { selectedBulkTag = created }
        }
        newTagInput = ""
    }

    private func categoryColor(_ category: AcousticTagCategory) -> Color {
        switch category {
        case .type:       return Color(red: 0.85, green: 0.38, blue: 0.96)
        case .timbre:     return theme.allAccent
        case .processing: return Color(red: 0.34, green: 0.64, blue: 1.00)
        }
    }
}

// MARK: - Local Crash Logs & Dual Atomic Rolling Backup Diagnostics Sheet

private struct CrashDiagnosticsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: SampleLibraryManager
    @ObservedObject var audio: AudioEngine

    @State private var logFiles: [URL] = []
    @State private var selectedLogText: String? = nil
    @State private var copiedNotice: Bool = false

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "checkmark.shield.fill").foregroundColor(.green)
                            Text("CRASH-PROOF ROLLING SAVES ACTIVE")
                                .font(.system(size: 11.5, weight: .heavy, design: .monospaced))
                                .foregroundColor(.white)
                        }

                        Text("Sample Library Rolling Backups: \(library.rollingBackupCount) / 3 intact on disk")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.gray)

                        Text("Kit Session Rolling Backups: \(audio.sessionRollingBackupCount) / 3 intact on disk")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.gray)

                        if let saved = library.lastSavedAt {
                            Text("Last Library Save: \(saved.formatted(date: .abbreviated, time: .standard))")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.gray)
                        }

                        HStack(spacing: 8) {
                            Button {
                                library.saveIndexAtomic()
                                audio.saveSessionNow()
                            } label: {
                                Text("Save All Snapshots Now")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 14)
                                    .frame(height: 32)
                                    .background(theme.layerAccent)
                                    .cornerRadius(7)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.cardFill)
                    .cornerRadius(10)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.panelBorder, lineWidth: 1))

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("LOCAL CRASH & SENTINEL LOGS (\(logFiles.count))")
                                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                .foregroundColor(theme.allAccent)
                            Spacer()
                            if !logFiles.isEmpty {
                                Button("Clear All", role: .destructive) {
                                    DrumbaCrashReporter.shared.clearLogs()
                                    logFiles = []
                                    selectedLogText = nil
                                }
                                .font(.system(size: 11, weight: .bold))
                            }
                        }

                        if logFiles.isEmpty {
                            Text("No crashes or failsafe events recorded. Apple MetricKit and the Crash Sentinel are monitoring locally.")
                                .font(.system(size: 12))
                                .foregroundColor(.gray)
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(theme.panelFill)
                                .cornerRadius(8)
                        } else {
                            ForEach(logFiles, id: \.self) { url in
                                Button {
                                    selectedLogText = DrumbaCrashReporter.shared.readLog(at: url)
                                    copiedNotice = false
                                } label: {
                                    HStack {
                                        Image(systemName: "doc.text.fill").foregroundColor(theme.layerAccent)
                                        Text(url.lastPathComponent)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.system(size: 10)).foregroundColor(.gray)
                                    }
                                    .padding(10)
                                    .background(theme.cardFill)
                                    .cornerRadius(8)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if let text = selectedLogText {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("REPORT PREVIEW")
                                    .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                                    .foregroundColor(.gray)
                                Spacer()
                                Button(copiedNotice ? "Copied!" : "Copy Report") {
                                    UIPasteboard.general.string = text
                                    copiedNotice = true
                                }
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(theme.layerAccent)
                            }

                            Text(text)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(.white.opacity(0.85))
                                .textSelection(.enabled)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.black.opacity(0.5))
                                .cornerRadius(8)
                        }
                    }
                }
                .padding(18)
            }
            .background(Color(red: 0.07, green: 0.075, blue: 0.09))
            .navigationTitle("Diagnostics & Recovery")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.fontWeight(.bold)
                }
            }
            .onAppear {
                logFiles = DrumbaCrashReporter.shared.listCrashLogs()
            }
        }
        .preferredColorScheme(.dark)
    }
}