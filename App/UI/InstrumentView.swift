import SwiftUI
import UniformTypeIdentifiers

// MARK: - Anchor Preference Key for Options Callout & Live Left-Sidebar Cutout

private struct EditOverlayAnchors {
    var optionsButton: Anchor<CGRect>? = nil
    var slotButtons: Anchor<CGRect>? = nil
    var bankAndChannels: Anchor<CGRect>? = nil
}

private struct EditOverlayAnchorsKey: PreferenceKey {
    static var defaultValue = EditOverlayAnchors()
    static func reduce(value: inout EditOverlayAnchors, nextValue: () -> EditOverlayAnchors) {
        let next = nextValue()
        if let o = next.optionsButton { value.optionsButton = o }
        if let s = next.slotButtons { value.slotButtons = s }
        if let b = next.bankAndChannels { value.bankAndChannels = b }
    }
}

// MARK: - Reusable Instrument Interface (Shared by Standalone App & Future AUv3)

struct InstrumentView: View {
    @ObservedObject var audio: AudioEngine
    @Binding var showSaveKitSheet: Bool
    @Binding var showSoundBrowser: Bool
    @Binding var browserTab: BrowserLibraryTab

    @StateObject private var sampleLibrary = SampleLibraryManager()

    @State private var showFileImporter = false
    @State private var showAuditionFileImporter = false
    @State private var importTarget: ImportTarget? = nil
    @State private var showVelocityZonesSheet = false
    @State private var showAuditionManager = false
    @State private var showSaveOneShotSheet = false
    @State private var showClearAllConfirm = false

    // Channel rename state
    @State private var showRenameChannelAlert = false
    @State private var channelRenameDraft = ""

    // Custom themed dropdown state
    @State private var showCopyPastePopover = false
    @State private var showOptionsPopover = false
    @State private var showVelocityPopover = false

    // Placeholder per-layer Time Stretch toggle state (ready for future DSP wiring)
    @State private var timeStretchEnabledKeys: Set<String> = []

    // Multi-touch hold modifiers
    @State private var isChannelSoloHeld = false
    @State private var isChannelMuteHeld = false
    @State private var isLayerMuteHeld = false
    @State private var isLayerSoloHeld = false

    private var theme: DrumbaThemePalette { DrumbaTheme.current }
    private var panelDark: Color { theme.panelFill }
    private var cardDark: Color { theme.cardFill }
    private var borderDark: Color { theme.panelBorder }
    private var amber: Color { theme.layerAccent }
    private var cyan: Color { theme.allAccent }
    private var loopMint: Color { theme.loopMarker }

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

    private var isAllMode: Bool {
        guard !audio.channels.isEmpty else { return false }
        return audio.channels[chIdx].slots[sIdx].activeLayerIndex == -1
    }

    private var scopeAccent: Color {
        isAllMode ? cyan : amber
    }

    private var currentTimeStretchKey: String {
        "\(chIdx)-\(sIdx)-\(editLayerIdx)"
    }

    private var isCurrentLayerTimeStretchOn: Bool {
        timeStretchEnabledKeys.contains(currentTimeStretchKey)
    }

