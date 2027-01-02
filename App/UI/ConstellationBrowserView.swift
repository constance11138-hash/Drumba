import SwiftUI
import UniformTypeIdentifiers

// MARK: - Browser Center Sub-Modes (TAGS Is Now a Floating Dropdown Overlay)

private enum BrowserCenterMode: String, CaseIterable, Identifiable {
    case constellation = "CONSTELLATION"
    case files = "FILES"

    var id: String { rawValue }
}

private enum PreviewSliderPage {
    case pitchFilter
    case ahd
}

private struct TagsButtonBoundsKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

// MARK: - Full-Screen Constellation Sample & Drum Kit Browser

struct ConstellationBrowserView: View {
    @ObservedObject var audio: AudioEngine
    @ObservedObject var library: SampleLibraryManager
    @ObservedObject var previewBus: ConstellationPreviewBus
    @Binding var activeTab: BrowserLibraryTab
    let onClose: () -> Void

    @AppStorage("drumba.constellation.viewStyle.v3") private var storedViewStyleRaw: String = ConstellationViewStyle.hd.rawValue
    @AppStorage("drumba.constellation.gyroEnabled") private var gyroEnabled: Bool = true

    // Center navigation & Universe state (One-Shots only)
    @State private var centerMode: BrowserCenterMode = .constellation
    @State private var focusedGalaxy: SampleGalaxy? = nil
    @State private var isUniverseMode: Bool = false
    @State private var sunPulseTrigger = UUID()

    // One-Shots selection & filtering (nil on open for a clean, unobstructed Constellation)
    @State private var selectedSample: SampleItem? = nil
    @State private var selectedAutoTags: Set<AcousticTag> = []
    @State private var selectedUserTags: Set<String> = []
    @State private var fileSearchText: String = ""
    @State private var selectedFolderID: UUID? = nil
    @State private var currentSubfolderPath: String = ""

    // Drum Kits selection, 2D Inspect mode & filtering
    @State private var selectedKit: SavedKitSummary? = nil
    @State private var inspectedKit: SavedKitSummary? = nil
    @State private var inspectedKitState: KitState? = nil
    @State private var selectedInspectChannel: Int = 0
    @State private var selectedKitTags: Set<String> = []
    @State private var kitSearchText: String = ""

    // Preview & Load UI state
    @State private var previewSliderPage: PreviewSliderPage = .pitchFilter
    @State private var showFXDrawer: Bool = false

    // Floating TAGS dropdown & Audition full-ceiling launcher
    @State private var showTagsDropdown: Bool = false
    @State private var showAuditionManager: Bool = false
    @State private var showAuditionFileImporter: Bool = false
    @State private var auditionImportTarget: ImportTarget? = nil

    // Multi-touch hold modifiers on left sidebar (1:1 match with Edit screen)
    @State private var isChannelSoloHeld: Bool = false
    @State private var isChannelMuteHeld: Bool = false

    // Sheets, dialogs & banners
    @State private var showFolderPicker: Bool = false
    @State private var showSettingsSheet: Bool = false
    @State private var showTagEditorSheet: Bool = false
    @State private var showQuickSaveKitSheet: Bool = false
    @State private var storeToastMessage: String? = nil
    @State private var storeToastTask: Task<Void, Never>? = nil

    // Tag manager draft input inside floating dropdown
    @State private var newTagDraft: String = ""

    var theme: DrumbaThemePalette { DrumbaTheme.current }
    var panelDark: Color { theme.panelFill }
    var cardDark: Color { theme.cardFill }
    var borderDark: Color { theme.panelBorder }
    var amber: Color { theme.layerAccent }
    var cyan: Color { theme.allAccent }

    private var viewStyleBinding: Binding<ConstellationViewStyle> {
        Binding(
            get: { ConstellationViewStyle(rawValue: storedViewStyleRaw) ?? .hd },
            set: { storedViewStyleRaw = $0.rawValue }
        )
    }

    var chIdx: Int {
        min(max(audio.selectedChannelId, 0), max(0, audio.channels.count - 1))
    }

    var activeSlot: AuditionSlot {
        audio.globalAuditionSlot
    }

    var sIdx: Int {
        activeSlot.rawValue
    }

    var targetLayerIdx: Int {
        guard !audio.channels.isEmpty else { return 0 }
        return min(max(audio.channels[chIdx].slots[sIdx].editLayerIndex, 0), AudioEngine.layerCount - 1)
    }

    var filteredOneShots: [SampleItem] {
        library.filteredSamples(
            selectedAutoTags: selectedAutoTags,
            selectedUserTags: selectedUserTags,
            traditionalWild: .all,
            folderID: centerMode == .files ? selectedFolderID : nil,
            searchText: centerMode == .files ? fileSearchText : ""
        )
    }

