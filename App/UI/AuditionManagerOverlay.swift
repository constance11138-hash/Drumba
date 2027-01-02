import SwiftUI

private enum AuditionOverlayMode: Equatable {
    case audition
    case moveSwap
    case clearSlot
}

private struct AuditionSlotFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

// MARK: - Full-Ceiling Audition Manager Overlay (Hold-Modifier SOLO/MUTE | Live Columns | Drag-and-Drop Move/Swap)

struct AuditionManagerOverlay: View {
    @ObservedObject var audio: AudioEngine
    let amber: Color
    let panelDark: Color
    let cardDark: Color
    let borderDark: Color
    let onRequestImport: (ImportTarget) -> Void
    let onClose: () -> Void

    @State private var mode: AuditionOverlayMode = .audition
    @State private var selectedMoveSource: AuditionSlotRef? = nil

    // Multi-touch hold modifiers (matches Edit screen SOLO / MUTE workflow)
    @State private var isChannelSoloHeld: Bool = false
    @State private var isChannelMuteHeld: Bool = false

    // Live drag-and-drop state for Move / Swap mode
    @State private var slotFrames: [String: CGRect] = [:]
    @State private var dragSource: AuditionSlotRef? = nil
    @State private var dragLocation: CGPoint = .zero
    @State private var dragHoverTarget: AuditionSlotRef? = nil

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    // Restrained warm golden yellow (no harsh lime tint) + Clear Slot red
    private let moveGold = Color(red: 0.94, green: 0.74, blue: 0.20)
    private let clearRed = Color(red: 0.94, green: 0.30, blue: 0.30)
    private let screenBase = Color(red: 0.055, green: 0.06, blue: 0.075)
    private let leftColumnWidth: CGFloat = 204

    private var rowIndices: Range<Int> {
        let start = audio.selectedBank * 8
        return start..<min(start + 8, audio.channels.count)
    }

    private var isMoveMode: Bool { mode == .moveSwap }
    private var isClearMode: Bool { mode == .clearSlot }
    private var isModifierHeld: Bool { isChannelSoloHeld || isChannelMuteHeld }

