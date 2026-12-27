import SwiftUI

private struct MoveConflict: Identifiable {
    let source: AuditionSlotRef
    let destination: AuditionSlotRef
    var id: String { "\(source.id)->\(destination.id)" }
}

// MARK: - Audition & Move Overlay (Cross-Bank Swap / Replace / + Loader + Gate/Loop Release)

struct AuditionManagerOverlay: View {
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
            audio.selectBank(bank, autoSelectChannel: false)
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
                TouchDownOverlay(
                    onTouchDown: {
                        handleSlotTap(ref, isOccupied: mainSlot.hasAudio)
                    },
                    onTouchUp: {
                        if moveSource == nil && mainSlot.hasAudio {
                            audio.releaseChannel(ref.channelIndex)
                        }
                    }
                )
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
                    TouchDownOverlay(
                        onTouchDown: {
                            handleSlotTap(ref, isOccupied: true)
                        },
                        onTouchUp: {
                            if moveSource == nil {
                                audio.releaseChannel(ref.channelIndex)
                            }
                        }
                    )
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