    var filteredKits: [SavedKitSummary] {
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

    var activeFilterTagCount: Int {
        activeTab == .oneShots
            ? (selectedAutoTags.count + selectedUserTags.count)
            : selectedKitTags.count
    }

    private var transientRightBanner: String? {
        if let storeMsg = storeToastMessage { return storeMsg }
        if let err = library.lastLibraryError { return err }
        if let msg = audio.statusMessage { return msg }
        return nil
    }

    var body: some View {
        ZStack {
            Color(red: 0.045, green: 0.05, blue: 0.065)
                .ignoresSafeArea()

            // Outer geometry matches InstrumentView.swift 1:1 so left sidebar never shifts
            HStack(spacing: 10) {
                leftChannelSidebar
                    .frame(width: 174)

                VStack(spacing: 8) {
                    topBrowserToolbar
                        .frame(height: 36)

                    centerBrowserStage
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    bottomTargetAndPreviewRow
                        .frame(height: 190)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
        .overlayPreferenceValue(TagsButtonBoundsKey.self) { anchor in
            if showTagsDropdown, let anchor {
                GeometryReader { proxy in
                    let btnRect = proxy[anchor]
                    let panelW = min(680, max(440, proxy.size.width - 216))
                    let idealLeft = btnRect.midX - panelW * 0.5
                    let panelLeft = min(max(194, idealLeft), max(194, proxy.size.width - panelW - 12))
                    let panelTop = btnRect.maxY + 4
                    let pointerX = btnRect.midX - panelLeft

                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.32)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.easeOut(duration: 0.12)) {
                                    showTagsDropdown = false
                                }
                            }

                        tagsDropdownOverlayPanel(pointerX: pointerX, panelWidth: panelW)
                            .offset(x: panelLeft, y: panelTop)
                    }
                }
                .transition(.opacity)
            }
        }
        .fullScreenCover(isPresented: $showAuditionManager) {
            AuditionManagerOverlay(
                audio: audio,
                amber: amber,
                panelDark: panelDark,
                cardDark: cardDark,
                borderDark: borderDark,
                onRequestImport: { target in
                    auditionImportTarget = target
                    showAuditionFileImporter = true
                },
                onClose: {
                    audio.syncAllGraphsToGlobalSlot()
                    showAuditionManager = false
                }
            )
            .fileImporter(
                isPresented: $showAuditionFileImporter,
                allowedContentTypes: [.audio]
            ) { result in
                handleAuditionAudioImport(result)
            }
            .preferredColorScheme(.dark)
        }
        .onAppear {
            library.beginBrowserSession()
            audio.refreshSavedKitList()
            previewBus.applySettingsOnLoad = true
            selectedSample = nil
            selectedKit = nil
            inspectedKit = nil
            inspectedKitState = nil
            showTagsDropdown = false
            centerMode = (activeTab == .drumKits) ? .files : .constellation
        }
        .onDisappear {
            storeToastTask?.cancel()
            previewBus.stop()
            for idx in 0..<audio.channels.count {
                audio.releaseChannel(idx)
            }
            library.endBrowserSession()
        }
        .onChange(of: activeTab) { _, newTab in
            previewBus.stop()
            showFXDrawer = false
            showTagsDropdown = false
            if newTab == .drumKits {
                centerMode = .files
            } else {
                inspectedKit = nil
                inspectedKitState = nil
            }
        }
        .onChange(of: library.libraryRevision) { _, _ in
            if let current = selectedSample {
                selectedSample = library.samples.first(where: { $0.id == current.id })
            }
        }
        .fileImporter(
            isPresented: $showFolderPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    library.linkFolder(at: url)
                }
            case .failure(let error):
                library.lastLibraryError = "Folder link failed: \(error.localizedDescription)"
            }
        }
        .sheet(isPresented: $showSettingsSheet) {
            BrowserSettingsSheet(
                audio: audio,
                library: library,
                gyroEnabled: $gyroEnabled,
                onRequestLinkFolder: {
                    showSettingsSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        showFolderPicker = true
                    }
                }
            )
        }
        .sheet(isPresented: $showTagEditorSheet) {
            BrowserItemTagEditorSheet(
                activeTab: activeTab,
                sample: selectedSample,
                kit: selectedKit,
                audio: audio,
                library: library,
                amber: amber
            )
        }
        .sheet(isPresented: $showQuickSaveKitSheet) {
            QuickSaveKitFromBrowserSheet(audio: audio, amber: amber)
        }
    }

    private func handleAuditionAudioImport(_ result: Result<URL, Error>) {
        guard let target = auditionImportTarget else { return }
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
            audio.reportError("Import error: \(error.localizedDescription)")
        }
        auditionImportTarget = nil
    }

    // MARK: - Top Browser Toolbar (Dead-Center RANDOM / CONSTELLATION / FILES / TAGS Over Center Stage)

    private var topBrowserToolbar: some View {
        ZStack {
            HStack(spacing: 6) {
                Button {
                    showTagsDropdown = false
                    triggerStoreComingSoon()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "record.circle")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(amber)
                        Text("STORE")
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .tracking(0.8)
                            .foregroundColor(.white.opacity(0.92))
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 34)
                    .background(Color(red: 0.16, green: 0.13, blue: 0.09))
                    .cornerRadius(17)
                    .overlay(
                        RoundedRectangle(cornerRadius: 17)
                            .stroke(amber.opacity(0.72), lineWidth: 1.1)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    showTagsDropdown = false
                    showFolderPicker = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 11, weight: .bold))
                        Text("Folder")
                            .font(.system(size: 10.5, weight: .bold))
                            .lineLimit(1)
                    }
                    .foregroundColor(.white.opacity(0.88))
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(cardDark)
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    showTagsDropdown = false
                    showSettingsSheet = true
                } label: {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white.opacity(0.85))
                        .frame(width: 34, height: 34)
                        .background(cardDark)
                        .cornerRadius(7)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                if let banner = transientRightBanner {
                    Text(banner)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(library.lastLibraryError != nil ? .red : amber)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 155, alignment: .trailing)
                        .transition(.opacity)
                }

                Button {
                    showTagsDropdown = false
                    onClose()
                } label: {
                    Text("DONE")
                        .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                        .tracking(0.6)
                        .foregroundColor(.black)
                        .padding(.horizontal, 18)
                        .frame(height: 34)
                        .background(amber)
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)
            }

            // Dead-center navigation bar (aligns vertically with centered Edit | Sequencer | Mixer above)
            HStack(spacing: 4) {
                Button {
                    showTagsDropdown = false
                    triggerRandomSelection()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "shuffle")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("RANDOM")
                            .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                    }
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 11)
                    .frame(height: 30)
                    .background(cardDark)
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
                }
                .buttonStyle(.plain)

                if activeTab == .oneShots {
                    modeTabButton(mode: .constellation, icon: "sparkles", label: "CONSTELLATION")
                }
                modeTabButton(mode: .files, icon: "folder", label: "FILES")
                tagsDropdownTriggerButton
            }
            .padding(3)
            .background(panelDark)
            .cornerRadius(9)
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(borderDark, lineWidth: 1))
        }
        .frame(maxWidth: .infinity)
    }

    private func modeTabButton(mode: BrowserCenterMode, icon: String, label: String) -> some View {
        let isActive = (centerMode == mode) && !showTagsDropdown
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                showTagsDropdown = false
                centerMode = mode
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .bold))
                Text(label)
                    .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                    .lineLimit(1)
            }
            .foregroundColor(isActive ? amber : .white.opacity(0.84))
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(isActive ? amber.opacity(0.16) : Color.clear)
            .cornerRadius(7)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(isActive ? amber.opacity(0.85) : Color.clear, lineWidth: 1.1)
            )
        }
        .buttonStyle(.plain)
    }

    private var tagsDropdownTriggerButton: some View {
        let hasFilters = activeFilterTagCount > 0
        let label = hasFilters ? "TAGS (\(activeFilterTagCount))" : "TAGS"
        return Button {
            withAnimation(.easeOut(duration: 0.12)) {
                showTagsDropdown.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "tag")
                    .font(.system(size: 10.5, weight: .bold))
                Text(label)
                    .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                    .lineLimit(1)
                Image(systemName: showTagsDropdown ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
            }
            .foregroundColor(showTagsDropdown ? amber : (hasFilters ? cyan : .white.opacity(0.84)))
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(showTagsDropdown ? amber.opacity(0.16) : (hasFilters ? cyan.opacity(0.12) : Color.clear))
            .cornerRadius(7)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(
                        showTagsDropdown ? amber.opacity(0.85) : (hasFilters ? cyan.opacity(0.55) : Color.clear),
                        lineWidth: 1.1
                    )
            )
        }
        .buttonStyle(.plain)
        .anchorPreference(key: TagsButtonBoundsKey.self, value: .bounds) { $0 }
    }

    // MARK: - Left Sidebar (100% Pixel-Identical to Edit Page: AUDITION + MAIN/A/B/C + BANK 1/2 + 8 Lanes + Hold SOLO/MUTE)

    private var leftChannelSidebar: some View {
        let anyChannelSoloed = audio.channels.contains(where: { $0.isSoloed })
        let anyChannelMuted = audio.channels.contains(where: { $0.isMuted })

        return VStack(spacing: 6) {
            VStack(spacing: 6) {
                Button(action: {
                    showTagsDropdown = false
                    showAuditionManager = true
                }) {
                    HStack(spacing: 7) {
                        Image(systemName: "square.grid.3x3.fill")
                            .font(.system(size: 13))
                            .foregroundColor(amber)
                        Text("AUDITION")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                            .tracking(1.0)
                        Spacer(minLength: 2)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(amber.opacity(0.9))
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .background(Color(red: 0.20, green: 0.15, blue: 0.09))
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(amber.opacity(0.85), lineWidth: 1.2)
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
                                .frame(maxWidth: .infinity, minHeight: 30)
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
                bankPill("BANK 1", bank: 0)
                bankPill("BANK 2", bank: 1)
            }

            VStack(spacing: 4) {
                ForEach((audio.selectedBank * 8)..<(audio.selectedBank * 8 + 8), id: \.self) { idx in
                    if idx < audio.channels.count {
                        browserChannelRow(idx: idx)
                    }
                }
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 5) {
                HoldModifierButton(
                    title: "SOLO",
                    isHeld: $isChannelSoloHeld,
                    hasActiveTargets: anyChannelSoloed,
                    activeColor: theme.soloAmber,
                    compact: false
                )
                .frame(height: 38)

                HoldModifierButton(
                    title: "MUTE",
                    isHeld: $isChannelMuteHeld,
                    hasActiveTargets: anyChannelMuted,
                    activeColor: theme.muteRed,
                    compact: false
                )
                .frame(height: 38)
            }
        }
    }

    private func bankPill(_ title: String, bank: Int) -> some View {
        let isSelected = audio.selectedBank == bank
        let isHoldingModifier = isChannelSoloHeld || isChannelMuteHeld
        return Button(action: {
            audio.selectBank(bank, autoSelectChannel: !isHoldingModifier)
        }) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(isSelected ? .black : .gray)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(isSelected ? amber : panelDark)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isSelected ? amber : borderDark, lineWidth: 1)
                )
        }
    }

    private func browserChannelRow(idx: Int) -> some View {
        let ch = audio.channels[idx]
        let slotData = ch.slots[sIdx]
        let isSelected = (audio.selectedChannelId == idx)
        let isTriggered = audio.activePads.contains(idx)
        let activeCount = slotData.activeLayerCount

        let modifierActive = isChannelSoloHeld || isChannelMuteHeld
        let borderColor: Color = {
            if isChannelMuteHeld {
                return ch.isMuted ? theme.muteRed : theme.muteRed.opacity(0.45)
            }
            if isChannelSoloHeld {
                return ch.isSoloed ? theme.soloAmber : theme.soloAmber.opacity(0.45)
            }
            return isSelected ? amber : borderDark
        }()

        let fillColor: Color = {
            if isChannelMuteHeld && ch.isMuted {
                return theme.muteRed.opacity(0.20)
            }
            if isChannelSoloHeld && ch.isSoloed {
                return theme.soloAmber.opacity(0.20)
            }
            if isTriggered {
                return amber.opacity(0.28)
            }
            return isSelected ? Color(red: 0.18, green: 0.15, blue: 0.11) : panelDark
        }()

        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(ch.name)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor((ch.isMuted || activeCount == 0) ? .gray : .white)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text("CH \(idx + 1)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.gray)
                    if slotData.activeLayerIndex == -1 && slotData.layerPlayMode != .stack {
                        Text(slotData.layerPlayMode.shortLabel)
                            .font(.system(size: 7, weight: .bold))
                            .foregroundColor(cyan)
                    }
                    if ch.isSoloed {
                        Text("S")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 3)
                            .background(theme.soloAmber)
                            .cornerRadius(2)
                    }
                    if ch.isMuted {
                        Text("M")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 3)
                            .background(theme.muteRed.opacity(0.9))
                            .cornerRadius(2)
                    }
                }
            }
            Spacer(minLength: 4)
            ChannelPadVUMeter(
                meters: audio.meters,
                channelIndex: idx,
                accentColor: ch.isMuted ? Color.gray.opacity(0.4) : Color(hex: ch.colorHex)
            )
            .frame(width: 8, height: 26)
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(fillColor)
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(borderColor, lineWidth: (isSelected || modifierActive) ? 1.4 : 1)
        )
        .overlay(
            TouchDownOverlay(
                onTouchDown: {
                    if isChannelSoloHeld {
                        audio.toggleChannelSolo(channelIndex: idx)
                    } else if isChannelMuteHeld {
                        audio.toggleChannelMute(channelIndex: idx)
                    } else {
                        audio.triggerChannel(idx)
                        if audio.selectedChannelId != idx {
                            audio.selectChannel(idx)
                        }
                    }
                },
                onTouchUp: {
                    if !isChannelSoloHeld && !isChannelMuteHeld {
                        audio.releaseChannel(idx)
                    }
                }
            )
        )
    }

    // MARK: - Inline DRUM KITS / ONE-SHOTS Switcher (Placed Directly Below Search Bar in FILES, Compact Pill on CONSTELLATION)

    func libraryTypeSwitcher(compact: Bool = false) -> some View {
        HStack(spacing: 4) {
            ForEach(BrowserLibraryTab.allCases) { tab in
                let isOn = (activeTab == tab)
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        activeTab = tab
                        if tab == .drumKits {
                            centerMode = .files
                        }
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: compact ? 9.5 : 10.5, weight: .heavy, design: .rounded))
                        .tracking(0.5)
                        .lineLimit(1)
                        .foregroundColor(isOn ? .black : .white.opacity(0.76))
                        .frame(maxWidth: .infinity)
                        .frame(height: compact ? 24 : 28)
                        .background(isOn ? amber : Color.clear)
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .frame(width: compact ? 186 : 244)
        .background(Color(red: 0.08, green: 0.09, blue: 0.12).opacity(compact ? 0.90 : 1.0))
        .cornerRadius(7)
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
    }

    // MARK: - Center Stage Router (One-Shots: Constellation / Files | Drum Kits: Files Only)

    private var centerBrowserStage: some View {
        ZStack {
            switch centerMode {
            case .constellation:
                if activeTab == .oneShots {
                    ZStack(alignment: .topLeading) {
                        ConstellationStarfieldView(
                            samples: filteredOneShots,
                            libraryRevision: library.libraryRevision,
                            selectedSample: selectedSample,
                            focusedGalaxy: $focusedGalaxy,
                            isUniverseMode: $isUniverseMode,
                            viewStyle: viewStyleBinding,
                            gyroEnabled: gyroEnabled,
                            sunPulseTrigger: sunPulseTrigger,
                            hasLinkedFolders: !library.linkedFolders.isEmpty,
                            isScanning: library.isScanning,
                            scanProgress: library.scanProgress,
                            scanStatusText: library.scanStatusText,
                            onAuditionSample: { sample, force in
                                auditionOneShot(sample, forcePlay: force)
                            },
                            onTriggerSunRandom: {
                                triggerRandomSelection()
                            },
                            onRequestLinkFolder: {
                                showFolderPicker = true
                            }
                        )

                        // Quick tab switcher tucked neatly under UNIVERSE so Drum Kits is always 1 tap away
                        libraryTypeSwitcher(compact: true)
                            .padding(.leading, 10)
                            .padding(.top, 46)
                    }
                } else {
                    drumKitFilesBrowserView
                }
            case .files:
                if activeTab == .oneShots {
                    oneShotFilesBrowserView
                } else {
                    drumKitFilesBrowserView
                }
            }
        }
        .background(panelDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
        .clipped()
    }

    // MARK: - Bottom Target Layers Card + Preview & Load Card

    private var bottomTargetAndPreviewRow: some View {
        HStack(spacing: 10) {
            targetLayersCard
                .frame(maxWidth: .infinity)

            if activeTab == .oneShots {
                oneShotPreviewAndLoadCard
                    .frame(maxWidth: .infinity)
            } else {
                drumKitBottomActionCard
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var targetLayersCard: some View {
        let ch = audio.channels[chIdx]
        let slotData = ch.slots[sIdx]
        let isAllSelected = (slotData.activeLayerIndex == -1)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("\(ch.name) · \(activeSlot.label) LAYERS")
                    .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                Spacer()
                Text("ALL")
                    .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                    .foregroundColor(isAllSelected ? .black : cyan)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(isAllSelected ? cyan : cyan.opacity(0.14))
                    .cornerRadius(5)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(cyan.opacity(0.75), lineWidth: 1))
                    .overlay(
                        TouchDownOverlay(
                            onTouchDown: {
                                audio.selectLayerButton(-1, for: chIdx, slot: activeSlot)
                                audio.triggerAllLayersInSlot(channelIndex: chIdx, slot: activeSlot)
                            },
                            onTouchUp: {
                                audio.releaseChannel(chIdx)
                            }
                        )
                    )
            }

            VStack(spacing: 4) {
                ForEach(0..<AudioEngine.layerCount, id: \.self) { lIdx in
                    let layer = slotData.layers[lIdx]
                    let isTarget = (targetLayerIdx == lIdx)
                    HStack(spacing: 8) {
                        Text("L\(lIdx + 1)")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .foregroundColor(isTarget ? amber : .gray)
                            .frame(width: 22, alignment: .leading)

                        Text(layer.hasAudio ? layer.sampleName : "Empty")
                            .font(.system(size: 11, weight: isTarget ? .bold : .medium))
                            .foregroundColor(layer.hasAudio ? .white.opacity(0.92) : .gray.opacity(0.55))
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if layer.hasAudio {
                            Circle()
                                .fill(layer.isEnabled ? amber : Color.gray.opacity(0.4))
                                .frame(width: 5, height: 5)
                        }
                    }
                    .padding(.horizontal, 9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(isTarget ? Color(red: 0.19, green: 0.15, blue: 0.10) : cardDark)
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(isTarget ? amber : borderDark, lineWidth: isTarget ? 1.3 : 1)
                    )
                    .overlay(
                        TouchDownOverlay(
                            onTouchDown: {
                                audio.selectLayerButton(lIdx, for: chIdx, slot: activeSlot)
                                if layer.hasAudio {
                                    audio.triggerSpecificLayer(lIdx, channelIndex: chIdx, slot: activeSlot)
                                }
                            },
                            onTouchUp: {
                                if layer.hasAudio {
                                    audio.releaseChannel(chIdx)
                                }
                            }
                        )
                    )
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(10)
        .background(panelDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
    }

    // MARK: - PREVIEW & LOAD Card

    private var oneShotPreviewAndLoadCard: some View {
        let s = previewBus.settings
        let accent = previewSliderPage == .ahd ? cyan : amber
        let sampleDurMs = max(50.0, (selectedSample?.durationSec ?? 0.50) * 1000.0)
        let maxAttack = min(500.0, sampleDurMs)
        let maxHold = max(10.0, sampleDurMs - min(s.attackMs, sampleDurMs))
        let remDecay = max(10.0, sampleDurMs - min(s.attackMs + s.holdMs, sampleDurMs - 5.0))
        let decayNorm = DrumbaMath.decaySliderNorm(
            decayMs: s.decayMs,
            isFullDecay: s.isFullDecay,
            minDecayMs: 5.0,
            remainingMs: remDecay,
            sentinelMs: BrowserPreviewSettings.fullDecaySentinelMs
        )

        return ZStack(alignment: .trailing) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("PREVIEW & LOAD")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundColor(.white.opacity(0.92))

                    Text(selectedSample?.displayTitle ?? "Hover or tap a star")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(selectedSample != nil ? amber : .gray)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if let sample = selectedSample {
                        Button {
                            showTagEditorSheet = true
                        } label: {
                            Text("+TAG")
                                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                .foregroundColor(.white.opacity(0.86))
                                .padding(.horizontal, 7)
                                .frame(height: 22)
                                .background(cardDark)
                                .cornerRadius(5)
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(borderDark, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        Menu {
                            Section("Move Star to Galaxy") {
                                ForEach(SampleGalaxy.allCases) { galaxy in
                                    Button {
                                        if let updated = library.moveSample(id: sample.id, to: galaxy) {
                                            selectedSample = updated
                                        }
                                    } label: {
                                        if sample.galaxy == galaxy {
                                            Label(galaxy.displayTitle, systemImage: "checkmark")
                                        } else {
                                            Text(galaxy.displayTitle)
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(sample.galaxy.shortPickerLabel)
                                    .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 7, weight: .bold))
                            }
                            .foregroundColor(sample.galaxy.midColor)
                            .padding(.horizontal, 7)
                            .frame(height: 22)
                            .background(sample.galaxy.midColor.opacity(0.14))
                            .cornerRadius(5)
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(sample.galaxy.midColor.opacity(0.55), lineWidth: 1))
                        }
                    }

                    Button {
                        previewBus.resetFlat()
                        if selectedSample != nil {
                            previewBus.retriggerCurrent()
                        }
                    } label: {
                        Text("FLAT")
                            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(s.hasAnyActiveSetting ? .black : .gray)
                            .frame(minWidth: 58, minHeight: 22)
                            .background(s.hasAnyActiveSetting ? accent : cardDark)
                            .cornerRadius(5)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(s.hasAnyActiveSetting ? accent : borderDark, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    if let sample = selectedSample {
                        auditionOneShot(sample, forcePlay: true)
                    }
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.black.opacity(0.42))
                        if let bins = selectedSample?.waveformBins, !bins.isEmpty {
                            MiniWaveformSpark(bins: bins, color: accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                        } else {
                            Text("DRAG MAGNIFIER OVER ANY STAR TO AUDITION")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundColor(.gray.opacity(0.55))
                        }
                    }
                    .frame(height: 24)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.white.opacity(0.08), lineWidth: 1))
                }
                .buttonStyle(.plain)

                VStack(spacing: 5) {
                    if previewSliderPage == .pitchFilter {
                        previewSliderRow(
                            label: "PITCH",
                            valueText: String(format: "%+.1f st", s.pitchSemitones),
                            isActive: s.isPitchActive,
                            accent: amber,
                            value: Double(s.pitchSemitones),
                            range: -12.0...12.0,
                            onChange: { previewBus.setPitch(Float($0)) },
                            onReset: { previewBus.setPitch(0.0) }
                        )

                        previewSliderRow(
                            label: "HPF",
                            valueText: s.isHpfActive ? formatHz(s.hpfFreqHz) : "OFF",
                            isActive: s.isHpfActive,
                            accent: amber,
                            value: logFreqToNorm(s.hpfFreqHz, minHz: 20.0, maxHz: 18_000.0),
                            range: 0.0...1.0,
                            onChange: { previewBus.setHPF(normToLogFreq($0, minHz: 20.0, maxHz: 18_000.0)) },
                            onReset: { previewBus.setHPF(20.0) }
                        )

                        previewSliderRow(
                            label: "LPF",
                            valueText: s.isLpfActive ? formatHz(s.lpfFreqHz) : "OFF",
                            isActive: s.isLpfActive,
                            accent: amber,
                            value: logFreqToNorm(s.lpfFreqHz, minHz: 40.0, maxHz: 20_000.0),
                            range: 0.0...1.0,
                            onChange: { previewBus.setLPF(normToLogFreq($0, minHz: 40.0, maxHz: 20_000.0)) },
                            onReset: { previewBus.setLPF(20_000.0) }
                        )
                    } else {
                        previewSliderRow(
                            label: "ATTACK",
                            valueText: DrumbaMath.formatDurationMs(s.attackMs),
                            isActive: s.isAttackActive,
                            accent: cyan,
                            value: min(s.attackMs, maxAttack),
                            range: 0.0...max(1.0, maxAttack),
                            onChange: { previewBus.setAttack($0) },
                            onReset: { previewBus.setAttack(0.0) }
                        )

                        previewSliderRow(
                            label: "HOLD",
                            valueText: DrumbaMath.formatDurationMs(min(s.holdMs, maxHold)),
                            isActive: s.isHoldActive,
                            accent: cyan,
                            value: min(max(s.holdMs / maxHold, 0.0), 1.0),
                            range: 0.0...1.0,
                            onChange: { previewBus.setHold($0 * maxHold) },
                            onReset: { previewBus.setHold(0.0) }
                        )

                        previewSliderRow(
                            label: "DECAY",
                            valueText: s.isFullDecay ? "FULL" : DrumbaMath.formatDurationMs(s.decayMs),
                            isActive: s.isDecayActive,
                            accent: cyan,
                            value: decayNorm,
                            range: 0.0...1.0,
                            onChange: { norm in
                                let ms = DrumbaMath.decayMsFromSliderNorm(
                                    norm,
                                    minDecayMs: 5.0,
                                    remainingMs: remDecay,
                                    sentinelMs: BrowserPreviewSettings.fullDecaySentinelMs
                                )
                                if ms >= BrowserPreviewSettings.fullDecaySentinelMs - 5.0 {
                                    previewBus.setDecayFull()
                                } else {
                                    previewBus.setDecay(ms)
                                }
                            },
                            onReset: { previewBus.setDecayFull() }
                        )
                    }
                }

                HStack(spacing: 6) {
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            previewSliderPage = (previewSliderPage == .ahd) ? .pitchFilter : .ahd
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("AHD")
                                .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                            if s.isAhdActive {
                                Circle()
                                    .fill(previewSliderPage == .ahd ? Color.black : cyan)
                                    .frame(width: 5, height: 5)
                            }
                        }
                        .foregroundColor(previewSliderPage == .ahd ? .black : .white.opacity(0.88))
                        .frame(width: 78, height: 32)
                        .background(previewSliderPage == .ahd ? cyan : cardDark)
                        .cornerRadius(7)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(previewSliderPage == .ahd ? cyan : (s.isAhdActive ? cyan.opacity(0.65) : borderDark), lineWidth: 1.1)
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                            showFXDrawer.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "waveform.path.ecg")
                                .font(.system(size: 10, weight: .bold))
                            Text("FX")
                                .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                        }
                        .foregroundColor(showFXDrawer ? .black : .white.opacity(0.88))
                        .frame(width: 72, height: 32)
                        .background(showFXDrawer ? amber : cardDark)
                        .cornerRadius(7)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(showFXDrawer ? amber : borderDark, lineWidth: 1.1)
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        commitLoadSelectedOneShot()
                    } label: {
                        Text("LOAD L\(targetLayerIdx + 1)")
                            .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                            .tracking(0.6)
                            .foregroundColor(selectedSample != nil ? .black : .gray)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(selectedSample != nil ? amber : cardDark)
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
            .padding(10)

            if showFXDrawer {
                previewFXSlideOverDrawer
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(panelDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
        .clipped()
    }

    private var previewFXSlideOverDrawer: some View {
        let s = previewBus.settings
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(amber)
                    Text("PREVIEW FX RACK")
                        .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(.white)
                }
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        showFXDrawer = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundColor(.white.opacity(0.85))
                        .frame(width: 24, height: 24)
                        .background(cardDark)
                        .cornerRadius(5)
                }
                .buttonStyle(.plain)
            }

            Divider().background(borderDark)

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("AUTO-PREVIEW")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(.gray)
                    Spacer()
                    Button {
                        previewBus.autoPreviewEnabled.toggle()
                    } label: {
                        Text(previewBus.autoPreviewEnabled ? "ON" : "OFF")
                            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(previewBus.autoPreviewEnabled ? .black : .gray)
                            .padding(.horizontal, 10)
                            .frame(height: 22)
                            .background(previewBus.autoPreviewEnabled ? amber : cardDark)
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 6) {
                    fxStatusChip(title: "PITCH", active: s.isPitchActive, tint: amber)
                    fxStatusChip(title: "FILTERS", active: s.isHpfActive || s.isLpfActive, tint: amber)
                    fxStatusChip(title: "AHD", active: s.isAhdActive, tint: cyan)
                }

                Text("Send-FX slots (Drive, Crush, Verb) will dock directly into this drawer when the FX rack engine is wired.")
                    .font(.system(size: 9.5))
                    .foregroundColor(.gray)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                Button {
                    previewBus.resetFlat()
                } label: {
                    Text("RESET ALL")
                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(cardDark)
                        .cornerRadius(6)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    if let sample = selectedSample {
                        auditionOneShot(sample, forcePlay: true)
                    }
                } label: {
                    Text("AUDITION")
                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background(amber)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
                .disabled(selectedSample == nil)
            }
        }
        .padding(11)
        .frame(width: 248)
        .frame(maxHeight: .infinity)
        .background(Color(red: 0.085, green: 0.092, blue: 0.115).opacity(0.98))
        .overlay(
            Rectangle()
                .fill(amber.opacity(0.55))
                .frame(width: 1.5),
            alignment: .leading
        )
        .shadow(color: Color.black.opacity(0.65), radius: 12, x: -4, y: 0)
    }

    private func fxStatusChip(title: String, active: Bool, tint: Color) -> some View {
        Text(title)
            .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
            .foregroundColor(active ? .black : .gray)
            .frame(maxWidth: .infinity, minHeight: 20)
            .background(active ? tint : cardDark)
            .cornerRadius(4)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(active ? tint : borderDark, lineWidth: 1))
    }

    private func previewSliderRow(
        label: String,
        valueText: String,
        isActive: Bool,
        accent: Color,
        value: Double,
        range: ClosedRange<Double>,
        onChange: @escaping (Double) -> Void,
        onReset: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(isActive ? accent : .gray)
                .frame(width: 44, alignment: .leading)

            DrumbaAccentSlider(
                value: value,
                range: range,
                accentColor: isActive ? accent : Color.gray.opacity(0.75),
                onChange: { newVal in
                    onChange(newVal)
                },
                onDoubleTapReset: {
                    onReset()
                    if selectedSample != nil { previewBus.retriggerCurrent() }
                }
            )
            .frame(height: 18)

            Button {
                onReset()
                if selectedSample != nil { previewBus.retriggerCurrent() }
            } label: {
                Text(valueText)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(isActive ? accent : .gray)
                    .frame(width: 50, alignment: .trailing)
            }
            .buttonStyle(.plain)
        }
    }

    private func formatHz(_ hz: Float) -> String {
        if hz >= 1000.0 {
            return String(format: "%.1fk", hz / 1000.0)
        }
        return "\(Int(round(hz)))Hz"
    }

    private func logFreqToNorm(_ hz: Float, minHz: Double, maxHz: Double) -> Double {
        let clamped = min(max(Double(hz), minHz), maxHz)
        return log(clamped / minHz) / log(maxHz / minHz)
    }

    private func normToLogFreq(_ norm: Double, minHz: Double, maxHz: Double) -> Float {
        let t = min(max(norm, 0.0), 1.0)
        return Float(minHz * pow(maxHz / minHz, t))
    }

    private func triggerStoreComingSoon() {
        storeToastTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) {
            storeToastMessage = "Store Coming Soon"
        }
        storeToastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_400_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                storeToastMessage = nil
            }
        }
    }
}