    var body: some View {
        ZStack {
            screenBase
                .ignoresSafeArea()

            VStack(spacing: 10) {
                headerBar

                // Playable Column Selector Row: MAIN | AUDITION A | AUDITION B | AUDITION C
                HStack(spacing: 10) {
                    columnSwitchButton(slot: .main, title: "MAIN")
                        .frame(width: leftColumnWidth)

                    ForEach(AuditionSlot.auditionColumns) { col in
                        columnSwitchButton(slot: col, title: col.columnTitle)
                            .frame(maxWidth: .infinity)
                    }
                }

                // 8 Channel Rows × (MAIN + A / B / C) Grid with Drag-and-Drop Coordinate Space
                ZStack(alignment: .topLeading) {
                    VStack(spacing: 6) {
                        ForEach(rowIndices, id: \.self) { chIdx in
                            HStack(spacing: 10) {
                                mainLaneCell(chIdx: chIdx)
                                    .frame(width: leftColumnWidth)

                                ForEach(AuditionSlot.auditionColumns) { slot in
                                    auditionCard(chIdx: chIdx, slot: slot)
                                        .frame(maxWidth: .infinity)
                                }
                            }
                            .frame(maxHeight: .infinity)
                        }
                    }
                    .frame(maxHeight: .infinity)

                    if let src = dragSource {
                        dragGhostCard(for: src)
                            .position(dragLocation)
                            .allowsHitTesting(false)
                    }
                }
                .coordinateSpace(name: "auditionGrid")
                .onPreferenceChange(AuditionSlotFramesKey.self) { frames in
                    slotFrames = frames
                }

                bottomFooterBar
            }
            .padding(12)
            .background(screenBase)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.black, lineWidth: 2.0)
                    .padding(2)
                    .allowsHitTesting(false)
            )
        }
        .onChange(of: audio.selectedBank) { _, _ in
            dragSource = nil
            dragHoverTarget = nil
        }
    }

    // MARK: - Top Header Bar (Black Edge Rim + Move/Swap, Clear Slot, Cancel beside Done)

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if isChannelMuteHeld {
                    Text("HOLDING MUTE · TAP CHANNELS TO MUTE / UNMUTE")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(theme.muteRed)
                    Text("Tap any MAIN pad or A / B / C waveform card to toggle Mute. Switch BANK 1 / 2 freely while holding.")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.88))
                } else if isChannelSoloHeld {
                    Text("HOLDING SOLO · TAP CHANNELS TO SOLO / UNSOLO")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(theme.soloAmber)
                    Text("Tap any MAIN pad or A / B / C waveform card to toggle Solo. Switch BANK 1 / 2 freely while holding.")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.88))
                } else if isMoveMode {
                    if let src = selectedMoveSource {
                        Text("MOVE / SWAP · SELECTED: \(audio.shortRefLabel(src))")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(moveGold)
                        Text("Tap any target slot (or switch BANK 1 / 2) to move or swap instantly — or drag and drop any loaded card.")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.88))
                    } else {
                        Text("MOVE / SWAP MODE")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(moveGold)
                        Text("Drag and drop any loaded slot onto MAIN, A, B, or C to move or swap automatically. Tap to select for cross-bank swap.")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.88))
                    }
                } else if isClearMode {
                    Text("CLEAR SLOT MODE")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(clearRed)
                    Text("Tap any loaded slot (MAIN, A, B, or C) to clear it immediately. Tap Clear Slot again to exit.")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.85))
                } else {
                    Text("AUDITION MANAGER")
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                    Text("Press MAIN or AUDITION A / B / C to switch columns live. Hold SOLO or MUTE below and tap any channel to toggle.")
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                }
            }

            Spacer(minLength: 8)

            // Move / Swap Toggle Button
            Button {
                if isMoveMode {
                    exitModes()
                } else {
                    clearDragState()
                    selectedMoveSource = nil
                    mode = .moveSwap
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 11, weight: .bold))
                    Text("Move / Swap")
                        .font(.system(size: 12, weight: .bold))
                }
                .foregroundColor(isMoveMode ? .black : .white.opacity(0.9))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(isMoveMode ? moveGold : cardDark)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.black, lineWidth: 1.4)
                )
            }
            .buttonStyle(.plain)

            // Clear Slot Toggle Button
            Button {
                if isClearMode {
                    exitModes()
                } else {
                    clearDragState()
                    selectedMoveSource = nil
                    mode = .clearSlot
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .bold))
                    Text("Clear Slot")
                        .font(.system(size: 12, weight: .bold))
                }
                .foregroundColor(isClearMode ? .white : Color(red: 0.96, green: 0.48, blue: 0.46))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(isClearMode ? clearRed : Color(red: 0.22, green: 0.11, blue: 0.12))
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.black, lineWidth: 1.4)
                )
            }
            .buttonStyle(.plain)

            // Cancel Button (appears beside Done whenever Move / Swap mode is active)
            if isMoveMode {
                Button {
                    exitModes()
                } label: {
                    Text("Cancel")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .background(Color.red.opacity(0.42))
                        .cornerRadius(6)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.black, lineWidth: 1.4))
                }
                .buttonStyle(.plain)
            }

            Button {
                exitModes()
                onClose()
            } label: {
                Text("Done")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 18)
                    .frame(height: 34)
                    .background(amber)
                    .cornerRadius(6)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.black, lineWidth: 1.4))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            isChannelMuteHeld
                ? Color(red: 0.24, green: 0.09, blue: 0.10)
                : (isChannelSoloHeld
                    ? Color(red: 0.23, green: 0.17, blue: 0.06)
                    : (isMoveMode
                        ? Color(red: 0.22, green: 0.17, blue: 0.05)
                        : (isClearMode ? Color(red: 0.22, green: 0.09, blue: 0.10) : panelDark)))
        )
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.black, lineWidth: 2.0)
        )
    }

    // MARK: - Top Playable Column Selector Buttons (MAIN | AUDITION A | AUDITION B | AUDITION C)

    private func columnSwitchButton(slot: AuditionSlot, title: String) -> some View {
        let isActive = (audio.globalAuditionSlot == slot)
        return Button {
            audio.setGlobalAuditionSlot(slot)
        } label: {
            HStack(spacing: 7) {
                Circle()
                    .fill(isActive ? Color.black : amber.opacity(0.45))
                    .frame(width: 7, height: 7)

                Text(title)
                    .font(.system(size: 12.5, weight: .heavy, design: .monospaced))
                    .tracking(0.6)
                    .foregroundColor(isActive ? .black : .white.opacity(0.9))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background(isActive ? amber : cardDark)
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isActive ? amber.opacity(0.9) : borderDark.opacity(0.85), lineWidth: 1.2)
                    .padding(1.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.black, lineWidth: 1.8)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bottom Bar (Left: Playable BANK 1 & BANK 2 | Right: Hold-Modifier SOLO & MUTE Bridged Between Columns)

    private var bottomFooterBar: some View {
        let anyChannelSoloed = audio.channels.contains(where: { $0.isSoloed })
        let anyChannelMuted = audio.channels.contains(where: { $0.isMuted })

        return HStack(spacing: 10) {
            // Left under the 8 channel pads: Playable BANK 1 / BANK 2 (TouchDownOverlay supports multi-touch while holding SOLO/MUTE)
            HStack(spacing: 6) {
                bankToggle("BANK 1", bank: 0)
                bankToggle("BANK 2", bank: 1)
            }
            .frame(width: leftColumnWidth)

            // Right side: Hold-to-Solo & Hold-to-Mute bridged cleanly across column seams
            ZStack {
                HStack(spacing: 10) {
                    HoldModifierButton(
                        title: "SOLO",
                        isHeld: $isChannelSoloHeld,
                        hasActiveTargets: anyChannelSoloed,
                        activeColor: theme.soloAmber,
                        compact: false
                    )
                    .frame(width: 124, height: 40)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(Color.black, lineWidth: 1.6)
                            .allowsHitTesting(false)
                    )

                    HoldModifierButton(
                        title: "MUTE",
                        isHeld: $isChannelMuteHeld,
                        hasActiveTargets: anyChannelMuted,
                        activeColor: theme.muteRed,
                        compact: false
                    )
                    .frame(width: 124, height: 40)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(Color.black, lineWidth: 1.6)
                            .allowsHitTesting(false)
                    )
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.32))
                .cornerRadius(9)
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(Color.black, lineWidth: 1.5)
                        .allowsHitTesting(false)
                )

                // Status / error message anchored cleanly to far right
                HStack {
                    Spacer()
                    if let msg = audio.statusMessage {
                        Text(msg)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(.green)
                            .lineLimit(1)
                    } else if let err = audio.lastError {
                        Text(err)
                            .font(.system(size: 10))
                            .foregroundColor(.red)
                            .lineLimit(1)
                    }
                }
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func bankToggle(_ title: String, bank: Int) -> some View {
        let isSelected = audio.selectedBank == bank
        return Text(title)
            .font(.system(size: 12, weight: .heavy, design: .rounded))
            .foregroundColor(isSelected ? .black : .white.opacity(0.75))
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(isSelected ? amber : panelDark)
            .cornerRadius(7)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(isSelected ? amber : borderDark, lineWidth: 1.2)
                    .padding(1.2)
                    .allowsHitTesting(false)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(Color.black, lineWidth: 1.6)
                    .allowsHitTesting(false)
            )
            .overlay(
                TouchDownOverlay(
                    onTouchDown: {
                        audio.selectBank(bank, autoSelectChannel: false)
                    },
                    onTouchUp: {}
                )
            )
    }

    // MARK: - Prominent M / S Waveform Badges

    @ViewBuilder
    private func channelStateBadges(isSoloed: Bool, isMuted: Bool, compact: Bool) -> some View {
        if isSoloed || isMuted {
            let badgeW: CGFloat = compact ? 26 : 32
            let badgeH: CGFloat = compact ? 26 : 30
            let fontSize: CGFloat = compact ? 14 : 16
            let cornerR: CGFloat = compact ? 5 : 6

            HStack(spacing: compact ? 4 : 7) {
                if isSoloed {
                    Text("S")
                        .font(.system(size: fontSize, weight: .black, design: .rounded))
                        .foregroundColor(.black)
                        .frame(width: badgeW, height: badgeH)
                        .background(theme.soloAmber)
                        .cornerRadius(cornerR)
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerR)
                                .stroke(Color.black, lineWidth: 1.8)
                        )
                        .shadow(color: Color.black.opacity(0.70), radius: 4, x: 0, y: 2)
                }

                if isMuted {
                    Text("M")
                        .font(.system(size: fontSize, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                        .frame(width: badgeW, height: badgeH)
                        .background(theme.muteRed)
                        .cornerRadius(cornerR)
                        .overlay(
                            RoundedRectangle(cornerRadius: cornerR)
                                .stroke(Color.black, lineWidth: 1.8)
                        )
                        .shadow(color: Color.black.opacity(0.70), radius: 4, x: 0, y: 2)
                }
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: - MAIN Channel Cell (Left Column — Hold-Modifier Rim Feedback + Large M / S Badges Over Wave)

    private func mainLaneCell(chIdx: Int) -> some View {
        let ch = audio.channels[chIdx]
        let ref = AuditionSlotRef(channelIndex: chIdx, slot: .main)
        let mainSlot = ch.slots[AuditionSlot.main.rawValue]
        let isDragSrc = (dragSource == ref)
        let isSelectedSrc = (selectedMoveSource == ref)
        let isHoverTarget = (dragHoverTarget == ref && dragSource != nil && dragSource != ref)
        let isFlashing = (audio.auditionFlash == ref)
        let isSelected = (audio.selectedChannelId == chIdx)

        let bgColor: Color = {
            if isChannelMuteHeld && ch.isMuted { return theme.muteRed.opacity(0.22) }
            if isChannelSoloHeld && ch.isSoloed { return theme.soloAmber.opacity(0.22) }
            if isHoverTarget { return moveGold.opacity(0.28) }
            if isDragSrc || isSelectedSrc { return moveGold.opacity(0.22) }
            if isMoveMode && mainSlot.hasAudio { return moveGold.opacity(0.11) }
            if isClearMode && mainSlot.hasAudio { return clearRed.opacity(0.14) }
            if isFlashing { return amber.opacity(0.32) }
            return isSelected ? Color(red: 0.16, green: 0.14, blue: 0.11) : panelDark
        }()

        let innerRimColor: Color = {
            if isChannelMuteHeld { return ch.isMuted ? theme.muteRed : theme.muteRed.opacity(0.42) }
            if isChannelSoloHeld { return ch.isSoloed ? theme.soloAmber : theme.soloAmber.opacity(0.42) }
            if isHoverTarget { return Color.cyan }
            if isDragSrc || isSelectedSrc { return moveGold }
            if isMoveMode && mainSlot.hasAudio { return moveGold.opacity(0.88) }
            if isClearMode && mainSlot.hasAudio { return clearRed.opacity(0.85) }
            return isSelected ? Color(hex: ch.colorHex) : borderDark.opacity(0.75)
        }()

        let innerRimWidth: CGFloat = (isHoverTarget || isDragSrc || isSelectedSrc)
            ? 2.0
            : ((isModifierHeld || ((isMoveMode || isClearMode) && mainSlot.hasAudio)) ? 1.5 : 1.0)

        let cellContent = HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(ch.name)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor((!mainSlot.hasAudio || ch.isMuted) ? .gray : .white)
                    .lineLimit(1)
                Text(
                    isHoverTarget
                        ? (mainSlot.hasAudio ? "DROP TO SWAP" : "DROP TO MOVE")
                        : (mainSlot.hasAudio ? "CH \(chIdx + 1) · MAIN" : "CH \(chIdx + 1) · EMPTY")
                )
                .font(.system(size: 8.5, weight: isHoverTarget ? .heavy : .regular, design: .monospaced))
                .foregroundColor(isHoverTarget ? .cyan : ((isMoveMode && mainSlot.hasAudio) ? moveGold : .gray))
            }
            Spacer(minLength: 2)
            ZStack(alignment: .trailing) {
                if mainSlot.hasAudio {
                    if isClearMode && !isModifierHeld {
                        Image(systemName: "trash.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(clearRed)
                    } else {
                        MiniWaveformView(
                            bins: mainSlot.primaryWaveformBins,
                            color: Color(hex: ch.colorHex),
                            binStep: 3
                        )
                        .frame(width: 56, height: 24)
                        .opacity(isDragSrc ? 0.35 : (ch.isMuted ? 0.35 : 0.95))
                    }
                } else {
                    Image(systemName: isHoverTarget ? "arrow.down.to.line" : "plus")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(isHoverTarget ? .cyan : .gray.opacity(0.7))
                }

                channelStateBadges(isSoloed: ch.isSoloed, isMuted: ch.isMuted, compact: true)
            }
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(bgColor)
        .cornerRadius(7)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(innerRimColor, lineWidth: innerRimWidth)
                .padding(1.5)
                .allowsHitTesting(false)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(Color.black, lineWidth: 1.8)
                .allowsHitTesting(false)
        )
        .background(slotFrameReader(for: ref))

        return applySlotInteractions(to: cellContent, ref: ref, isOccupied: mainSlot.hasAudio)
    }

    // MARK: - Audition Cards (A, B, C — Black Outer Rim + Prominent M / S Icons Right Over the Wave)

    @ViewBuilder
    private func auditionCard(chIdx: Int, slot: AuditionSlot) -> some View {
        let ch = audio.channels[chIdx]
        let ref = AuditionSlotRef(channelIndex: chIdx, slot: slot)
        let data = ch.slots[slot.rawValue]
        let isDragSrc = (dragSource == ref)
        let isSelectedSrc = (selectedMoveSource == ref)
        let isHoverTarget = (dragHoverTarget == ref && dragSource != nil && dragSource != ref)
        let isFlashing = (audio.auditionFlash == ref)
        let waveColor = Color(hex: ch.colorHex)

        if !data.hasAudio {
            let emptyStrokeColor: Color = {
                if isChannelMuteHeld { return ch.isMuted ? theme.muteRed.opacity(0.75) : theme.muteRed.opacity(0.32) }
                if isChannelSoloHeld { return ch.isSoloed ? theme.soloAmber.opacity(0.75) : theme.soloAmber.opacity(0.32) }
                if isHoverTarget { return Color.cyan }
                if isMoveMode && selectedMoveSource != nil { return moveGold.opacity(0.55) }
                return Color.white.opacity(0.14)
            }()

            let emptyCard = ZStack {
                RoundedRectangle(cornerRadius: 7)
                    .fill(isHoverTarget ? moveGold.opacity(0.22) : panelDark.opacity(0.72))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(
                                emptyStrokeColor,
                                style: StrokeStyle(
                                    lineWidth: (isHoverTarget || isModifierHeld) ? 1.5 : 1.0,
                                    dash: (isHoverTarget || isModifierHeld) ? [] : [5, 4]
                                )
                            )
                            .padding(1.5)
                            .allowsHitTesting(false)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(Color.black, lineWidth: 1.8)
                            .allowsHitTesting(false)
                    )

                HStack(spacing: 6) {
                    Image(systemName: isHoverTarget ? "arrow.down.to.line" : (isMoveMode && selectedMoveSource != nil ? "arrow.down.to.line" : "plus.circle"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(isHoverTarget ? .cyan : (isMoveMode && selectedMoveSource != nil ? moveGold : .gray))
                    if isHoverTarget {
                        Text("DROP TO MOVE")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .foregroundColor(.cyan)
                    } else if isMoveMode && selectedMoveSource != nil {
                        Text("MOVE HERE")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(moveGold)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(slotFrameReader(for: ref))

            applySlotInteractions(to: emptyCard, ref: ref, isOccupied: false)
        } else {
            let innerRimColor: Color = {
                if isChannelMuteHeld { return ch.isMuted ? theme.muteRed : theme.muteRed.opacity(0.42) }
                if isChannelSoloHeld { return ch.isSoloed ? theme.soloAmber : theme.soloAmber.opacity(0.42) }
                if isHoverTarget { return Color.cyan }
                if isDragSrc || isSelectedSrc { return moveGold }
                if isMoveMode { return moveGold.opacity(0.90) }
                if isClearMode { return clearRed.opacity(0.88) }
                return borderDark.opacity(0.8)
            }()

            let innerRimWidth: CGFloat = (isHoverTarget || isDragSrc || isSelectedSrc)
                ? 2.0
                : ((isModifierHeld || isMoveMode || isClearMode) ? 1.5 : 1.0)

            let occupiedCard = ZStack(alignment: .bottomLeading) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(
                            isChannelMuteHeld && ch.isMuted
                                ? theme.muteRed.opacity(0.22)
                                : (isChannelSoloHeld && ch.isSoloed
                                    ? theme.soloAmber.opacity(0.22)
                                    : (isHoverTarget
                                        ? moveGold.opacity(0.28)
                                        : (isDragSrc || isSelectedSrc
                                            ? moveGold.opacity(0.20)
                                            : (isClearMode
                                                ? clearRed.opacity(0.14)
                                                : (isMoveMode
                                                    ? moveGold.opacity(0.11)
                                                    : (isFlashing ? amber.opacity(0.25) : panelDark))))))
                        )

                    MiniWaveformView(bins: data.primaryWaveformBins, color: waveColor, binStep: 2)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .opacity(isDragSrc ? 0.28 : (ch.isMuted ? 0.36 : (isSelectedSrc ? 0.60 : 0.92)))

                    // Decent-sized S / M badges seated cleanly on top of the waveform block
                    channelStateBadges(isSoloed: ch.isSoloed, isMuted: ch.isMuted, compact: false)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(innerRimColor, lineWidth: innerRimWidth)
                        .padding(1.5)
                        .allowsHitTesting(false)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.black, lineWidth: 1.8)
                        .allowsHitTesting(false)
                )

                // Bottom-Left Slot Badge (A / B / C)
                Text(slot.label)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(isClearMode ? .white : .black)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        isHoverTarget
                            ? Color.cyan
                            : (isDragSrc || isSelectedSrc
                                ? Color.cyan
                                : (isClearMode ? clearRed : (isMoveMode ? moveGold : amber)))
                    )
                    .cornerRadius(3)
                    .padding(6)
                    .allowsHitTesting(false)

                // Top-Right Sample Name Tag
                VStack {
                    HStack {
                        Spacer()
                        Text(data.primarySampleName)
                            .font(.system(size: 8.5, weight: .medium))
                            .foregroundColor(.white.opacity(ch.isMuted ? 0.55 : 0.85))
                            .lineLimit(1)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.black.opacity(0.55))
                            .cornerRadius(3)
                    }
                    .padding(5)
                    Spacer()
                }
                .allowsHitTesting(false)

                // Contextual Mode Pill (drag target / cross-bank selected / clear badge)
                if !isModifierHeld {
                    if isHoverTarget {
                        HStack {
                            Spacer()
                            Text("SWAP")
                                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                                .foregroundColor(.black)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.cyan)
                                .cornerRadius(3)
                        }
                        .padding(6)
                        .allowsHitTesting(false)
                    } else if isSelectedSrc {
                        HStack {
                            Spacer()
                            Text("SELECTED")
                                .font(.system(size: 8, weight: .heavy, design: .monospaced))
                                .foregroundColor(.black)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.cyan)
                                .cornerRadius(3)
                        }
                        .padding(6)
                        .allowsHitTesting(false)
                    } else if isClearMode {
                        HStack {
                            Spacer()
                            Image(systemName: "trash.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(clearRed)
                                .cornerRadius(4)
                        }
                        .padding(6)
                        .allowsHitTesting(false)
                    }
                }
            }
            .background(slotFrameReader(for: ref))

            applySlotInteractions(to: occupiedCard, ref: ref, isOccupied: true)
        }
    }

    // MARK: - Unified Mode Interaction Wrapper (Multi-Touch Safe Hold SOLO / MUTE + Drag-and-Drop)

    @ViewBuilder
    private func applySlotInteractions<Content: View>(
        to content: Content,
        ref: AuditionSlotRef,
        isOccupied: Bool
    ) -> some View {
        if isModifierHeld {
            content
                .overlay(
                    TouchDownOverlay(
                        onTouchDown: {
                            if isChannelSoloHeld {
                                audio.toggleChannelSolo(channelIndex: ref.channelIndex)
                            } else if isChannelMuteHeld {
                                audio.toggleChannelMute(channelIndex: ref.channelIndex)
                            }
                        },
                        onTouchUp: {}
                    )
                )
        } else {
            switch mode {
            case .audition:
                content
                    .overlay(
                        TouchDownOverlay(
                            onTouchDown: {
                                if isChannelSoloHeld {
                                    audio.toggleChannelSolo(channelIndex: ref.channelIndex)
                                } else if isChannelMuteHeld {
                                    audio.toggleChannelMute(channelIndex: ref.channelIndex)
                                } else if isOccupied {
                                    audio.triggerChannel(ref.channelIndex, slotOverride: ref.slot)
                                    if audio.selectedChannelId != ref.channelIndex {
                                        audio.selectChannel(ref.channelIndex)
                                    }
                                } else {
                                    DispatchQueue.main.async {
                                        onRequestImport(ImportTarget(channelIndex: ref.channelIndex, slot: ref.slot, layerIndex: 0))
                                    }
                                }
                            },
                            onTouchUp: {
                                if !isChannelSoloHeld && !isChannelMuteHeld && isOccupied {
                                    audio.releaseChannel(ref.channelIndex)
                                }
                            }
                        )
                    )

            case .moveSwap:
                if isOccupied {
                    content
                        .contentShape(Rectangle())
                        .onTapGesture {
                            handleMoveModeTap(ref, isOccupied: true)
                        }
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 6, coordinateSpace: .named("auditionGrid"))
                                .onChanged { value in
                                    if dragSource == nil {
                                        dragSource = ref
                                        selectedMoveSource = nil
                                    }
                                    dragLocation = value.location
                                    dragHoverTarget = hitTestSlot(at: value.location)
                                }
                                .onEnded { value in
                                    let target = hitTestSlot(at: value.location)
                                    if let src = dragSource, let dst = target, src != dst {
                                        performMoveOrSwap(from: src, to: dst)
                                    }
                                    clearDragState()
                                }
                        )
                } else {
                    content
                        .contentShape(Rectangle())
                        .onTapGesture {
                            handleMoveModeTap(ref, isOccupied: false)
                        }
                }

            case .clearSlot:
                content
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if isOccupied {
                            audio.clearSlot(ref)
                        }
                    }
            }
        }
    }

    // MARK: - Floating Drag Ghost Card

    private func dragGhostCard(for ref: AuditionSlotRef) -> some View {
        let ch = audio.channels[ref.channelIndex]
        let slotData = ch.slots[ref.slot.rawValue]
        let willSwap: Bool = {
            guard let dst = dragHoverTarget, dst != ref else { return false }
            return audio.channels[dst.channelIndex].slots[dst.slot.rawValue].hasAudio
        }()

        return HStack(spacing: 8) {
            Text(ref.slot.label)
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundColor(.black)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(moveGold)
                .cornerRadius(4)

            VStack(alignment: .leading, spacing: 1) {
                Text(slotData.primarySampleName)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(
                    dragHoverTarget != nil && dragHoverTarget != ref
                        ? (willSwap ? "RELEASE TO SWAP" : "RELEASE TO MOVE")
                        : "CH \(ref.channelIndex + 1) · \(ch.name)"
                )
                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                .foregroundColor(dragHoverTarget != nil && dragHoverTarget != ref ? .cyan : moveGold)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(width: 200)
        .background(Color(red: 0.14, green: 0.12, blue: 0.06).opacity(0.96))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(moveGold, lineWidth: 1.6)
                .padding(1.5)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.black, lineWidth: 1.8)
        )
        .shadow(color: Color.black.opacity(0.70), radius: 12, x: 0, y: 6)
    }

    // MARK: - Helpers

    private func slotFrameReader(for ref: AuditionSlotRef) -> some View {
        GeometryReader { geo in
            Color.clear.preference(
                key: AuditionSlotFramesKey.self,
                value: [ref.id: geo.frame(in: .named("auditionGrid"))]
            )
        }
    }

    private func hitTestSlot(at point: CGPoint) -> AuditionSlotRef? {
        for chIdx in rowIndices {
            for slot in AuditionSlot.allCases {
                let candidate = AuditionSlotRef(channelIndex: chIdx, slot: slot)
                if let rect = slotFrames[candidate.id], rect.contains(point) {
                    return candidate
                }
            }
        }
        return nil
    }

    private func handleMoveModeTap(_ ref: AuditionSlotRef, isOccupied: Bool) {
        if let src = selectedMoveSource {
            if src == ref {
                selectedMoveSource = nil
            } else {
                performMoveOrSwap(from: src, to: ref)
                selectedMoveSource = nil
            }
        } else if isOccupied {
            selectedMoveSource = ref
        }
    }

    private func performMoveOrSwap(from src: AuditionSlotRef, to dst: AuditionSlotRef) {
        guard src != dst,
              dst.channelIndex >= 0, dst.channelIndex < audio.channels.count else { return }
        let dstOccupied = audio.channels[dst.channelIndex].slots[dst.slot.rawValue].hasAudio
        if dstOccupied {
            audio.swapSlots(src, dst)
        } else {
            audio.moveSlot(from: src, to: dst)
        }
    }

    private func clearDragState() {
        dragSource = nil
        dragHoverTarget = nil
    }

    private func exitModes() {
        clearDragState()
        selectedMoveSource = nil
        mode = .audition
    }
}