    private var dismissScrimRect: some View {
        Color.black.opacity(0.28)
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeOut(duration: 0.12)) {
                    showOptionsPopover = false
                }
            }
    }

    var body: some View {
        ZStack {
            if !audio.channels.isEmpty {
                HStack(spacing: 10) {
                    leftSidebar
                        .frame(width: 174)

                    centerPanel
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    GlobalStereoMeterRail(meters: audio.meters, engineTitle: "SAMPLER")
                        .frame(width: 92)
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .blur(radius: showSoundBrowser ? 2 : 0)
            }

            if showSoundBrowser {
                ConstellationBrowserView(
                    audio: audio,
                    library: sampleLibrary,
                    previewBus: audio.previewBus,
                    activeTab: $browserTab,
                    onClose: {
                        withAnimation(.easeOut(duration: 0.14)) {
                            showSoundBrowser = false
                        }
                    }
                )
                .transition(.opacity)
            }
        }
        .overlayPreferenceValue(EditOverlayAnchorsKey.self) { anchors in
            if showOptionsPopover, !audio.channels.isEmpty, let optAnchor = anchors.optionsButton {
                GeometryReader { proxy in
                    let btnRect = proxy[optAnchor]
                    let liveRect: CGRect = {
                        var combined: CGRect? = nil
                        if let sAnchor = anchors.slotButtons {
                            combined = proxy[sAnchor].insetBy(dx: -6, dy: -4)
                        }
                        if let bAnchor = anchors.bankAndChannels {
                            let br = proxy[bAnchor]
                            combined = combined?.union(br) ?? br
                        }
                        return combined ?? .zero
                    }()

                    let minPanelLeft = liveRect.width > 0 ? (liveRect.maxX + 10) : 12
                    let maxPanelW = max(480, proxy.size.width - minPanelLeft - 12)
                    let panelW = min(740, maxPanelW)
                    let panelLeft = max(minPanelLeft, btnRect.maxX - panelW)
                    let panelTop = btnRect.maxY + 3
                    let pointerX = btnRect.midX - panelLeft

                    ZStack(alignment: .topLeading) {
                        // 4-part dismiss scrim leaves MAIN/A/B/C, BANK 1/2, and CH 1–8 completely live & touch-through
                        if liveRect.width > 1 && liveRect.height > 1 {
                            let topH = max(0, liveRect.minY)
                            if topH > 0 {
                                dismissScrimRect
                                    .frame(width: proxy.size.width, height: topH)
                                    .position(x: proxy.size.width * 0.5, y: topH * 0.5)
                            }

                            let bottomH = max(0, proxy.size.height - liveRect.maxY)
                            if bottomH > 0 {
                                dismissScrimRect
                                    .frame(width: proxy.size.width, height: bottomH)
                                    .position(x: proxy.size.width * 0.5, y: liveRect.maxY + bottomH * 0.5)
                            }

                            let leftW = max(0, liveRect.minX)
                            if leftW > 0 {
                                dismissScrimRect
                                    .frame(width: leftW, height: liveRect.height)
                                    .position(x: leftW * 0.5, y: liveRect.midY)
                            }

                            let rightW = max(0, proxy.size.width - liveRect.maxX)
                            if rightW > 0 {
                                dismissScrimRect
                                    .frame(width: rightW, height: liveRect.height)
                                    .position(x: liveRect.maxX + rightW * 0.5, y: liveRect.midY)
                            }
                        } else {
                            dismissScrimRect
                                .ignoresSafeArea()
                        }

                        WaveformOptionsCalloutPanel(
                            audio: audio,
                            channelIndex: chIdx,
                            slot: activeSlot,
                            isAllMode: isAllMode,
                            amber: amber,
                            cyan: cyan,
                            scopeAccent: scopeAccent,
                            pointerX: pointerX,
                            panelWidth: panelW,
                            onEditVelocityZones: {
                                presentVelocityZonesAfterPopoverDismiss()
                            },
                            onDismiss: {
                                withAnimation(.easeOut(duration: 0.12)) {
                                    showOptionsPopover = false
                                }
                            }
                        )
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
                    importTarget = target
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
                handleAudioImportResult(result)
            }
            .preferredColorScheme(.dark)
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.audio]
        ) { result in
            handleAudioImportResult(result)
        }
        .sheet(isPresented: $showVelocityZonesSheet) {
            VelocityZonesSheet(audio: audio, channelIndex: chIdx, slot: activeSlot, amber: amber)
        }
        .sheet(isPresented: $showSaveOneShotSheet) {
            SaveOneShotSheet(
                audio: audio,
                library: sampleLibrary,
                channelIndex: chIdx,
                slot: activeSlot,
                initialScope: isAllMode ? .all : .layer(editLayerIdx),
                amber: amber
            )
            .modifier(ExpandedModalSheetModifier())
        }
        .alert("Clear All Layers?", isPresented: $showClearAllConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Clear Slot", role: .destructive) {
                audio.clearSlot(AuditionSlotRef(channelIndex: chIdx, slot: activeSlot))
            }
        } message: {
            Text("This removes all 4 layers in CH \(chIdx + 1) [\(activeSlot.label)].")
        }
        .alert("Rename Channel \(chIdx + 1)", isPresented: $showRenameChannelAlert) {
            TextField("Channel name", text: $channelRenameDraft)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                commitChannelRename()
            }
        } message: {
            Text("Enter a new label for CH \(chIdx + 1).")
        }
    }

    private func handleAudioImportResult(_ result: Result<URL, Error>) {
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
            audio.reportError("Import error: \(error.localizedDescription)")
        }
        importTarget = nil
    }

    private func commitChannelRename() {
        audio.renameChannel(channelRenameDraft, channelIndex: chIdx)
    }

    private func presentVelocityZonesAfterPopoverDismiss() {
        showOptionsPopover = false
        showVelocityPopover = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            showVelocityZonesSheet = true
        }
    }

    // MARK: - Left Sidebar (Audition + A/B/C + Bank 1/2 + 8 Mini-VU Lanes + Hold-Modifier SOLO/MUTE)

    private var leftSidebar: some View {
        let anyChannelSoloed = audio.channels.contains(where: { $0.isSoloed })
        let anyChannelMuted = audio.channels.contains(where: { $0.isMuted })

        return VStack(spacing: 6) {
            VStack(spacing: 6) {
                Button(action: {
                    showOptionsPopover = false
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
                .transformAnchorPreference(key: EditOverlayAnchorsKey.self, value: .bounds) { value, anchor in
                    value.slotButtons = anchor
                }
            }
            .padding(6)
            .background(panelDark)
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderDark, lineWidth: 1))

            VStack(spacing: 6) {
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
            }
            .frame(maxHeight: .infinity)
            .transformAnchorPreference(key: EditOverlayAnchorsKey.self, value: .bounds) { value, anchor in
                value.bankAndChannels = anchor
            }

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

    private func bankButton(title: String, bank: Int) -> some View {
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

    private func laneRow(idx: Int) -> some View {
        let ch = audio.channels[idx]
        let slotData = ch.slots[sIdx]
        let isSelected = audio.selectedChannelId == idx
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

    // MARK: - Center Panel (Top Actions + EFFECTS RACK + Waveform / 2x2 ALL / Pre-EQ + Equal-Height Bottom Cards)

    private var centerPanel: some View {
        let ch = audio.channels[chIdx]
        let slotData = ch.slots[sIdx]
        let activeLayer = slotData.layers[editLayerIdx]
        let containerBorder = isAllMode ? theme.allBorder : theme.layerBorder.opacity(0.75)
        let containerTint = isAllMode ? theme.allSurfaceTint : Color.clear

        return GeometryReader { geo in
            let bottomCardsHeight = min(max(geo.size.height * 0.36, 224), 258)

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    actionButton("Sounds") {
                        showOptionsPopover = false
                        browserTab = .oneShots
                        withAnimation(.easeOut(duration: 0.15)) {
                            showSoundBrowser = true
                        }
                    }
                    copyPasteMenuButton
                    actionButton("Save") {
                        showOptionsPopover = false
                        showSaveOneShotSheet = true
                    }
                    actionButton("Bounce") {}

                    Spacer(minLength: 8)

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

                    effectsRackButton
                }

                VStack(spacing: 8) {
                    layerHeaderStrip

                    if audio.centerViewMode == .preEQ {
                        PreEQDisplayView(
                            engine: audio,
                            channelIndex: chIdx,
                            slot: activeSlot,
                            layerIndex: editLayerIdx,
                            isAllMode: isAllMode
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if isAllMode {
                        AllLayersWaveformGridView(
                            audio: audio,
                            channelIndex: chIdx,
                            slot: activeSlot,
                            editLayerIndex: editLayerIdx,
                            amber: amber,
                            onSelectLayer: { targetLayer in
                                audio.setEditLayerIndex(targetLayer, for: chIdx, slot: activeSlot)
                            },
                            onRequestImport: { targetLayer in
                                audio.setEditLayerIndex(targetLayer, for: chIdx, slot: activeSlot)
                                importTarget = ImportTarget(channelIndex: chIdx, slot: activeSlot, layerIndex: targetLayer)
                                showFileImporter = true
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        WaveformDisplayView(
                            audio: audio,
                            channelIndex: chIdx,
                            slot: activeSlot,
                            layerIndex: editLayerIdx,
                            amber: amber,
                            onRequestImport: {
                                importTarget = ImportTarget(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                                showFileImporter = true
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    modeAndLayersStrip
                }
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    ZStack {
                        panelDark
                        containerTint
                    }
                )
                .cornerRadius(10)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(containerBorder, lineWidth: isAllMode ? 1.35 : 1.0)
                )

                HStack(spacing: 10) {
                    if isAllMode {
                        allEnvelopeSlidersCard
                        AllEnvelopeGraphView(
                            attackMs: ch.allAttackMs,
                            holdMs: ch.allHoldMs,
                            decayMs: ch.allDecayMs,
                            isFullDecay: ch.allIsFullDecay,
                            spanMs: ch.allEnvelopeSpanMs(for: activeSlot),
                            accentColor: cyan,
                            onAttackChange: { audio.setChannelAllAttack($0, channelIndex: chIdx) },
                            onHoldChange: { audio.setChannelAllHold($0, channelIndex: chIdx) },
                            onDecayChange: { audio.setChannelAllDecay($0, channelIndex: chIdx) },
                            onSetFullDecay: { audio.setChannelAllDecayFull(channelIndex: chIdx) }
                        )
                    } else {
                        layerEnvelopeCard
                            .opacity(activeLayer.isEnabled ? 1.0 : 0.6)
                        sampleCard
                            .opacity(activeLayer.isEnabled ? 1.0 : 0.6)
                    }
                }
                .frame(height: bottomCardsHeight)
            }
        }
    }

    // MARK: - Standout EFFECTS RACK Button (AUDITION / LOAD Accent Style, Right-Aligned Above Options)

    private var effectsRackButton: some View {
        Button(action: {
            showOptionsPopover = false
        }) {
            HStack(spacing: 8) {
                Image(systemName: "slider.vertical.3")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(amber)
                Text("EFFECTS RACK")
                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                    .tracking(1.1)
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(amber.opacity(0.92))
            }
            .padding(.horizontal, 14)
            .frame(width: 214, height: 34)
            .background(Color(red: 0.20, green: 0.15, blue: 0.09))
            .cornerRadius(7)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(amber.opacity(0.88), lineWidth: 1.3)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Custom Themed Copy/Paste Dropdown Button

    private var copyPasteMenuButton: some View {
        Button {
            showOptionsPopover = false
            showCopyPastePopover.toggle()
        } label: {
            HStack(spacing: 5) {
                Text("Copy/Paste")
                    .font(.system(size: 12, weight: .semibold))
                if audio.clipboard.hasSound || audio.clipboard.hasSettings {
                    Circle()
                        .fill(amber)
                        .frame(width: 5, height: 5)
                }
                Image(systemName: showCopyPastePopover ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundColor(showCopyPastePopover ? amber : .gray)
            }
            .foregroundColor(showCopyPastePopover ? amber : .white.opacity(0.92))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(showCopyPastePopover ? amber.opacity(0.14) : cardDark)
            .cornerRadius(7)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(showCopyPastePopover ? amber.opacity(0.85) : borderDark, lineWidth: showCopyPastePopover ? 1.3 : 1)
            )
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showCopyPastePopover, arrowEdge: .top) {
            CopyPasteDropdownView(
                audio: audio,
                channelIndex: chIdx,
                slot: activeSlot,
                layerIndex: editLayerIdx,
                amber: amber,
                scopeAccent: scopeAccent,
                onDismiss: { showCopyPastePopover = false }
            )
            .presentationBackground(panelDark)
            .preferredColorScheme(.dark)
        }
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white.opacity(0.9))
                .padding(.horizontal, 15)
                .frame(height: 34)
                .background(cardDark)
                .cornerRadius(7)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(borderDark, lineWidth: 1))
        }
    }

    // MARK: - Waveform Header Strip (Tap-to-Rename + Matched 12pt Bold Gain Label + Anchored Horizontal Options Menu)

    private var layerHeaderStrip: some View {
        let ch = audio.channels[chIdx]
        let slotData = ch.slots[sIdx]
        let layer = slotData.layers[editLayerIdx]

        let currentGainDb: Float = isAllMode ? ch.allGainDb : layer.gainTrimDb
        let gainTitle = isAllMode ? "ALL GAIN" : "L\(editLayerIdx + 1) GAIN"
        let gainLabel = abs(currentGainDb) < 0.05
            ? "0.0 dB"
            : String(format: "%+.1f dB", currentGainDb)

        let canClearScope: Bool = isAllMode
            ? slotData.layers.contains(where: { $0.hasAudio })
            : layer.hasAudio

        let isPolarityInverted: Bool = isAllMode ? ch.allInvertPolarity : layer.invertPolarity
        let showVelocityChip = isAllMode && slotData.layerPlayMode == .velocity

        return HStack(spacing: 4) {
            // 1. Fixed-Width Left Cluster: Tap-to-Rename Auto-Scanning Channel Name + Locked Scope Pill + Reserved Slot Badge
            HStack(spacing: 6) {
                Button {
                    channelRenameDraft = ch.name
                    showRenameChannelAlert = true
                } label: {
                    MarqueeScrollingText(
                        text: "CH \(chIdx + 1): \(ch.name)",
                        font: .system(size: 12, weight: .bold),
                        color: .white,
                        initialHoldSec: 2.0,
                        endHoldSec: 1.0,
                        pixelsPerSecond: 34.0
                    )
                    .padding(.horizontal, 6)
                    .frame(width: 120, height: 26)
                    .background(Color.white.opacity(0.05))
                    .cornerRadius(5)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .stroke(Color.white.opacity(0.13), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                ScopeBadgePill(
                    isAllMode: isAllMode,
                    layerIndex: editLayerIdx,
                    style: .header,
                    isSpinningGlobe: isAllMode
                )

                ZStack {
                    if activeSlot != .main {
                        Text(activeSlot.label)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(.black)
                            .frame(width: 24, height: 24)
                            .background(cyan)
                            .cornerRadius(5)
                    }
                }
                .frame(width: 24, height: 24)
            }

            Spacer(minLength: 4)

            // 2. Fixed-Width Gain Cluster (Font Matched 1:1 to CH X: NAME Title — Original Colors Preserved)
            HStack(spacing: 7) {
                Text(gainTitle)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(isAllMode ? cyan.opacity(0.9) : Color.gray)
                    .lineLimit(1)
                    .frame(width: 68, alignment: .trailing)

                DrumbaAccentSlider(
                    value: Double(currentGainDb),
                    range: -24.0...12.0,
                    accentColor: scopeAccent,
                    onChange: { newVal in
                        if isAllMode {
                            audio.setChannelAllGainDb(Float(newVal), channelIndex: chIdx)
                        } else {
                            audio.setLayerGainTrim(Float(newVal), channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                        }
                    },
                    onDoubleTapReset: {
                        if isAllMode {
                            audio.setChannelAllGainDb(0.0, channelIndex: chIdx)
                        } else {
                            audio.setLayerGainTrim(0.0, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                        }
                    }
                )
                .frame(width: 114)

                Button(action: {
                    if isAllMode {
                        audio.setChannelAllGainDb(0.0, channelIndex: chIdx)
                    } else {
                        audio.setLayerGainTrim(0.0, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    }
                }) {
                    Text(gainLabel)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(abs(currentGainDb) >= 0.05 ? scopeAccent : .white.opacity(0.85))
                        .frame(width: 54, alignment: .trailing)
                }
                .buttonStyle(.plain)
            }
            .opacity((isAllMode || layer.isEnabled) ? 1.0 : 0.45)

            Spacer(minLength: 4)

            // 3. Locked CLEAR Button
            Button {
                if isAllMode {
                    showClearAllConfirm = true
                } else {
                    audio.clearLayer(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "trash")
                        .font(.system(size: 10, weight: .bold))
                    Text("CLEAR")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                }
                .foregroundColor(canClearScope ? Color(red: 0.96, green: 0.44, blue: 0.42) : Color.gray.opacity(0.45))
                .frame(width: 68, height: 28)
                .background(canClearScope ? Color(red: 0.24, green: 0.11, blue: 0.12) : Color(red: 0.14, green: 0.15, blue: 0.17))
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(canClearScope ? Color(red: 0.85, green: 0.28, blue: 0.28).opacity(0.65) : borderDark, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(!canClearScope)

            Spacer(minLength: 4)

            // 4. Fixed-Width Right Cluster (Reserved Custom VEL Popover + Locked Polarity Ø + Anchored Options Callout)
            HStack(spacing: 6) {
                ZStack {
                    if showVelocityChip {
                        Button {
                            showOptionsPopover = false
                            showVelocityPopover.toggle()
                        } label: {
                            Text("VEL \(slotData.testVelocity)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(showVelocityPopover ? .black : cyan)
                                .frame(width: 60, height: 28)
                                .background(showVelocityPopover ? cyan : Color(red: 0.12, green: 0.18, blue: 0.22))
                                .cornerRadius(6)
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(cyan.opacity(0.75), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showVelocityPopover, arrowEdge: .top) {
                            VelocityTestDropdownView(
                                audio: audio,
                                channelIndex: chIdx,
                                slot: activeSlot,
                                cyan: cyan,
                                onEditVelocityZones: { presentVelocityZonesAfterPopoverDismiss() },
                                onDismiss: { showVelocityPopover = false }
                            )
                            .presentationBackground(panelDark)
                            .preferredColorScheme(.dark)
                        }
                    }
                }
                .frame(width: 60, height: 28)

                // Polarity Invert (Ø) toggle directly beside Options
                Button {
                    if isAllMode {
                        audio.toggleChannelAllPolarity(channelIndex: chIdx)
                    } else {
                        audio.toggleLayerPolarity(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    }
                } label: {
                    Text("Ø")
                        .font(.system(size: 13.5, weight: .heavy, design: .rounded))
                        .foregroundColor(isPolarityInverted ? .black : .white.opacity(0.86))
                        .frame(width: 30, height: 28)
                        .background(isPolarityInverted ? scopeAccent : Color(red: 0.18, green: 0.19, blue: 0.22))
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(isPolarityInverted ? scopeAccent : Color.white.opacity(0.15), lineWidth: isPolarityInverted ? 1.3 : 1)
                        )
                }
                .buttonStyle(.plain)
                .opacity((isAllMode || layer.isEnabled) ? 1.0 : 0.45)

                // Anchored Horizontal Options Dropdown Trigger
                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        showOptionsPopover.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Options")
                            .font(.system(size: 11, weight: .semibold))
                        Image(systemName: showOptionsPopover ? "chevron.up" : "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .foregroundColor(showOptionsPopover ? scopeAccent : .white.opacity(0.9))
                    .frame(width: 80, height: 28)
                    .background(showOptionsPopover ? scopeAccent.opacity(0.16) : Color(red: 0.18, green: 0.19, blue: 0.22))
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(showOptionsPopover ? scopeAccent : Color.white.opacity(0.15), lineWidth: showOptionsPopover ? 1.3 : 1)
                    )
                }
                .buttonStyle(.plain)
                .transformAnchorPreference(key: EditOverlayAnchorsKey.self, value: .bounds) { value, anchor in
                    value.optionsButton = anchor
                }
            }
        }
    }

    // MARK: - Bottom Bar: Raised/Elongated ALL / 1–4 / M / S + 500Hz–1kHz Aligned PRE-EQ & Matched PAN + Quality (72×32 = FREEZE)

    private var modeAndLayersStrip: some View {
        let ch = audio.channels[chIdx]
        let slotData = ch.slots[sIdx]
        let layer = slotData.layers[editLayerIdx]

        let eqIsActiveForScope = isAllMode ? ch.allEqEnabled : (layer.isEnabled && layer.eqEnabled)
        let eqViewOpen = (audio.centerViewMode == .preEQ)

        let bannerFill: Color = {
            if isLayerMuteHeld { return theme.muteRed }
            if isLayerSoloHeld { return theme.soloAmber }
            return isAllMode ? cyan : amber
        }()

        let bannerTitle: String = {
            if isLayerMuteHeld { return "MUTE LAYER" }
            if isLayerSoloHeld { return "SOLO LAYER" }
            if isAllMode {
                return slotData.layerPlayMode == .stack
                    ? "ALL LAYERS"
                    : "ALL LAYERS · \(slotData.layerPlayMode.shortLabel)"
            }
            return "LAYERS"
        }()

        let bannerTextColor: Color = isLayerMuteHeld ? .white : .black

        return GeometryReader { geo in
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
            let sliderW = min(220, max(116, w - sliderStartX - rightReserve))
            let layersClusterW = min(456, max(320, badgeStartX - 24))

            HStack(alignment: .center, spacing: 0) {
                // Left Cluster: Slightly elongated & taller ALL / 1–4 / M / S + Divider
                HStack(alignment: .center, spacing: 0) {
                    VStack(spacing: 4) {
                        HStack(spacing: 4) {
                            layerButton(label: "ALL", index: -1)
                            ForEach(0..<4, id: \.self) { idx in
                                layerButton(label: "\(idx + 1)", index: idx)
                            }

                            HoldModifierButton(
                                title: "M",
                                isHeld: $isLayerMuteHeld,
                                hasActiveTargets: audio.hasAnyMutedLayer(channelIndex: chIdx, slot: activeSlot),
                                activeColor: theme.muteRed,
                                compact: true
                            )
                            .frame(maxWidth: .infinity, minHeight: 42, maxHeight: 42)

                            HoldModifierButton(
                                title: "S",
                                isHeld: $isLayerSoloHeld,
                                hasActiveTargets: audio.hasAnySoloedLayer(channelIndex: chIdx, slot: activeSlot),
                                activeColor: theme.soloAmber,
                                compact: true
                            )
                            .frame(maxWidth: .infinity, minHeight: 42, maxHeight: 42)
                        }

                        HStack(spacing: 5) {
                            if isAllMode && !isLayerMuteHeld && !isLayerSoloHeld {
                                WireframeGlobeIcon(size: 10, color: .black, isSpinning: true)
                            }
                            Text(bannerTitle)
                                .font(.system(size: 9, weight: .heavy, design: .rounded))
                                .tracking(1.1)
                                .foregroundColor(bannerTextColor)
                        }
                        .frame(maxWidth: .infinity, minHeight: 17)
                        .background(bannerFill)
                        .cornerRadius(4)
                    }
                    .frame(width: layersClusterW)

                    Spacer(minLength: 0)

                    Rectangle()
                        .fill(borderDark)
                        .frame(width: 1, height: 48)

                    Color.clear.frame(width: 11, height: 1)
                }
                .frame(width: badgeStartX, alignment: .leading)

                // Column-Aligned PRE-EQ Button (104pt width = exact match to Q badge above)
                Button(action: {
                    let nextMode: CenterViewMode = eqViewOpen ? .waveform : .preEQ
                    audio.setCenterViewMode(nextMode)
                }) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(eqIsActiveForScope ? (isAllMode ? cyan : theme.meterGreen) : Color.gray.opacity(0.42))
                            .frame(width: 6, height: 6)

                        ScopeBadgePill(
                            isAllMode: isAllMode,
                            layerIndex: editLayerIdx,
                            style: .inPill,
                            isSpinningGlobe: isAllMode
                        )

                        Text("PRE-EQ")
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundColor(eqViewOpen ? scopeAccent : .white.opacity(0.88))
                    }
                    .frame(width: badgeW, height: 40)
                    .background(
                        eqViewOpen
                            ? scopeAccent.opacity(0.16)
                            : cardDark
                    )
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(eqViewOpen ? scopeAccent : borderDark, lineWidth: eqViewOpen ? 1.3 : 1)
                    )
                }
                .buttonStyle(.plain)

                Color.clear.frame(width: 12, height: 1)

                // Column-Aligned PAN Slider (exact match to Q slider track start & length above)
                BipolarPanSlider(
                    label: isAllMode ? "ALL PAN" : "L\(editLayerIdx + 1) PAN",
                    value: isAllMode ? ch.pan : layer.pan,
                    accentColor: scopeAccent,
                    onChange: { newPan in
                        if isAllMode {
                            audio.setChannelPan(newPan, channelIndex: chIdx)
                        } else {
                            audio.setLayerPan(newPan, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                        }
                    },
                    onReset: {
                        if isAllMode {
                            audio.setChannelPan(0.0, channelIndex: chIdx)
                        } else {
                            audio.setLayerPan(0.0, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                        }
                    }
                )
                .frame(width: sliderW)

                Spacer(minLength: 8)

                // Matched 72×32 dimensions to align cleanly with FREEZE above
                Button(action: {}) {
                    Text("Quality")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white.opacity(0.84))
                        .frame(width: 72, height: 32)
                        .background(cardDark)
                        .cornerRadius(6)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .frame(width: w, height: 63, alignment: .leading)
        }
        .frame(height: 63)
    }

    private func layerButton(label: String, index: Int) -> some View {
        let slotData = audio.channels[chIdx].slots[sIdx]
        let isAllBtn = (index == -1)
        let isActive = slotData.activeLayerIndex == index
        let isEditing = isAllMode && (slotData.editLayerIndex == index)
        let isFlashing = (!isAllBtn) && (audio.activeLayerFlash[chIdx]?.contains(index) ?? false)
        let isLoaded = (!isAllBtn) && slotData.layers[index].hasAudio
        let isLayerEnabled = (!isAllBtn) && slotData.layers[index].isEnabled
        let isLayerMuted = isLoaded && !isLayerEnabled
        let isLayerSoloed = (!isAllBtn) && slotData.layers[index].isSoloed
        let isLastHit = (!isAllBtn) && (slotData.lastTriggeredLayer == index)

        let modifierHeld = isLayerMuteHeld || isLayerSoloHeld

        let bgColor: Color = {
            if isAllBtn && modifierHeld { return Color.black.opacity(0.65) }
            if isFlashing { return cyan }
            if !isAllBtn && isLayerMuteHeld && isLayerMuted { return theme.muteRed.opacity(0.28) }
            if !isAllBtn && isLayerSoloHeld && isLayerSoloed { return theme.soloAmber.opacity(0.28) }
            if isActive { return isAllBtn ? cyan : amber }
            if isLayerMuted { return Color.black.opacity(0.45) }
            return cardDark
        }()

        let strokeColor: Color = {
            if isAllBtn && modifierHeld { return Color.white.opacity(0.06) }
            if !isAllBtn && isLayerMuteHeld { return isLayerMuted ? theme.muteRed : theme.muteRed.opacity(0.55) }
            if !isAllBtn && isLayerSoloHeld { return isLayerSoloed ? theme.soloAmber : theme.soloAmber.opacity(0.55) }
            if isFlashing { return cyan }
            if isActive { return isAllBtn ? cyan : amber }
            if isEditing { return amber.opacity(0.75) }
            if isLastHit { return cyan.opacity(0.65) }
            return borderDark
        }()

        let labelColor: Color = {
            if isAllBtn && modifierHeld { return Color.gray.opacity(0.25) }
            if isFlashing || isActive { return .black }
            if isLayerMuted { return Color.gray.opacity(0.45) }
            if isAllBtn || isLoaded { return .white.opacity(0.9) }
            return .gray.opacity(0.48)
        }()

        return ZStack(alignment: .topTrailing) {
            Text(label)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundColor(labelColor)
                .frame(maxWidth: .infinity, minHeight: 42, maxHeight: 42)
                .background(bgColor)
                .cornerRadius(5)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(strokeColor, lineWidth: (isActive || isFlashing || isEditing || (!isAllBtn && modifierHeld)) ? 1.3 : 1)
                )

            if !isAllBtn {
                if isLayerMuted {
                    Text("M")
                        .font(.system(size: 7, weight: .heavy))
                        .foregroundColor(.white)
                        .padding(.horizontal, 2.5)
                        .background(theme.muteRed)
                        .cornerRadius(2)
                        .padding(2)
                } else if isLayerSoloed {
                    Text("S")
                        .font(.system(size: 7, weight: .heavy))
                        .foregroundColor(.black)
                        .padding(.horizontal, 2.5)
                        .background(theme.soloAmber)
                        .cornerRadius(2)
                        .padding(2)
                } else if isLoaded && !isFlashing && !isActive {
                    Circle()
                        .fill(isLastHit ? cyan : amber.opacity(0.85))
                        .frame(width: 4, height: 4)
                        .padding(3)
                }
            }
        }
        .opacity(isAllBtn && modifierHeld ? 0.35 : 1.0)
        .overlay(
            TouchDownOverlay {
                if isLayerMuteHeld {
                    if !isAllBtn {
                        audio.toggleLayerMute(channelIndex: chIdx, slot: activeSlot, layerIndex: index)
                    }
                } else if isLayerSoloHeld {
                    if !isAllBtn {
                        audio.toggleLayerSolo(channelIndex: chIdx, slot: activeSlot, layerIndex: index)
                    }
                } else {
                    audio.selectLayerButton(index, for: chIdx, slot: activeSlot)
                }
            }
        )
    }

    private func modeToggle(_ title: String, isActive: Bool, activeColor: Color? = nil, action: @escaping () -> Void) -> some View {
        let tint = activeColor ?? amber
        return Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(isActive ? .black : .white.opacity(0.75))
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(isActive ? tint : cardDark)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isActive ? tint : borderDark, lineWidth: 1)
                )
        }
    }

    /// 2-State One-Shot / Gate Toggle with Subtle Secondary-Mode Indicator
    private func triggerModeToggle(isOneShot: Bool, isLoopLocked: Bool, action: @escaping () -> Void) -> some View {
        let activeTint = isOneShot ? amber : loopMint
        let primaryLabel = isOneShot ? "One-Shot" : "Gate"
        let secondaryLabel = isOneShot ? "GATE" : "1-SHOT"

        return Button(action: action) {
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    Text(primaryLabel)
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.black)
                    if isLoopLocked {
                        Image(systemName: "repeat")
                            .font(.system(size: 8.5, weight: .heavy))
                            .foregroundColor(.black.opacity(0.78))
                    }
                }
                HStack(spacing: 3) {
                    Circle()
                        .fill(Color.black.opacity(0.55))
                        .frame(width: 3.5, height: 3.5)
                    Text(secondaryLabel)
                        .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(.black.opacity(0.58))
                }
            }
            .frame(maxWidth: .infinity, minHeight: 32)
            .background(activeTint)
            .cornerRadius(6)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(activeTint, lineWidth: 1)
            )
        }
    }

    // MARK: - Bottom-Left Card (ALL Mode: Cyan Master AHD Sliders)

    private var allEnvelopeSlidersCard: some View {
        let ch = audio.channels[chIdx]
        let span = ch.allEnvelopeSpanMs(for: activeSlot)
        let maxAttack = min(5000.0, span)
        let maxHold = max(1.0, span - min(ch.allAttackMs, span))
        let minDecay = 5.0
        let remDecay = ch.allRemainingDecayMs(for: activeSlot)

        let decayNorm = DrumbaMath.decaySliderNorm(
            decayMs: ch.allDecayMs,
            isFullDecay: ch.allIsFullDecay,
            minDecayMs: minDecay,
            remainingMs: remDecay,
            sentinelMs: DrumChannel.fullAllDecaySentinelMs
        )

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("ENVELOPE")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                Text("// ALL · AHD")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(cyan)
                WireframeGlobeIcon(size: 12, color: cyan, isSpinning: true)
                Spacer()
                Button(action: {
                    audio.toggleChannelEnvelopeLock(channelIndex: chIdx)
                }) {
                    Image(systemName: ch.envelopeLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 12))
                        .foregroundColor(ch.envelopeLocked ? cyan : .gray)
                        .frame(width: 28, height: 24)
                        .background(ch.envelopeLocked ? cyan.opacity(0.16) : cardDark)
                        .cornerRadius(5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(ch.envelopeLocked ? cyan.opacity(0.75) : borderDark, lineWidth: 1)
                        )
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("ATTACK")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Button(action: {
                        audio.setChannelAllAttack(0.0, channelIndex: chIdx)
                    }) {
                        Text("A: \(DrumbaMath.formatDurationMs(ch.allAttackMs))")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(cyan)
                    }
                    .buttonStyle(.plain)
                }
                DrumbaAccentSlider(
                    value: min(ch.allAttackMs, maxAttack),
                    range: 0.0...max(1.0, maxAttack),
                    accentColor: cyan,
                    onChange: { audio.setChannelAllAttack($0 < 0.5 ? 0.0 : $0, channelIndex: chIdx) },
                    onDoubleTapReset: { audio.setChannelAllAttack(0.0, channelIndex: chIdx) }
                )
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("HOLD")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Button(action: {
                        audio.setChannelAllHold(0.0, channelIndex: chIdx)
                    }) {
                        Text("H: \(DrumbaMath.formatDurationMs(min(ch.allHoldMs, maxHold)))")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(ch.allHoldMs > 0.5 ? cyan : .white.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
                DrumbaAccentSlider(
                    value: min(max(ch.allHoldMs / maxHold, 0.0), 1.0),
                    range: 0.0...1.0,
                    accentColor: cyan,
                    onChange: { norm in
                        let ms = norm * maxHold
                        audio.setChannelAllHold(ms < 0.5 ? 0.0 : ms, channelIndex: chIdx)
                    },
                    onDoubleTapReset: { audio.setChannelAllHold(0.0, channelIndex: chIdx) }
                )
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("DECAY")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Button(action: {
                        audio.setChannelAllDecayFull(channelIndex: chIdx)
                    }) {
                        Text(ch.allIsFullDecay ? "D: FULL" : "D: \(DrumbaMath.formatDurationMs(ch.allDecayMs))")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(cyan)
                    }
                    .buttonStyle(.plain)
                }
                DrumbaAccentSlider(
                    value: decayNorm,
                    range: 0.0...1.0,
                    accentColor: cyan,
                    onChange: { val in
                        let ms = DrumbaMath.decayMsFromSliderNorm(
                            val,
                            minDecayMs: minDecay,
                            remainingMs: remDecay,
                            sentinelMs: DrumChannel.fullAllDecaySentinelMs
                        )
                        if ms >= DrumChannel.fullAllDecaySentinelMs - 5.0 {
                            audio.setChannelAllDecayFull(channelIndex: chIdx)
                        } else {
                            audio.setChannelAllDecay(ms, channelIndex: chIdx)
                        }
                    },
                    onDoubleTapReset: { audio.setChannelAllDecayFull(channelIndex: chIdx) }
                )
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(cardDark)
        .cornerRadius(11)
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(theme.allBorder.opacity(0.65), lineWidth: 1))
    }

    // MARK: - Bottom-Left Card (Layer Mode: Amber Per-Layer AHD)

    private var layerEnvelopeCard: some View {
        let ch = audio.channels[chIdx]
        let layer = ch.slots[sIdx].layers[editLayerIdx]
        let minDecay = 5.0
        let displayedHoldMs = layer.effectiveHoldMs
        let maxHold = layer.maxHoldMs
        let holdNorm = maxHold > 0.5 ? min(max(layer.holdMs / maxHold, 0.0), 1.0) : 0.0
        let remDecay = max(minDecay + 1.0, layer.maxDecayMs)

        let decayNorm = DrumbaMath.decaySliderNorm(
            decayMs: layer.decayMs,
            isFullDecay: layer.isFullDecay,
            minDecayMs: minDecay,
            remainingMs: remDecay,
            sentinelMs: ChannelLayer.fullDecaySentinelMs
        )

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("ENVELOPE")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                Text("// L\(editLayerIdx + 1) · AHD")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(amber.opacity(0.9))
                Spacer()
                Button(action: {
                    audio.toggleChannelEnvelopeLock(channelIndex: chIdx)
                }) {
                    Image(systemName: ch.envelopeLocked ? "lock.fill" : "lock.open")
                        .font(.system(size: 12))
                        .foregroundColor(ch.envelopeLocked ? amber : .gray)
                        .frame(width: 28, height: 24)
                        .background(ch.envelopeLocked ? Color(red: 0.22, green: 0.16, blue: 0.09) : cardDark)
                        .cornerRadius(5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(ch.envelopeLocked ? amber.opacity(0.8) : borderDark, lineWidth: 1)
                        )
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("ATTACK")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Button(action: {
                        audio.setLayerAttack(0.0, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    }) {
                        Text("A: \(Int(layer.attackMs))ms")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(amber)
                    }
                    .buttonStyle(.plain)
                }
                DrumbaAccentSlider(
                    value: layer.attackMs,
                    range: 0.0...500.0,
                    accentColor: amber,
                    onChange: { audio.setLayerAttack($0, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx) },
                    onDoubleTapReset: { audio.setLayerAttack(0.0, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx) }
                )
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("HOLD")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Button(action: {
                        audio.setLayerHold(0.0, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    }) {
                        Text("H: \(DrumbaMath.formatDurationMs(displayedHoldMs))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(displayedHoldMs > 0.5 ? amber : .white.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
                DrumbaAccentSlider(
                    value: holdNorm,
                    range: 0.0...1.0,
                    accentColor: amber,
                    onChange: { norm in
                        let ms = norm * maxHold
                        audio.setLayerHold(ms < 0.5 ? 0.0 : ms, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    },
                    onDoubleTapReset: { audio.setLayerHold(0.0, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx) }
                )
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("DECAY")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Button(action: {
                        audio.setLayerDecayFull(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    }) {
                        Text(layer.isFullDecay ? "D: FULL" : "D: \(DrumbaMath.formatDurationMs(layer.decayMs))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(layer.loopEnabled ? .gray : amber)
                    }
                    .buttonStyle(.plain)
                }
                DrumbaAccentSlider(
                    value: decayNorm,
                    range: 0.0...1.0,
                    accentColor: amber,
                    isDisabled: layer.loopEnabled,
                    onChange: { val in
                        let ms = DrumbaMath.decayMsFromSliderNorm(
                            val,
                            minDecayMs: minDecay,
                            remainingMs: remDecay,
                            sentinelMs: ChannelLayer.fullDecaySentinelMs
                        )
                        if ms >= ChannelLayer.fullDecaySentinelMs - 5.0 {
                            audio.setLayerDecayFull(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                        } else {
                            audio.setLayerDecay(ms, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                        }
                    },
                    onDoubleTapReset: { audio.setLayerDecayFull(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx) }
                )
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(cardDark)
        .cornerRadius(11)
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(borderDark, lineWidth: 1))
    }

    // MARK: - Bottom-Right Card (Layer Mode: SAMPLE — One-Shot/Gate + Loop + Reverse + Stepped + Time Stretch)

    private var sampleCard: some View {
        let layer = audio.channels[chIdx].slots[sIdx].layers[editLayerIdx]
        let pitchOn = layer.isEnabled && layer.pitchEnabled
        let speedRatio = pow(2.0, Double(layer.pitchSemitones) / 12.0)
        let isTimeStretchOn = isCurrentLayerTimeStretchOn

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("SAMPLE")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                Text("// Layer \(editLayerIdx + 1)")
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
                        .frame(height: 24)
                        .background(pitchOn ? Color.green.opacity(0.16) : panelDark)
                        .cornerRadius(4)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(pitchOn ? Color.green.opacity(0.7) : borderDark, lineWidth: 1)
                        )
                }
            }

            HStack(spacing: 8) {
                triggerModeToggle(isOneShot: layer.oneShotEnabled, isLoopLocked: layer.loopEnabled) {
                    audio.setLayerOneShot(!layer.oneShotEnabled, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                }
                modeToggle("Loop", isActive: layer.loopEnabled, activeColor: loopMint) {
                    audio.setLayerLoop(!layer.loopEnabled, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                }
                modeToggle("Reverse", isActive: layer.reverseEnabled) {
                    audio.toggleLayerReverse(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("OFFSET")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Button(action: {
                        audio.setLayerOffset(0.0, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    }) {
                        Text("\(Int(round(layer.offsetMs)))ms")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(layer.offsetMs >= 0.5 ? amber : .white.opacity(0.75))
                    }
                    .buttonStyle(.plain)
                }
                DrumbaAccentSlider(
                    value: layer.offsetMs,
                    range: 0.0...DrumbaConstants.maxOffsetMs,
                    accentColor: amber,
                    onChange: { audio.setLayerOffset($0, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx) },
                    onDoubleTapReset: { audio.setLayerOffset(0.0, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx) }
                )
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("PITCH")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.gray)
                    Spacer()
                    Button(action: {
                        audio.setLayerPitch(0.0, autoEnable: false, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    }) {
                        Text(
                            pitchOn
                            ? String(format: "%+.1f st  (%.2f×)", layer.pitchSemitones, speedRatio)
                            : "BYPASSED"
                        )
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(pitchOn ? amber : .gray)
                    }
                    .buttonStyle(.plain)
                }

                DrumbaAccentSlider(
                    value: Double(layer.pitchSemitones),
                    range: -12.0...12.0,
                    accentColor: pitchOn ? amber : Color.gray,
                    onChange: { raw in
                        let val = layer.steppedPitch ? round(raw) : raw
                        audio.setLayerPitch(Float(val), autoEnable: true, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    },
                    onDoubleTapReset: {
                        audio.setLayerPitch(0.0, autoEnable: false, channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                    }
                )
            }

            HStack(spacing: 8) {
                Button(action: {
                    audio.toggleLayerSteppedPitch(channelIndex: chIdx, slot: activeSlot, layerIndex: editLayerIdx)
                }) {
                    Text("Stepped")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(layer.steppedPitch ? .black : .gray)
                        .padding(.horizontal, 14)
                        .frame(height: 26)
                        .background(layer.steppedPitch ? amber : panelDark)
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(layer.steppedPitch ? amber : borderDark, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)

                Spacer()

                Button(action: {
                    if isTimeStretchOn {
                        timeStretchEnabledKeys.remove(currentTimeStretchKey)
                    } else {
                        timeStretchEnabledKeys.insert(currentTimeStretchKey)
                    }
                }) {
                    Text("Time Stretch")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(isTimeStretchOn ? .black : .gray)
                        .padding(.horizontal, 14)
                        .frame(height: 26)
                        .background(isTimeStretchOn ? amber : panelDark)
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(isTimeStretchOn ? amber : borderDark, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(cardDark)
        .cornerRadius(11)
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(borderDark, lineWidth: 1))
    }
}

// MARK: - Unified Callout Bubble Shape (Seamless Upward Pointer Triangle Aligned Under Options)

private struct CalloutBubbleShape: Shape {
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

// MARK: - Horizontal 3-Column Channel Options Callout (Live Updates Across Channel / Bank / Slot Switches)

private struct WaveformOptionsCalloutPanel: View {
    @ObservedObject var audio: AudioEngine
    let channelIndex: Int
    let slot: AuditionSlot
    let isAllMode: Bool
    let amber: Color
    let cyan: Color
    let scopeAccent: Color
    let pointerX: CGFloat
    let panelWidth: CGFloat
    let onEditVelocityZones: () -> Void
    let onDismiss: () -> Void

    private var theme: DrumbaThemePalette { DrumbaTheme.current }
    private let pointerHeight: CGFloat = 9

    var body: some View {
        let ch = audio.channels[channelIndex]
        let slotData = ch.slots[slot.rawValue]
        let bubble = CalloutBubbleShape(pointerX: pointerX, pointerWidth: 18, pointerHeight: pointerHeight, cornerRadius: 11)

        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 10) {
                Text("CHANNEL OPTIONS")
                    .font(.system(size: 13, weight: .heavy, design: .rounded))
                    .tracking(0.8)
                    .foregroundColor(.white)

                Text("CH \(channelIndex + 1) · \(ch.name) · \(slot.label)")
                    .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(.black)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(scopeAccent)
                    .cornerRadius(5)

                Spacer()

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.72))
                        .frame(width: 26, height: 26)
                        .background(Color.white.opacity(0.07))
                        .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }

            Divider().background(theme.panelBorder)

            // 3 Horizontal Columns (All Options Visible Without Scrolling)
            HStack(alignment: .top, spacing: 14) {
                // Column 1: Layer Play Mode
                VStack(alignment: .leading, spacing: 7) {
                    sectionTitle("LAYER PLAY MODE", color: cyan)

                    ForEach(LayerPlayMode.allCases) { mode in
                        let isSelected = (slotData.layerPlayMode == mode && isAllMode)
                        Button {
                            audio.setLayerPlayMode(mode, for: channelIndex, slot: slot)
                            onDismiss()
                        } label: {
                            HStack {
                                Text(mode.rawValue)
                                    .font(.system(size: 12.5, weight: .bold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .foregroundColor(isSelected ? .black : .white.opacity(0.9))
                                Spacer(minLength: 4)
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .heavy))
                                        .foregroundColor(.black)
                                }
                            }
                            .padding(.horizontal, 11)
                            .frame(maxWidth: .infinity, minHeight: 35)
                            .background(isSelected ? cyan : theme.cardFill)
                            .cornerRadius(7)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(isSelected ? cyan : theme.panelBorder, lineWidth: isSelected ? 1.3 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    if slotData.layerPlayMode == .cycle || slotData.layerPlayMode == .randomNoRepeat {
                        Button {
                            audio.resetRoundRobin(for: channelIndex, slot: slot)
                            onDismiss()
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundColor(cyan)
                                Text("Reset Round-Robin")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.white)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(theme.cardFill)
                            .cornerRadius(7)
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(cyan.opacity(0.45), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)

                Rectangle()
                    .fill(theme.panelBorder)
                    .frame(width: 1)

                // Column 2: Velocity Split Settings
                VStack(alignment: .leading, spacing: 8) {
                    sectionTitle("VELOCITY SPLIT", color: amber)

                    toggleRowBox(
                        title: "Auto-Split Loaded Layers",
                        isOn: slotData.autoSplitVelocity,
                        accent: amber
                    ) {
                        audio.toggleAutoSplitVelocity(channelIndex: channelIndex, slot: slot)
                    }

                    toggleRowBox(
                        title: "Velocity → Volume",
                        isOn: slotData.velocityToVolume,
                        accent: amber
                    ) {
                        audio.toggleVelocityToVolume(channelIndex: channelIndex, slot: slot)
                    }

                    Button {
                        onEditVelocityZones()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(amber)
                            Text("Edit Velocity Zones...")
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .foregroundColor(.white)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(.gray)
                        }
                        .padding(.horizontal, 11)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(theme.cardFill)
                        .cornerRadius(7)
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(amber.opacity(0.45), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)

                Rectangle()
                    .fill(theme.panelBorder)
                    .frame(width: 1)

                // Column 3: Playback & Routing
                VStack(alignment: .leading, spacing: 9) {
                    sectionTitle("PLAYBACK & ROUTING", color: .white.opacity(0.8))

                    toggleRowBox(
                        title: "Mono Retrigger",
                        isOn: slotData.monoRetrigger,
                        accent: amber
                    ) {
                        audio.toggleMonoRetrigger(channelIndex: channelIndex, slot: slot)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("CHOKE GROUP")
                            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(.gray)

                        HStack(spacing: 5) {
                            chokePill(label: "Off", group: nil, current: ch.chokeGroup)
                            ForEach(1...4, id: \.self) { grp in
                                chokePill(label: "G\(grp)", group: grp, current: ch.chokeGroup)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("OUTPUT BUS (AUv3 READY)")
                            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(.gray)

                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) {
                            busPill(label: "Main", bus: 0, current: ch.outputBus)
                            ForEach(1..<AudioEngine.channelCount, id: \.self) { bus in
                                busPill(label: "B\(bus)", bus: bus, current: ch.outputBus)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 15)
        .padding(.top, 14 + pointerHeight)
        .frame(width: panelWidth, alignment: .topLeading)
        .background(
            bubble
                .fill(theme.panelFill)
                .shadow(color: Color.black.opacity(0.65), radius: 20, x: 0, y: 10)
        )
        .overlay(
            bubble
                .stroke(scopeAccent.opacity(0.55), lineWidth: 1.25)
        )
    }

    private func sectionTitle(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .heavy, design: .monospaced))
            .tracking(0.6)
            .foregroundColor(color)
    }

    private func toggleRowBox(title: String, isOn: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .foregroundColor(.white)
                Spacer(minLength: 4)
                Text(isOn ? "ON" : "OFF")
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundColor(isOn ? .black : .gray)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(isOn ? accent : Color.white.opacity(0.08))
                    .cornerRadius(5)
            }
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(theme.cardFill)
            .cornerRadius(7)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(isOn ? accent.opacity(0.55) : theme.panelBorder, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func chokePill(label: String, group: Int?, current: Int?) -> some View {
        let isSelected = (group == current)
        return Button {
            audio.setChannelChokeGroup(group, channelIndex: channelIndex)
        } label: {
            Text(label)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundColor(isSelected ? .black : .white.opacity(0.85))
                .frame(maxWidth: .infinity, minHeight: 32)
                .background(isSelected ? amber : theme.cardFill)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isSelected ? amber : theme.panelBorder, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func busPill(label: String, bus: Int, current: Int) -> some View {
        let isSelected = (bus == current)
        return Button {
            audio.setChannelOutputBus(bus, channelIndex: channelIndex)
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundColor(isSelected ? .black : .white.opacity(0.82))
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(isSelected ? scopeAccent : theme.cardFill)
                .cornerRadius(5)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(isSelected ? scopeAccent : theme.panelBorder, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Custom Themed Copy/Paste Dropdown Panel

private struct CopyPasteDropdownView: View {
    @ObservedObject var audio: AudioEngine
    let channelIndex: Int
    let slot: AuditionSlot
    let layerIndex: Int
    let amber: Color
    let scopeAccent: Color
    let onDismiss: () -> Void

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    var body: some View {
        let targetTag = "\(slot.label) · LAYER \(layerIndex + 1)"

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("COPY / PASTE")
                    .font(.system(size: 12.5, weight: .heavy, design: .rounded))
                    .tracking(0.8)
                    .foregroundColor(.white)
                Spacer()
                Text(targetTag)
                    .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(scopeAccent)
                    .cornerRadius(5)
            }

            // Copy Section
            VStack(alignment: .leading, spacing: 6) {
                Text("COPY FROM \(targetTag)")
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundColor(amber.opacity(0.9))

                dropdownActionBox(title: "Copy Sound", icon: "waveform", accent: amber, enabled: true) {
                    audio.copyLayer(scope: .sound, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                    onDismiss()
                }
                dropdownActionBox(title: "Copy Settings", icon: "slider.horizontal.3", accent: amber, enabled: true) {
                    audio.copyLayer(scope: .settings, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                    onDismiss()
                }
                dropdownActionBox(title: "Copy Sound + Settings", icon: "doc.on.doc", accent: amber, enabled: true) {
                    audio.copyLayer(scope: .soundAndSettings, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                    onDismiss()
                }
            }

            Divider().background(theme.panelBorder)

            // Paste Section
            VStack(alignment: .leading, spacing: 6) {
                Text("PASTE TO \(targetTag)")
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundColor(theme.allAccent.opacity(0.9))

                dropdownActionBox(
                    title: "Paste Sound",
                    icon: "waveform.badge.plus",
                    accent: theme.allAccent,
                    enabled: audio.clipboard.hasSound
                ) {
                    audio.pasteLayer(scope: .sound, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                    onDismiss()
                }
                dropdownActionBox(
                    title: "Paste Settings",
                    icon: "slider.horizontal.below.rectangle",
                    accent: theme.allAccent,
                    enabled: audio.clipboard.hasSettings
                ) {
                    audio.pasteLayer(scope: .settings, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                    onDismiss()
                }
                dropdownActionBox(
                    title: "Paste Sound + Settings",
                    icon: "doc.on.clipboard",
                    accent: theme.allAccent,
                    enabled: audio.clipboard.hasBoth
                ) {
                    audio.pasteLayer(scope: .soundAndSettings, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
                    onDismiss()
                }
            }

            Divider().background(theme.panelBorder)

            // Clipboard Footer
            VStack(alignment: .leading, spacing: 8) {
                Text("CLIPBOARD: \(audio.clipboard.summary)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.65))
                    .lineLimit(2)

                if audio.clipboard.hasSound || audio.clipboard.hasSettings {
                    Button {
                        audio.clearClipboard()
                        onDismiss()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 13))
                            Text("Clear Clipboard")
                                .font(.system(size: 13, weight: .bold))
                        }
                        .foregroundColor(Color(red: 0.96, green: 0.44, blue: 0.42))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(Color(red: 0.24, green: 0.11, blue: 0.12))
                        .cornerRadius(7)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(theme.muteRed.opacity(0.65), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(width: 288)
        .background(theme.panelFill)
    }

    private func dropdownActionBox(
        title: String,
        icon: String,
        accent: Color,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(enabled ? accent : .gray.opacity(0.45))
                    .frame(width: 20)

                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(enabled ? .white : .gray.opacity(0.45))

                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(enabled ? theme.cardFill : Color.white.opacity(0.025))
            .cornerRadius(7)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(enabled ? accent.opacity(0.38) : theme.panelBorder.opacity(0.5), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

// MARK: - Custom Themed Test Hit Velocity Dropdown Panel

private struct VelocityTestDropdownView: View {
    @ObservedObject var audio: AudioEngine
    let channelIndex: Int
    let slot: AuditionSlot
    let cyan: Color
    let onEditVelocityZones: () -> Void
    let onDismiss: () -> Void

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    var body: some View {
        let slotData = audio.channels[channelIndex].slots[slot.rawValue]

        VStack(alignment: .leading, spacing: 10) {
            Text("TEST HIT VELOCITY")
                .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                .foregroundColor(cyan)

            HStack(spacing: 6) {
                ForEach([32, 64, 96, 127], id: \.self) { vel in
                    let isSelected = (slotData.testVelocity == vel)
                    Button {
                        audio.setTestVelocity(vel, channelIndex: channelIndex, slot: slot, triggerPreview: true)
                        onDismiss()
                    } label: {
                        Text("\(vel)")
                            .font(.system(size: 13, weight: .heavy, design: .monospaced))
                            .foregroundColor(isSelected ? .black : .white)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background(isSelected ? cyan : theme.cardFill)
                            .cornerRadius(7)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(isSelected ? cyan : theme.panelBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider().background(theme.panelBorder)

            Button {
                onEditVelocityZones()
            } label: {
                HStack {
                    Text("Edit Velocity Zones...")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(cyan)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 38)
                .background(theme.cardFill)
                .cornerRadius(7)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(cyan.opacity(0.45), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 268)
        .background(theme.panelFill)
    }
}

// MARK: - Larger iPad Modal Presentation Helper

private struct ExpandedModalSheetModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .frame(minWidth: 680, idealWidth: 760, minHeight: 620, idealHeight: 700)
                .presentationSizing(.fitted)
        } else {
            content
                .frame(minWidth: 660, idealWidth: 740, minHeight: 600, idealHeight: 680)
                .presentationDetents([.large])
        }
    }
}

// MARK: - Expanded Save One-Shot to Internal Samples Sheet (ALL / L1–L4 + Default Acoustic Tags + Custom User Tags)

private struct SaveOneShotSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var audio: AudioEngine
    @ObservedObject var library: SampleLibraryManager
    let channelIndex: Int
    let slot: AuditionSlot
    let initialScope: OneShotSaveScope
    let amber: Color

    @State private var selectedScope: OneShotSaveScope = .all
    @State private var nameDraft: String = ""
    @State private var userEditedName: Bool = false
    @State private var newTagInput: String = ""
    @State private var selectedAutoTags: Set<AcousticTag> = []
    @State private var selectedUserTags: Set<String> = []
    @State private var saveError: String? = nil

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    private var trimmedName: String {
        nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var scopeHasAudio: Bool {
        audio.hasAudio(for: selectedScope, channelIndex: channelIndex, slot: slot)
    }

    private var targetGalaxyFromRole: SampleGalaxy? {
        AcousticTag.tags(in: .type).first(where: { selectedAutoTags.contains($0) })?.preferredGalaxy
    }

    private var scopeSubtitle: String {
        guard channelIndex >= 0, channelIndex < audio.channels.count else { return "" }
        let ch = audio.channels[channelIndex]
        let slotData = ch.slots[slot.rawValue]
        switch selectedScope {
        case .all:
            let count = audio.activeLayerIndices(for: channelIndex, slot: slot).count
            return count == 0
                ? "No active layers to render"
                : "Renders \(count) active layer\(count == 1 ? "" : "s") with ALL Gain, Pan, Polarity, AHD & Pre-EQ"
        case .layer(let idx):
            guard idx >= 0, idx < slotData.layers.count else { return "" }
            let layer = slotData.layers[idx]
            return layer.hasAudio
                ? "Source: \(layer.sampleName) (with Trim, Reverse, Polarity, Pitch, AHD & Pre-EQ)"
                : "Layer \(idx + 1) is empty"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // 1. Top Row: Source Scope Picker (ALL | L1 | L2 | L3 | L4) + Name Side-by-Side
                    HStack(alignment: .top, spacing: 18) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("SOURCE TO SAVE")
                                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                    .foregroundColor(selectedScope == .all ? theme.allAccent : amber)
                                Spacer()
                                Button {
                                    auditionSelectedScope()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "play.fill")
                                            .font(.system(size: 9))
                                        Text("AUDITION")
                                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                    }
                                    .foregroundColor(scopeHasAudio ? .black : .gray)
                                    .padding(.horizontal, 10)
                                    .frame(height: 26)
                                    .background(scopeHasAudio ? theme.allAccent : theme.cardFill)
                                    .cornerRadius(6)
                                }
                                .buttonStyle(.plain)
                                .disabled(!scopeHasAudio)
                            }

                            HStack(spacing: 6) {
                                ForEach(OneShotSaveScope.allCases) { scope in
                                    let isSelected = (selectedScope == scope)
                                    let available = audio.hasAudio(for: scope, channelIndex: channelIndex, slot: slot)
                                    let accent = (scope == .all) ? theme.allAccent : amber

                                    Button {
                                        selectedScope = scope
                                        if !userEditedName {
                                            nameDraft = suggestedName(for: scope)
                                        }
                                        saveError = nil
                                    } label: {
                                        Text(scope.shortLabel)
                                            .font(.system(size: 12, weight: .heavy, design: .rounded))
                                            .foregroundColor(
                                                isSelected ? .black : (available ? .white.opacity(0.9) : .gray.opacity(0.42))
                                            )
                                            .frame(maxWidth: .infinity, minHeight: 38)
                                            .background(isSelected ? accent : theme.cardFill)
                                            .cornerRadius(7)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7)
                                                    .stroke(
                                                        isSelected ? accent : (available ? theme.panelBorder : theme.panelBorder.opacity(0.45)),
                                                        lineWidth: isSelected ? 1.4 : 1
                                                    )
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!available)
                                }
                            }

                            Text(scopeSubtitle)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(.gray)
                                .lineLimit(2)
                        }
                        .frame(maxWidth: .infinity)

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("ONE-SHOT NAME")
                                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                    .foregroundColor(amber)
                                Spacer()
                                if let g = targetGalaxyFromRole {
                                    Text("GALAXY: \(g.shortPickerLabel)")
                                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                        .foregroundColor(g.midColor)
                                        .padding(.horizontal, 8)
                                        .frame(height: 22)
                                        .background(g.midColor.opacity(0.16))
                                        .cornerRadius(5)
                                } else {
                                    Text("GALAXY: AUTO-DETECT")
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundColor(.gray)
                                }
                            }

                            TextField("Enter sample name...", text: $nameDraft)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 38)
                                .background(Color.black.opacity(0.45))
                                .cornerRadius(8)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.panelBorder, lineWidth: 1))
                                .onChange(of: nameDraft) { _, newVal in
                                    if newVal != suggestedName(for: selectedScope) {
                                        userEditedName = true
                                    }
                                }
                                .onSubmit { commitSaveOneShot() }

                            Text("Internal Samples/\(SampleLibraryManager.sanitizedOneShotFileName(trimmedName)).wav")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.gray.opacity(0.85))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }

                    Divider().background(theme.panelBorder)

                    // 2. Shared Default Acoustic Tags (TYPE / ROLE, TIMBRE, DYNAMICS & SPACE)
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("DEFAULT ACOUSTIC TAGS")
                                .font(.system(size: 11.5, weight: .heavy, design: .monospaced))
                                .foregroundColor(.white.opacity(0.92))
                            Spacer()
                            if !selectedAutoTags.isEmpty {
                                Text("\(selectedAutoTags.count) selected")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(theme.allAccent)
                            }
                        }

                        ForEach(AcousticTagCategory.allCases) { category in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(category.rawValue)
                                    .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                                    .foregroundColor(categoryColor(category))

                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 7)], spacing: 7) {
                                    ForEach(AcousticTag.tags(in: category)) { tag in
                                        let isOn = selectedAutoTags.contains(tag)
                                        let tint = categoryColor(category)
                                        Button {
                                            if isOn { selectedAutoTags.remove(tag) }
                                            else { selectedAutoTags.insert(tag) }
                                        } label: {
                                            Text(tag.rawValue)
                                                .font(.system(size: 11.5, weight: .bold))
                                                .foregroundColor(isOn ? .black : .white.opacity(0.86))
                                                .frame(maxWidth: .infinity, minHeight: 32)
                                                .background(isOn ? tint : theme.cardFill)
                                                .cornerRadius(16)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 16)
                                                        .stroke(tint.opacity(isOn ? 1.0 : 0.42), lineWidth: 1)
                                                )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    Divider().background(theme.panelBorder)

                    // 3. Custom User Tags (Create + Toggle Existing Custom Sample Tags)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("MY CUSTOM TAGS")
                                .font(.system(size: 11.5, weight: .heavy, design: .monospaced))
                                .foregroundColor(amber)
                            Spacer()
                            if !selectedUserTags.isEmpty {
                                Text("\(selectedUserTags.count) selected")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(amber)
                            }
                        }

                        HStack(spacing: 8) {
                            TextField("Create & attach custom tag (e.g. Boom Bap, Vinyl, Resampled, Fave)...", text: $newTagInput)
                                .font(.system(size: 13))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 38)
                                .background(Color.black.opacity(0.45))
                                .cornerRadius(8)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.panelBorder, lineWidth: 1))
                                .onSubmit { addCustomTag() }

                            Button("Add") { addCustomTag() }
                                .font(.system(size: 12.5, weight: .heavy))
                                .foregroundColor(.black)
                                .padding(.horizontal, 16)
                                .frame(height: 38)
                                .background(newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.gray.opacity(0.4) : amber)
                                .cornerRadius(8)
                                .disabled(newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if library.customTagCatalog.isEmpty {
                            Text("No custom tags yet — type one above to save and filter alongside your galaxy tags.")
                                .font(.system(size: 11.5))
                                .foregroundColor(.gray)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 8)], spacing: 8) {
                                ForEach(library.customTagCatalog, id: \.self) { tag in
                                    let isOn = selectedUserTags.contains(tag)
                                    Button {
                                        if isOn { selectedUserTags.remove(tag) }
                                        else { selectedUserTags.insert(tag) }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: isOn ? "checkmark.circle.fill" : "plus.circle")
                                                .font(.system(size: 11))
                                            Text(tag)
                                                .font(.system(size: 12, weight: .bold))
                                                .lineLimit(1)
                                        }
                                        .foregroundColor(isOn ? .black : .white.opacity(0.88))
                                        .frame(maxWidth: .infinity, minHeight: 34)
                                        .padding(.horizontal, 8)
                                        .background(isOn ? amber : theme.cardFill)
                                        .cornerRadius(17)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 17)
                                                .stroke(amber.opacity(isOn ? 1.0 : 0.45), lineWidth: 1)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    if let err = saveError {
                        Text(err)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.red)
                    }
                }
                .padding(22)
            }
            .background(Color(red: 0.07, green: 0.075, blue: 0.09))
            .navigationTitle("Save One-Shot to Constellation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save One-Shot") { commitSaveOneShot() }
                        .fontWeight(.bold)
                        .foregroundColor((trimmedName.isEmpty || !scopeHasAudio) ? .gray : amber)
                        .disabled(trimmedName.isEmpty || !scopeHasAudio)
                }
            }
            .onAppear {
                if audio.hasAudio(for: initialScope, channelIndex: channelIndex, slot: slot) {
                    selectedScope = initialScope
                } else if let firstValid = OneShotSaveScope.allCases.first(where: {
                    audio.hasAudio(for: $0, channelIndex: channelIndex, slot: slot)
                }) {
                    selectedScope = firstValid
                } else {
                    selectedScope = initialScope
                }
                userEditedName = false
                nameDraft = suggestedName(for: selectedScope)
                if selectedAutoTags.isEmpty, let inferred = inferredRoleTagForChannel() {
                    selectedAutoTags.insert(inferred)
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

    private func inferredRoleTagForChannel() -> AcousticTag? {
        guard channelIndex >= 0, channelIndex < audio.channels.count else { return nil }
        let upper = audio.channels[channelIndex].name.uppercased()
        if upper.contains("KICK") || upper.contains("808") || upper.contains("SUB") { return .kick }
        if upper.contains("CLAP") { return .clap }
        if upper.contains("SNARE") || upper.contains("RIM") { return .snare }
        if upper.contains("HH") || upper.contains("HAT") { return .hiHat }
        if upper.contains("TOM") { return .tom }
        if upper.contains("CYMBAL") || upper.contains("CRASH") || upper.contains("RIDE") { return .cymbal }
        if upper.contains("FX") { return .fx }
        if upper.contains("PERC") || upper.contains("COWBELL") || upper.contains("SHAKER") || upper.contains("CONGA") { return .percussion }
        return nil
    }

    private func suggestedName(for scope: OneShotSaveScope) -> String {
        guard channelIndex >= 0, channelIndex < audio.channels.count else { return "OneShot" }
        let ch = audio.channels[channelIndex]
        let cleanCh = ch.name.replacingOccurrences(of: "/", with: "_")
        switch scope {
        case .all:
            return "\(cleanCh)_Layered"
        case .layer(let idx):
            let rawName = ch.slots[slot.rawValue].layers[idx].sampleName
            let stem = (rawName as NSString).deletingPathExtension
            if stem.isEmpty || stem.lowercased() == "empty" {
                return "\(cleanCh)_L\(idx + 1)"
            }
            return "\(stem)_Edit"
        }
    }

    private func auditionSelectedScope() {
        switch selectedScope {
        case .all:
            audio.triggerAllLayersInSlot(channelIndex: channelIndex, slot: slot)
        case .layer(let idx):
            audio.triggerSpecificLayer(idx, channelIndex: channelIndex, slot: slot)
        }
    }

    private func addCustomTag() {
        guard let created = library.createCustomTag(newTagInput) else { return }
        selectedUserTags.insert(created)
        newTagInput = ""
    }

    private func commitSaveOneShot() {
        guard !trimmedName.isEmpty, scopeHasAudio else { return }

        if !newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let created = library.createCustomTag(newTagInput) {
            selectedUserTags.insert(created)
            newTagInput = ""
        }

        let destURL = SampleLibraryManager.uniqueInternalOneShotURL(for: trimmedName)
        do {
            try audio.renderOneShotWAV(
                channelIndex: channelIndex,
                slot: slot,
                scope: selectedScope,
                to: destURL
            )
            let saved = library.registerInternalOneShot(
                at: destURL,
                autoTags: Array(selectedAutoTags),
                userTags: Array(selectedUserTags).sorted()
            )
            let savedTitle = saved?.displayTitle ?? destURL.deletingPathExtension().lastPathComponent
            audio.notifyStatus("Saved '\(savedTitle)' → Internal Samples")
            dismiss()
        } catch {
            saveError = error.localizedDescription
            audio.reportError("Save One-Shot error: \(error.localizedDescription)")
        }
    }
}