// MARK: - ConstellationBrowserView Extension (Drum Kit Panel, Files, 2D Inspect, Floating Tags Dropdown & Actions)

extension ConstellationBrowserView {

    // MARK: - Floating TAGS Dropdown Overlay (Sits Over Current Page — Dismiss via OK or Tap Outside)

    func tagsDropdownOverlayPanel(pointerX: CGFloat, panelWidth: CGFloat) -> some View {
        let pointerH: CGFloat = 9
        let bubble = BrowserCalloutBubbleShape(pointerX: pointerX, pointerWidth: 18, pointerHeight: pointerH, cornerRadius: 11)
        let accent = activeTab == .oneShots ? cyan : amber

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "tag.fill")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(accent)

                Text(activeTab == .oneShots ? "FILTER ONE-SHOT TAGS" : "FILTER DRUM KIT TAGS")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .tracking(0.6)
                    .foregroundColor(.white)

                if activeFilterTagCount > 0 {
                    Text("\(activeFilterTagCount) ACTIVE")
                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(accent)
                        .cornerRadius(4)
                }

                Spacer()

                if activeFilterTagCount > 0 {
                    Button {
                        if activeTab == .oneShots {
                            selectedAutoTags.removeAll()
                            selectedUserTags.removeAll()
                        } else {
                            selectedKitTags.removeAll()
                        }
                    } label: {
                        Text("CLEAR ALL")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .foregroundColor(.white.opacity(0.86))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(cardDark)
                            .cornerRadius(6)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        showTagsDropdown = false
                    }
                } label: {
                    Text("OK")
                        .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                        .foregroundColor(.black)
                        .padding(.horizontal, 18)
                        .frame(height: 28)
                        .background(amber)
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }

            Divider().background(borderDark)

            ScrollView {
                if activeTab == .oneShots {
                    oneShotTagsDropdownContent
                } else {
                    drumKitTagsDropdownContent
                }
            }
            .frame(maxHeight: 370)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .padding(.top, 12 + pointerH)
        .frame(width: panelWidth, alignment: .topLeading)
        .background(
            bubble
                .fill(panelDark)
                .shadow(color: Color.black.opacity(0.72), radius: 22, x: 0, y: 10)
        )
        .overlay(
            bubble
                .stroke(accent.opacity(0.55), lineWidth: 1.25)
        )
    }

    private var oneShotTagsDropdownContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(AcousticTagCategory.allCases) { category in
                VStack(alignment: .leading, spacing: 6) {
                    Text(category.rawValue)
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundColor(cyan)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 6)], spacing: 6) {
                        ForEach(AcousticTag.tags(in: category)) { tag in
                            let isOn = selectedAutoTags.contains(tag)
                            Button {
                                if isOn { selectedAutoTags.remove(tag) }
                                else { selectedAutoTags.insert(tag) }
                            } label: {
                                Text(tag.rawValue)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(isOn ? .black : .white.opacity(0.86))
                                    .frame(maxWidth: .infinity, minHeight: 28)
                                    .background(isOn ? cyan : cardDark)
                                    .cornerRadius(14)
                                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(cyan.opacity(isOn ? 1.0 : 0.35), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Divider().background(borderDark)

            VStack(alignment: .leading, spacing: 8) {
                Text("MY CUSTOM SAMPLE TAGS")
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundColor(amber)

                HStack(spacing: 8) {
                    TextField("Create new custom tag...", text: $newTagDraft)
                        .font(.system(size: 12))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(Color.black.opacity(0.38))
                        .cornerRadius(7)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
                        .onSubmit {
                            if library.createCustomTag(newTagDraft) != nil { newTagDraft = "" }
                        }

                    Button("Add") {
                        if library.createCustomTag(newTagDraft) != nil { newTagDraft = "" }
                    }
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundColor(.black)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(amber)
                    .cornerRadius(7)
                }

                if library.customTagCatalog.isEmpty {
                    Text("No custom tags yet.")
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), spacing: 6)], spacing: 6) {
                        ForEach(library.customTagCatalog, id: \.self) { tag in
                            let isOn = selectedUserTags.contains(tag)
                            Button {
                                if isOn { selectedUserTags.remove(tag) }
                                else { selectedUserTags.insert(tag) }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(tag).lineLimit(1)
                                    Text("(\(library.sampleCount(forUserTag: tag)))")
                                        .font(.system(size: 9, design: .monospaced))
                                        .opacity(0.75)
                                }
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(isOn ? .black : .white.opacity(0.88))
                                .frame(maxWidth: .infinity, minHeight: 30)
                                .padding(.horizontal, 8)
                                .background(isOn ? amber : cardDark)
                                .cornerRadius(15)
                                .overlay(RoundedRectangle(cornerRadius: 15).stroke(amber.opacity(isOn ? 1.0 : 0.4), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    selectedUserTags.remove(tag)
                                    library.deleteCustomTag(tag)
                                } label: {
                                    Label("Delete Tag", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.bottom, 4)
    }

    private var drumKitTagsDropdownContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TextField("Create new kit tag (e.g. Boom Bap, Trap, Acoustic)...", text: $newTagDraft)
                    .font(.system(size: 12))
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Color.black.opacity(0.38))
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
                    .onSubmit {
                        if audio.createKitTag(newTagDraft) != nil { newTagDraft = "" }
                    }

                Button("Add") {
                    if audio.createKitTag(newTagDraft) != nil { newTagDraft = "" }
                }
                .font(.system(size: 11, weight: .heavy))
                .foregroundColor(.black)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .background(amber)
                .cornerRadius(7)
            }

            if audio.kitTagCatalog.catalogTags.isEmpty {
                Text("No Drum Kit tags yet.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.gray)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                    ForEach(audio.kitTagCatalog.catalogTags, id: \.self) { tag in
                        let isOn = selectedKitTags.contains(tag)
                        Button {
                            if isOn { selectedKitTags.remove(tag) }
                            else { selectedKitTags.insert(tag) }
                        } label: {
                            HStack(spacing: 4) {
                                Text(tag).lineLimit(1)
                                Text("(\(audio.kitCount(forTag: tag)))")
                                    .font(.system(size: 9, design: .monospaced))
                                    .opacity(0.75)
                            }
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(isOn ? .black : .white.opacity(0.88))
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .padding(.horizontal, 8)
                            .background(isOn ? amber : cardDark)
                            .cornerRadius(16)
                            .overlay(RoundedRectangle(cornerRadius: 16).stroke(amber.opacity(isOn ? 1.0 : 0.4), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                selectedKitTags.remove(tag)
                                audio.deleteKitTag(tag)
                            } label: {
                                Label("Delete Kit Tag", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .padding(.bottom, 4)
    }

    // MARK: - Drum Kit Bottom Action Card (Macro Load / 2D Inspect & Channel Swap)

    var drumKitBottomActionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let activeInspect = inspectedKit {
                let chName = selectedInspectChannel < activeInspect.channelNames.count
                    ? activeInspect.channelNames[selectedInspectChannel]
                    : "CH \(selectedInspectChannel + 1)"
                let hasAudio = selectedInspectChannel < activeInspect.channelHasAudio.count
                    ? activeInspect.channelHasAudio[selectedInspectChannel]
                    : false

                HStack {
                    Text("INSPECT · \(activeInspect.name.uppercased())")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundColor(MilkyWayPalette.color(for: activeInspect.colorIndex))
                        .lineLimit(1)
                    Spacer()
                    Button {
                        exitKitInspect()
                    } label: {
                        Text("BACK TO KITS")
                            .font(.system(size: 9, weight: .heavy, design: .monospaced))
                            .foregroundColor(.white.opacity(0.85))
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(cardDark)
                            .cornerRadius(5)
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(borderDark, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("CH \(selectedInspectChannel + 1): \(chName)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                    Text(hasAudio ? "Tap Swap to copy all layers & settings into CH \(chIdx + 1) [\(activeSlot.label)]" : "Selected channel is empty")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.gray)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    Button {
                        if let state = inspectedKitState {
                            audio.auditionSavedKitChannel(kitState: state, sourceChannelIndex: selectedInspectChannel)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill").font(.system(size: 10))
                            Text("AUDITION").font(.system(size: 10.5, weight: .heavy, design: .rounded))
                        }
                        .foregroundColor(.white)
                        .frame(width: 110, height: 34)
                        .background(cardDark)
                        .cornerRadius(7)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasAudio)

                    Button {
                        if let state = inspectedKitState {
                            audio.swapChannelFromSavedKit(
                                kitState: state,
                                sourceChannelIndex: selectedInspectChannel,
                                toTargetChannel: chIdx,
                                targetSlot: activeSlot
                            )
                        }
                    } label: {
                        Text("SWAP → CH \(chIdx + 1) [\(activeSlot.label)]")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(hasAudio ? .black : .gray)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(hasAudio ? cyan : cardDark)
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasAudio)
                }
            } else {
                HStack {
                    Text("DRUM KIT")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundColor(.white.opacity(0.92))
                    Spacer()
                    if selectedKit != nil {
                        Button {
                            showTagEditorSheet = true
                        } label: {
                            Text("+TAG")
                                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                .foregroundColor(.white.opacity(0.86))
                                .padding(.horizontal, 8)
                                .frame(height: 22)
                                .background(cardDark)
                                .cornerRadius(5)
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(borderDark, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        showQuickSaveKitSheet = true
                    } label: {
                        Text("+ SAVE KIT")
                            .font(.system(size: 9, weight: .heavy, design: .monospaced))
                            .foregroundColor(.black)
                            .padding(.horizontal, 9)
                            .frame(height: 22)
                            .background(amber)
                            .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                }

                if let kit = selectedKit {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(kit.name)
                            .font(.system(size: 14, weight: .heavy))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text("\(kit.activeChannelCount) Active Channels")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(MilkyWayPalette.color(for: kit.colorIndex))
                        if !kit.userTags.isEmpty {
                            Text(kit.userTags.joined(separator: " · "))
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(.gray)
                                .lineLimit(1)
                        }
                    }
                } else {
                    Text("Select any saved Drum Kit above to inspect individual channels or load the full kit.")
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                }

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    Button {
                        if let kit = selectedKit { enterKitInspect(kit) }
                    } label: {
                        Text("INSPECT")
                            .font(.system(size: 11, weight: .heavy, design: .rounded))
                            .foregroundColor(selectedKit != nil ? .white : .gray)
                            .frame(width: 110, height: 34)
                            .background(cardDark)
                            .cornerRadius(7)
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(selectedKit != nil ? cyan.opacity(0.65) : borderDark, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedKit == nil)

                    Button {
                        if let kit = selectedKit {
                            audio.loadKit(named: kit.name)
                            onClose()
                        }
                    } label: {
                        Text("LOAD FULL KIT")
                            .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                            .foregroundColor(selectedKit != nil ? .black : .gray)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(selectedKit != nil ? amber : cardDark)
                            .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                    .disabled(selectedKit == nil)
                }
            }
        }
        .padding(10)
        .background(panelDark)
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderDark, lineWidth: 1))
    }

    // MARK: - One-Shots FILES Browser (Search Bar + DRUM KITS / ONE-SHOTS Directly Below It)

    var oneShotFilesBrowserView: some View {
        let items = filteredOneShots
        return VStack(spacing: 8) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                    TextField("Search one-shots, folders, or tags...", text: $fileSearchText)
                        .font(.system(size: 12))
                        .foregroundColor(.white)
                    if !fileSearchText.isEmpty {
                        Button { fileSearchText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(.gray)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Color.black.opacity(0.35))
                .cornerRadius(7)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))

                HStack {
                    libraryTypeSwitcher(compact: false)
                    Spacer()
                    Text("\(items.count) ONE-SHOTS")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundColor(.gray)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            Divider().background(borderDark)

            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("FOLDERS")
                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(.gray)
                        .padding(.horizontal, 10)
                        .padding(.top, 6)

                    ScrollView {
                        VStack(spacing: 4) {
                            folderRowButton(title: "All Folders", count: library.samples.count, isSelected: selectedFolderID == nil) {
                                selectedFolderID = nil
                                currentSubfolderPath = ""
                            }

                            ForEach(library.linkedFolders) { folder in
                                folderRowButton(
                                    title: folder.displayName,
                                    count: folder.sampleCount,
                                    isSelected: selectedFolderID == folder.id
                                ) {
                                    selectedFolderID = folder.id
                                    currentSubfolderPath = ""
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 10)
                    }
                }
                .frame(width: 196)
                .background(Color.black.opacity(0.24))

                Rectangle().fill(borderDark).frame(width: 1)

                if items.isEmpty {
                    VStack {
                        Spacer()
                        Text("No one-shots match current filters.")
                            .font(.system(size: 12))
                            .foregroundColor(.gray)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(items) { item in
                                let isSel = (selectedSample?.id == item.id)
                                Button {
                                    auditionOneShot(item, forcePlay: true)
                                } label: {
                                    HStack(spacing: 10) {
                                        MiniWaveformSpark(bins: item.waveformBins, color: item.galaxy.midColor)
                                            .frame(width: 34, height: 22)
                                            .background(Color.black.opacity(0.4))
                                            .cornerRadius(4)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.fileName)
                                                .font(.system(size: 11.5, weight: .bold))
                                                .foregroundColor(.white)
                                                .lineLimit(1)
                                            Text("\(item.formattedInfo) · \(item.allTagLabels.prefix(3).joined(separator: ", "))")
                                                .font(.system(size: 9.5, design: .monospaced))
                                                .foregroundColor(.gray)
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 4)

                                        Text(item.galaxy.shortPickerLabel)
                                            .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                                            .foregroundColor(item.galaxy.midColor)
                                            .padding(.horizontal, 6)
                                            .frame(height: 20)
                                            .background(item.galaxy.midColor.opacity(0.14))
                                            .cornerRadius(4)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(isSel ? Color(red: 0.20, green: 0.16, blue: 0.10) : cardDark)
                                    .cornerRadius(6)
                                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(isSel ? amber : borderDark, lineWidth: isSel ? 1.2 : 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    }
                }
            }
        }
    }

    private func folderRowButton(title: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: isSelected ? .bold : .medium))
                    .foregroundColor(isSelected ? .black : .white.opacity(0.88))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(isSelected ? .black.opacity(0.75) : .gray)
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(isSelected ? amber : cardDark)
            .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Drum Kits FILES Browser (Search Bar + DRUM KITS / ONE-SHOTS Directly Below It + 2D 16-Channel Inspect)

    @ViewBuilder
    var drumKitFilesBrowserView: some View {
        if let activeInspect = inspectedKit {
            drumKit2DInspectView(kit: activeInspect)
        } else {
            let kits = filteredKits
            VStack(spacing: 8) {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                        TextField("Search saved Drum Kits or tags...", text: $kitSearchText)
                            .font(.system(size: 12))
                            .foregroundColor(.white)
                        if !kitSearchText.isEmpty {
                            Button { kitSearchText = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundColor(.gray)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Color.black.opacity(0.35))
                    .cornerRadius(7)
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))

                    HStack {
                        libraryTypeSwitcher(compact: false)
                        Spacer()
                        Text("\(kits.count) SAVED KITS")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.gray)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 10)

                Divider().background(borderDark)

                if audio.savedKitSummaries.isEmpty {
                    Spacer()
                    VStack(spacing: 10) {
                        Text("No Saved Drum Kits Yet")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundColor(.white)
                        Text("Save your current kit to build your Drum Kit library.")
                            .font(.system(size: 11.5))
                            .foregroundColor(.gray)
                        Button {
                            showQuickSaveKitSheet = true
                        } label: {
                            Text("+ Save Current Kit")
                                .font(.system(size: 11.5, weight: .heavy))
                                .foregroundColor(.black)
                                .padding(.horizontal, 16)
                                .frame(height: 34)
                                .background(amber)
                                .cornerRadius(7)
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                } else if kits.isEmpty {
                    Spacer()
                    Text("No saved Drum Kits match current filters.")
                        .font(.system(size: 12))
                        .foregroundColor(.gray)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 6) {
                            ForEach(kits) { kit in
                                let isSel = (selectedKit?.name == kit.name)
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(MilkyWayPalette.color(for: kit.colorIndex))
                                        .frame(width: 10, height: 10)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(kit.name)
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundColor(.white)
                                        Text("\(kit.activeChannelCount) CH\(kit.userTags.isEmpty ? "" : " · \(kit.userTags.joined(separator: ", "))")")
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundColor(.gray)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Button("INSPECT") {
                                        enterKitInspect(kit)
                                    }
                                    .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 10)
                                    .frame(height: 26)
                                    .background(cardDark)
                                    .cornerRadius(5)
                                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(cyan.opacity(0.6), lineWidth: 1))
                                    .buttonStyle(.plain)

                                    Button("LOAD") {
                                        audio.loadKit(named: kit.name)
                                        onClose()
                                    }
                                    .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 12)
                                    .frame(height: 26)
                                    .background(amber)
                                    .cornerRadius(5)
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(isSel ? Color(red: 0.20, green: 0.16, blue: 0.10) : cardDark)
                                .cornerRadius(7)
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(isSel ? amber : borderDark, lineWidth: 1))
                                .contentShape(Rectangle())
                                .onTapGesture { selectedKit = kit }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                    }
                }
            }
        }
    }

    private func drumKit2DInspectView(kit: SavedKitSummary) -> some View {
        let kitAccent = MilkyWayPalette.color(for: kit.colorIndex)
        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    exitKitInspect()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .heavy))
                        Text("ALL KITS")
                            .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(amber)
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)

                Circle()
                    .fill(kitAccent)
                    .frame(width: 8, height: 8)

                Text("INSPECTING: \(kit.name)")
                    .font(.system(size: 11.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer()

                libraryTypeSwitcher(compact: true)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4),
                spacing: 8
            ) {
                ForEach(0..<DrumbaConstants.channelCount, id: \.self) { chIndex in
                    let isSel = (selectedInspectChannel == chIndex)
                    let name = chIndex < kit.channelNames.count ? kit.channelNames[chIndex] : "CH \(chIndex + 1)"
                    let hasAudio = chIndex < kit.channelHasAudio.count ? kit.channelHasAudio[chIndex] : false
                    let layerSummary: String = {
                        if let savedCh = inspectedKitState?.channels.first(where: { $0.id == chIndex }),
                           let mainSlot = savedCh.auditionSlots.first {
                            let activeNames = mainSlot.layers
                                .filter { $0.isEnabled && ($0.relativeSampleFile != nil || $0.syntheticStarterIndex != nil || $0.isSyntheticStarter) }
                                .map(\.sampleName)
                            if activeNames.isEmpty { return "Empty" }
                            return "\(activeNames.count)L · \(activeNames[0])"
                        }
                        return hasAudio ? "Loaded" : "Empty"
                    }()

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("CH \(chIndex + 1)")
                                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                .foregroundColor(isSel ? amber : .gray)
                            Spacer()
                            Circle()
                                .fill(hasAudio ? (isSel ? amber : kitAccent) : Color.gray.opacity(0.28))
                                .frame(width: 6, height: 6)
                        }

                        Text(name)
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(hasAudio ? .white : .gray.opacity(0.55))
                            .lineLimit(1)

                        Text(layerSummary)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundColor(isSel ? amber.opacity(0.95) : .gray)
                            .lineLimit(1)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
                    .background(
                        isSel
                            ? Color(red: 0.21, green: 0.17, blue: 0.10)
                            : (hasAudio ? cardDark : Color.black.opacity(0.25))
                    )
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(
                                isSel ? amber : (hasAudio ? kitAccent.opacity(0.35) : borderDark.opacity(0.6)),
                                lineWidth: isSel ? 1.5 : 1
                            )
                    )
                    .overlay(
                        TouchDownOverlay(
                            onTouchDown: {
                                selectedInspectChannel = chIndex
                                if hasAudio, let state = inspectedKitState {
                                    audio.auditionSavedKitChannel(kitState: state, sourceChannelIndex: chIndex)
                                }
                            },
                            onTouchUp: {}
                        )
                    )
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            Spacer(minLength: 0)
        }
    }

    // MARK: - Core Actions

    func auditionOneShot(_ sample: SampleItem, forcePlay: Bool) {
        selectedSample = sample
        guard let url = library.resolveFileURL(for: sample) else {
            library.lastLibraryError = "File unavailable: \(sample.fileName)"
            return
        }
        previewBus.audition(sample: sample, fileURL: url, forcePlay: forcePlay)
    }

    func commitLoadSelectedOneShot() {
        guard let sample = selectedSample else { return }
        guard let url = library.resolveFileURL(for: sample) else {
            library.lastLibraryError = "Could not open \(sample.fileName)."
            return
        }
        previewBus.stop()
        audio.loadSampleFromBrowser(
            fileURL: url,
            toChannel: chIdx,
            slot: activeSlot,
            layerIndex: targetLayerIdx,
            applyPreviewSettings: true,
            previewSettings: previewBus.settings
        )
        audio.triggerSpecificLayer(targetLayerIdx, channelIndex: chIdx, slot: activeSlot)
    }

    func triggerRandomSelection() {
        if activeTab == .oneShots {
            let base = filteredOneShots
            let pool: [SampleItem] = (!isUniverseMode && focusedGalaxy != nil)
                ? base.filter { $0.galaxy == focusedGalaxy }
                : base
            guard !pool.isEmpty else { return }

            let candidates = (pool.count > 1 && selectedSample != nil)
                ? pool.filter { $0.id != selectedSample?.id }
                : pool
            guard let picked = candidates.randomElement() else { return }
            auditionOneShot(picked, forcePlay: true)
            sunPulseTrigger = UUID()
        } else {
            if let activeInspect = inspectedKit, let state = inspectedKitState {
                let activeChannels = (0..<DrumbaConstants.channelCount).filter {
                    $0 < activeInspect.channelHasAudio.count && activeInspect.channelHasAudio[$0]
                }
                guard !activeChannels.isEmpty else { return }
                let candidates = activeChannels.count > 1
                    ? activeChannels.filter { $0 != selectedInspectChannel }
                    : activeChannels
                if let picked = candidates.randomElement() {
                    selectedInspectChannel = picked
                    audio.auditionSavedKitChannel(kitState: state, sourceChannelIndex: picked)
                }
            } else {
                let pool = filteredKits
                guard !pool.isEmpty else { return }
                let candidates = (pool.count > 1 && selectedKit != nil)
                    ? pool.filter { $0.name != selectedKit?.name }
                    : pool
                if let picked = candidates.randomElement() {
                    selectedKit = picked
                }
            }
        }
    }

    func enterKitInspect(_ kit: SavedKitSummary) {
        guard let state = audio.loadKitForInspect(named: kit.name) else {
            audio.reportError("Could not inspect '\(kit.name)'.")
            return
        }
        selectedKit = kit
        inspectedKit = kit
        inspectedKitState = state
        if let firstActive = kit.channelHasAudio.firstIndex(of: true) {
            selectedInspectChannel = firstActive
        } else {
            selectedInspectChannel = 0
        }
    }

    func exitKitInspect() {
        previewBus.stop()
        inspectedKit = nil
        inspectedKitState = nil
    }
}

