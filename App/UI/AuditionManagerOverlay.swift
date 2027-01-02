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

// MARK: - Audition Manager Overlay (Instant Audition | Drag-and-Drop Move/Swap | One-Tap Clear Slot)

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

    // Live drag-and-drop state for Move / Swap mode
    @State private var slotFrames: [String: CGRect] = [:]
    @State private var dragSource: AuditionSlotRef? = nil
    @State private var dragLocation: CGPoint = .zero
    @State private var dragHoverTarget: AuditionSlotRef? = nil

    private let moveYellow = Color(red: 0.98, green: 0.84, blue: 0.22)
    private let clearRed = Color(red: 0.94, green: 0.30, blue: 0.30)

    private var rowIndices: Range<Int> {
        let start = audio.selectedBank * 8
        return start..<min(start + 8, audio.channels.count)
    }

    private var isMoveMode: Bool { mode == .moveSwap }
    private var isClearMode: Bool { mode == .clearSlot }

    var body: some View {
        ZStack {
            // Backdrop tints warm yellow in Move / Swap mode so mode state is unmistakable
            (isMoveMode
                ? Color(red: 0.14, green: 0.11, blue: 0.02).opacity(0.88)
                : Color.black.opacity(0.78))
                .ignoresSafeArea()

            VStack(spacing: 10) {
                headerBar

                // Column Headers
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        bankToggle("BANK 1", bank: 0)
                        bankToggle("BANK 2", bank: 1)
                    }
                    .frame(width: 196)

                    ForEach(AuditionSlot.auditionColumns) { col in
                        Text(col.columnTitle)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(isMoveMode ? moveYellow : (isClearMode ? clearRed : amber))
                            .frame(maxWidth: .infinity)
                    }
                }

                // 8 Channel Rows × (MAIN + A / B / C) Grid with Drag-and-Drop Coordinate Space
                ZStack(alignment: .topLeading) {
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

                    // Floating Drag Preview Card under finger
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
            .padding(14)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        isMoveMode ? moveYellow.opacity(0.75) : (isClearMode ? clearRed.opacity(0.55) : Color.clear),
                        lineWidth: isMoveMode ? 2.0 : 1.5
                    )
                    .padding(6)
                    .allowsHitTesting(false)
            )
        }
        .onChange(of: audio.selectedBank) { _, _ in
            dragSource = nil
            dragHoverTarget = nil
        }
    }

    // MARK: - Top Header Bar (Mode Toggles: Move / Swap, Clear Slot, Cancel beside Done)

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if isMoveMode {
                    if let src = selectedMoveSource {
                        Text("MOVE / SWAP · SELECTED: \(audio.shortRefLabel(src))")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(moveYellow)
                        Text("Tap any target slot (or switch BANK 1 / 2) to move or swap instantly — or drag and drop any card directly.")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.88))
                    } else {
                        Text("MOVE / SWAP MODE")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(moveYellow)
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
                    Text("Tap any loaded slot to audition instantly. Tap + on an empty slot to load a WAV. Use Move/Swap or Clear Slot to manage.")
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
                .frame(height: 32)
                .background(isMoveMode ? moveYellow : cardDark)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isMoveMode ? moveYellow : borderDark, lineWidth: isMoveMode ? 1.4 : 1)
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
                .frame(height: 32)
                .background(isClearMode ? clearRed : Color(red: 0.22, green: 0.11, blue: 0.12))
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isClearMode ? clearRed : clearRed.opacity(0.55), lineWidth: isClearMode ? 1.4 : 1)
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
                        .frame(height: 32)
                        .background(Color.red.opacity(0.35))
                        .cornerRadius(6)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.red.opacity(0.8), lineWidth: 1))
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
                    .frame(height: 32)
                    .background(isMoveMode ? moveYellow : amber)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            isMoveMode
                ? Color(red: 0.24, green: 0.19, blue: 0.05)
                : (isClearMode ? Color(red: 0.22, green: 0.09, blue: 0.10) : panelDark)
        )
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(
                    isMoveMode ? moveYellow : (isClearMode ? clearRed : borderDark),
                    lineWidth: (isMoveMode || isClearMode) ? 1.5 : 1
                )
        )
    }

    // MARK: - Bottom SOLO / MUTE & Status Footer

    private var bottomFooterBar: some View {
        HStack(spacing: 10) {
            if !audio.channels.isEmpty {
                let ch = audio.channels[min(max(audio.selectedChannelId, 0), max(0, audio.channels.count - 1))]
                HStack(spacing: 4) {
                    Button(action: {
                        audio.toggleChannelSolo(channelIndex: ch.id)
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
                        audio.toggleChannelMute(channelIndex: ch.id)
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
            }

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

    private func bankToggle(_ title: String, bank: Int) -> some View {
        let isSelected = audio.selectedBank == bank
        let tint = isMoveMode ? moveYellow : amber
        return Button(action: {
            audio.selectBank(bank, autoSelectChannel: false)
        }) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(isSelected ? tint : .gray)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(isSelected ? tint.opacity(0.18) : panelDark)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isSelected ? tint : borderDark, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - MAIN Channel Cell (Left Column)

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
            if isHoverTarget { return moveYellow.opacity(0.32) }
            if isDragSrc || isSelectedSrc { return moveYellow.opacity(0.24) }
            if isClearMode && mainSlot.hasAudio { return clearRed.opacity(0.14) }
            if isMoveMode { return Color(red: 0.16, green: 0.14, blue: 0.06) }
            if isFlashing { return amber.opacity(0.32) }
            return isSelected ? Color(red: 0.16, green: 0.14, blue: 0.11) : panelDark
        }()

        let strokeColor: Color = {
            if isHoverTarget { return Color.cyan }
            if isDragSrc || isSelectedSrc { return moveYellow }
            if isMoveMode { return moveYellow.opacity(0.60) }
            if isClearMode && mainSlot.hasAudio { return clearRed.opacity(0.80) }
            return isSelected ? Color(hex: ch.colorHex) : borderDark
        }()

        let lineWidth: CGFloat = (isHoverTarget || isDragSrc || isSelectedSrc) ? 2.0 : ((isMoveMode || (isClearMode && mainSlot.hasAudio)) ? 1.25 : 1.0)
        let useDash = isMoveMode && !isDragSrc && !isSelectedSrc && !isHoverTarget

        let cellContent = HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(ch.name)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(mainSlot.hasAudio ? .white : .gray)
                    .lineLimit(1)
                Text(
                    isHoverTarget
                        ? (mainSlot.hasAudio ? "DROP TO SWAP" : "DROP TO MOVE")
                        : (mainSlot.hasAudio ? "CH \(chIdx + 1) · MAIN" : "CH \(chIdx + 1) · EMPTY")
                )
                .font(.system(size: 8, weight: isHoverTarget ? .heavy : .regular, design: .monospaced))
                .foregroundColor(isHoverTarget ? .cyan : (isMoveMode ? moveYellow.opacity(0.9) : .gray))
            }
            Spacer(minLength: 2)
            if mainSlot.hasAudio {
                if isClearMode {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(clearRed)
                } else {
                    MiniWaveformView(
                        bins: mainSlot.primaryWaveformBins,
                        color: Color(hex: ch.colorHex),
                        binStep: 3
                    )
                    .frame(width: 48, height: 22)
                    .opacity(isDragSrc ? 0.35 : 0.95)
                }
            } else {
                Image(systemName: isHoverTarget ? "arrow.down.to.line" : "plus")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(isHoverTarget ? .cyan : (isMoveMode ? moveYellow.opacity(0.75) : .gray.opacity(0.7)))
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(bgColor)
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(strokeColor, style: StrokeStyle(lineWidth: lineWidth, dash: useDash ? [4, 3] : []))
        )
        .background(slotFrameReader(for: ref))

        return applySlotInteractions(to: cellContent, ref: ref, isOccupied: mainSlot.hasAudio)
    }

    // MARK: - Audition Cards (A, B, C — No Corner MOVE Badges)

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
            let emptyCard = ZStack {
                RoundedRectangle(cornerRadius: 7)
                    .fill(
                        isHoverTarget
                            ? moveYellow.opacity(0.24)
                            : (isMoveMode ? moveYellow.opacity(0.08) : panelDark.opacity(0.75))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(
                                isHoverTarget
                                    ? Color.cyan
                                    : (isMoveMode ? moveYellow.opacity(0.72) : Color.white.opacity(0.18)),
                                style: StrokeStyle(
                                    lineWidth: isHoverTarget ? 2.0 : (isMoveMode ? 1.4 : 1.0),
                                    dash: isHoverTarget ? [] : [5, 4]
                                )
                            )
                    )

                HStack(spacing: 6) {
                    Image(systemName: isHoverTarget ? "arrow.down.to.line" : (isMoveMode ? "arrow.down.to.line" : "plus.circle"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(isHoverTarget ? .cyan : (isMoveMode ? moveYellow : .gray))
                    if isHoverTarget {
                        Text("DROP TO MOVE")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                            .foregroundColor(.cyan)
                    } else if isMoveMode && selectedMoveSource != nil {
                        Text("MOVE HERE")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(moveYellow)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(slotFrameReader(for: ref))

            applySlotInteractions(to: emptyCard, ref: ref, isOccupied: false)
        } else {
            let occupiedCard = ZStack(alignment: .bottomLeading) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(
                            isHoverTarget
                                ? moveYellow.opacity(0.30)
                                : (isDragSrc || isSelectedSrc
                                    ? moveYellow.opacity(0.22)
                                    : (isClearMode
                                        ? clearRed.opacity(0.14)
                                        : (isMoveMode
                                            ? Color(red: 0.16, green: 0.14, blue: 0.06)
                                            : (isFlashing ? amber.opacity(0.25) : panelDark))))
                        )

                    MiniWaveformView(bins: data.primaryWaveformBins, color: waveColor, binStep: 2)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .opacity(isDragSrc ? 0.28 : (isSelectedSrc ? 0.60 : 0.92))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(
                            isHoverTarget
                                ? Color.cyan
                                : (isDragSrc || isSelectedSrc
                                    ? moveYellow
                                    : (isMoveMode
                                        ? moveYellow.opacity(0.65)
                                        : (isClearMode ? clearRed.opacity(0.85) : borderDark))),
                            style: StrokeStyle(
                                lineWidth: (isHoverTarget || isDragSrc || isSelectedSrc) ? 2.0 : ((isMoveMode || isClearMode) ? 1.3 : 1.0),
                                dash: (isMoveMode && !isDragSrc && !isSelectedSrc && !isHoverTarget) ? [4, 3] : []
                            )
                        )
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
                                : (isClearMode ? clearRed : (isMoveMode ? moveYellow : amber)))
                    )
                    .cornerRadius(3)
                    .padding(5)
                    .allowsHitTesting(false)

                // Top-Right Sample Name Tag
                VStack {
                    HStack {
                        Spacer()
                        Text(data.primarySampleName)
                            .font(.system(size: 8, weight: .medium))
                            .foregroundColor(.white.opacity(0.85))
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

                // Contextual Mode Pill (only when dragging/hovering/selected/clearing — never cluttered in normal audition mode)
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
                    .padding(5)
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
                    .padding(5)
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
                    .padding(5)
                    .allowsHitTesting(false)
                }
            }
            .background(slotFrameReader(for: ref))

            applySlotInteractions(to: occupiedCard, ref: ref, isOccupied: true)
        }
    }

    // MARK: - Unified Mode Interaction Wrapper (Zero Gesture Conflicts)

    @ViewBuilder
    private func applySlotInteractions<Content: View>(
        to content: Content,
        ref: AuditionSlotRef,
        isOccupied: Bool
    ) -> some View {
        switch mode {
        case .audition:
            if isOccupied {
                content
                    .overlay(
                        TouchDownOverlay(
                            onTouchDown: {
                                audio.triggerChannel(ref.channelIndex, slotOverride: ref.slot)
                                if audio.selectedChannelId != ref.channelIndex {
                                    audio.selectChannel(ref.channelIndex)
                                }
                            },
                            onTouchUp: {
                                audio.releaseChannel(ref.channelIndex)
                            }
                        )
                    )
            } else {
                content
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onRequestImport(ImportTarget(channelIndex: ref.channelIndex, slot: ref.slot, layerIndex: 0))
                    }
            }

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
                .background(moveYellow)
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
                .foregroundColor(dragHoverTarget != nil && dragHoverTarget != ref ? .cyan : moveYellow)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(width: 196)
        .background(Color(red: 0.14, green: 0.12, blue: 0.05).opacity(0.96))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(moveYellow, lineWidth: 1.8)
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