// MARK: - Callout Bubble Shape for Floating TAGS Dropdown

private struct BrowserCalloutBubbleShape: Shape {
    var pointerX: CGFloat
    var pointerWidth: CGFloat = 18
    var pointerHeight: CGFloat = 9
    var cornerRadius: CGFloat = 11

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, min(rect.width * 0.5, (rect.height - pointerHeight) * 0.5))
        let halfW = pointerWidth * 0.5
        let clampedX = min(max(pointerX, r + halfW + 4), rect.width - r - halfW - 4)
        let topY = pointerHeight

        var p = Path()
        p.move(to: CGPoint(x: r, y: topY))
        p.addLine(to: CGPoint(x: clampedX - halfW, y: topY))
        p.addLine(to: CGPoint(x: clampedX, y: 0))
        p.addLine(to: CGPoint(x: clampedX + halfW, y: topY))
        p.addLine(to: CGPoint(x: rect.width - r, y: topY))
        p.addArc(
            center: CGPoint(x: rect.width - r, y: topY + r),
            radius: r,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.width, y: rect.height - r))
        p.addArc(
            center: CGPoint(x: rect.width - r, y: rect.height - r),
            radius: r,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: r, y: rect.height))
        p.addArc(
            center: CGPoint(x: r, y: rect.height - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: 0, y: topY + r))
        p.addArc(
            center: CGPoint(x: r, y: topY + r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )
        p.closeSubpath()
        return p
    }
}

// MARK: - Browser Utility Sheets

private struct BrowserSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var audio: AudioEngine
    @ObservedObject var library: SampleLibraryManager
    @Binding var gyroEnabled: Bool
    let onRequestLinkFolder: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("Constellation Motion & Analysis") {
                    Toggle("Gyro 3D Parallax", isOn: $gyroEnabled)
                    Toggle("Use Filename Hints During Scan", isOn: Binding(
                        get: { library.useFilenameHints },
                        set: { library.setUseFilenameHints($0) }
                    ))
                }

                Section("Linked Sample Folders (\(library.linkedFolders.count))") {
                    ForEach(library.linkedFolders) { folder in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(folder.displayName).font(.subheadline.bold())
                                Text("\(folder.sampleCount) one-shots").font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            Button("Rescan") {
                                library.rescanFolder(id: folder.id, forceReanalyze: true)
                            }
                            .buttonStyle(.bordered)

                            if !SampleLibraryManager.isInternalFolder(folder.id) {
                                Button(role: .destructive) {
                                    library.unlinkFolder(id: folder.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }

                    Button("+ Link New iPad Folder") {
                        onRequestLinkFolder()
                    }
                }

                Section("Rolling Backups & Diagnostics") {
                    HStack {
                        Text("Library Rolling Backups")
                        Spacer()
                        Text("\(library.rollingBackupCount) / 3").foregroundColor(.secondary)
                    }
                    HStack {
                        Text("Kit Session Rolling Backups")
                        Spacer()
                        Text("\(audio.sessionRollingBackupCount) / 3").foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("Browser Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

private struct BrowserItemTagEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let activeTab: BrowserLibraryTab
    let sample: SampleItem?
    let kit: SavedKitSummary?
    @ObservedObject var audio: AudioEngine
    @ObservedObject var library: SampleLibraryManager
    let amber: Color

    @State private var newTagInput: String = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    TextField("Add new tag...", text: $newTagInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { addTag() }
                    Button("Add") { addTag() }
                        .buttonStyle(.borderedProminent)
                        .tint(amber)
                }

                if activeTab == .oneShots, let item = sample {
                    Text("Tags for \(item.fileName)")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                            ForEach(library.customTagCatalog, id: \.self) { tag in
                                let current = library.samples.first(where: { $0.id == item.id })?.userTags ?? item.userTags
                                let isOn = current.contains(tag)
                                Button {
                                    library.toggleUserTag(tag, onSampleID: item.id)
                                } label: {
                                    Text(tag)
                                        .font(.caption.bold())
                                        .foregroundColor(isOn ? .black : .white)
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                        .background(isOn ? amber : Color.white.opacity(0.08))
                                        .cornerRadius(16)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else if activeTab == .drumKits, let activeKit = kit {
                    Text("Tags for \(activeKit.name)")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                            ForEach(audio.kitTagCatalog.catalogTags, id: \.self) { tag in
                                let current = audio.kitTagCatalog.tagsByKitName[activeKit.name] ?? []
                                let isOn = current.contains(tag)
                                Button {
                                    audio.toggleKitTag(tag, onKitNamed: activeKit.name)
                                } label: {
                                    Text(tag)
                                        .font(.caption.bold())
                                        .foregroundColor(isOn ? .black : .white)
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                        .background(isOn ? amber : Color.white.opacity(0.08))
                                        .cornerRadius(16)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Spacer()
            }
            .padding(16)
            .navigationTitle("Edit Tags")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func addTag() {
        let clean = newTagInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if activeTab == .oneShots, let item = sample {
            if let created = library.createCustomTag(clean) {
                library.toggleUserTag(created, onSampleID: item.id)
            }
        } else if activeTab == .drumKits, let activeKit = kit {
            if let created = audio.createKitTag(clean) {
                audio.toggleKitTag(created, onKitNamed: activeKit.name)
            }
        }
        newTagInput = ""
    }
}

private struct QuickSaveKitFromBrowserSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var audio: AudioEngine
    let amber: Color

    @State private var kitName: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Kit Name") {
                    TextField("Enter kit name...", text: $kitName)
                        .onSubmit { saveAndDismiss() }
                }
            }
            .navigationTitle("Save Current Drum Kit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { saveAndDismiss() }
                        .disabled(kitName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                kitName = audio.currentKitName
            }
        }
        .preferredColorScheme(.dark)
    }

    private func saveAndDismiss() {
        let clean = kitName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        audio.saveKit(named: clean)
        dismiss()
    }
}