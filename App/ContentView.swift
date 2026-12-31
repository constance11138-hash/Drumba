import SwiftUI

// MARK: - Standalone App Shell (Hosts Standalone Header Bar + Shared InstrumentView)

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var audio: AudioEngine
    @State private var showSaveKitSheet = false
    @State private var showSoundBrowser = false
    @State private var showWrenchSettings = false
    @State private var browserTab: BrowserLibraryTab = .oneShots

    // Temporary test-reference performance bar (flip to false or remove for final release)
    private let showDebugPerfBar = true

    private let panelDark = Color(red: 0.09, green: 0.10, blue: 0.12)
    private let cardDark = Color(red: 0.13, green: 0.14, blue: 0.16)
    private let borderDark = Color(red: 0.22, green: 0.23, blue: 0.26)
    private let amber = Color(red: 0.96, green: 0.65, blue: 0.20)

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.07, blue: 0.08).ignoresSafeArea()

            VStack(spacing: 0) {
                topHeaderBar
                Rectangle().fill(Color.black.opacity(0.85)).frame(height: 1)

                InstrumentView(
                    audio: audio,
                    showSaveKitSheet: $showSaveKitSheet,
                    showSoundBrowser: $showSoundBrowser,
                    browserTab: $browserTab
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSaveKitSheet) {
            SaveKitWithTagsSheet(audio: audio, amber: amber)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .inactive || newPhase == .background {
                audio.saveSessionNow()
            }
        }
    }

    // MARK: - Standalone Top Header Bar

    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            // Left Half: Read-Only Kit Name Reader + SAVE / LOAD
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Text("KIT:")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(amber.opacity(0.9))
                    Text(audio.currentKitName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                }
                .padding(.horizontal, 10)
                .frame(minWidth: 124, maxWidth: 168, minHeight: 34, maxHeight: 34)
                .background(cardDark)
                .cornerRadius(6)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark, lineWidth: 1))

                Button {
                    showSaveKitSheet = true
                } label: {
                    Text("SAVE")
                        .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                        .foregroundColor(.white.opacity(0.92))
                        .padding(.horizontal, 11)
                        .frame(height: 34)
                        .background(cardDark)
                        .cornerRadius(6)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    browserTab = .drumKits
                    withAnimation(.easeOut(duration: 0.15)) {
                        showSoundBrowser = true
                    }
                } label: {
                    Text("LOAD")
                        .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                        .foregroundColor(amber)
                        .padding(.horizontal, 11)
                        .frame(height: 34)
                        .background(Color(red: 0.20, green: 0.15, blue: 0.09))
                        .cornerRadius(6)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(amber.opacity(0.8), lineWidth: 1))
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity)

            // Dead-Center Mode Tabs
            HStack(spacing: 2) {
                headerTab("Edit", isActive: true)
                headerTab("FX", isActive: false)
                headerTab("Mixer", isActive: false)
            }
            .padding(3)
            .background(cardDark)
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderDark, lineWidth: 1))

            // Right Half: Undo / Redo right beside DSP/CPU/GPU pill bar + MIDI + Help + Wrench
            HStack(spacing: 6) {
                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Button(action: {}) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.gray)
                            .frame(width: 32, height: 32)
                            .background(cardDark)
                            .cornerRadius(6)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button(action: {}) {
                        Image(systemName: "arrow.uturn.forward")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.gray)
                            .frame(width: 32, height: 32)
                            .background(cardDark)
                            .cornerRadius(6)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                if showDebugPerfBar {
                    PerformanceMonitorBar(meters: audio.meters, amber: amber)
                }

                VStack(spacing: 0) {
                    Text("MIDI")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white)
                    Text("CH_10")
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundColor(.gray)
                }
                .padding(.horizontal, 9)
                .frame(height: 32)
                .background(cardDark)
                .cornerRadius(6)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark, lineWidth: 1))

                Image(systemName: "questionmark.circle")
                    .foregroundColor(.gray)
                    .frame(width: 32, height: 32)
                    .background(cardDark)
                    .cornerRadius(6)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(borderDark, lineWidth: 1))

                // Wrench Settings Popover (UNIVERSE Far E/W Backdrop Controls + Tier Badge + Init Kit Reset)
                Button {
                    showWrenchSettings.toggle()
                } label: {
                    Image(systemName: "wrench.and.screwdriver")
                        .foregroundColor(showWrenchSettings ? amber : .gray)
                        .frame(width: 32, height: 32)
                        .background(showWrenchSettings ? Color(red: 0.20, green: 0.15, blue: 0.09) : cardDark)
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(showWrenchSettings ? amber.opacity(0.8) : borderDark, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showWrenchSettings, arrowEdge: .top) {
                    UniverseNebulaControlsView(
                        onResetInitKit: {
                            showWrenchSettings = false
                            audio.resetToInitKit()
                        }
                    )
                    .frame(width: 332, height: 430)
                    .preferredColorScheme(.dark)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(panelDark)
    }

    private func headerTab(_ title: String, isActive: Bool) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(isActive ? .black : .gray)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .background(isActive ? amber : Color.clear)
            .cornerRadius(6)
    }
}

// MARK: - Save Drum Kit With Custom Tags Sheet (Shared by Top Header & Constellation Browser)

struct SaveKitWithTagsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var audio: AudioEngine
    let amber: Color

    @State private var kitNameDraft: String = ""
    @State private var newTagInput: String = ""
    @State private var selectedTags: Set<String> = []

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    private var trimmedName: String {
        kitNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isOverwritingExisting: Bool {
        audio.savedKitNames.contains(where: { $0.caseInsensitiveCompare(trimmedName) == .orderedSame })
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // 1. Kit Name Input
                    VStack(alignment: .leading, spacing: 6) {
                        Text("KIT NAME")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .foregroundColor(amber)

                        TextField("Enter drum kit name...", text: $kitNameDraft)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(Color.black.opacity(0.45))
                            .cornerRadius(8)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.panelBorder, lineWidth: 1))
                            .onSubmit { commitSaveKit() }

                        if isOverwritingExisting {
                            Text("Will overwrite existing kit \"\(trimmedName)\" (rolling backup kept).")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(amber.opacity(0.85))
                        }
                    }

                    // 2. Add / Toggle Custom Kit Tags Right Inside Save
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("KIT TAGS")
                                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                .foregroundColor(theme.allAccent)
                            Spacer()
                            if !selectedTags.isEmpty {
                                Text("\(selectedTags.count) selected")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(amber)
                            }
                        }

                        HStack(spacing: 8) {
                            TextField("Add tag (e.g. Boom Bap, Dusty, Trap, Live)...", text: $newTagInput)
                                .font(.system(size: 13))
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 36)
                                .background(Color.black.opacity(0.45))
                                .cornerRadius(8)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.panelBorder, lineWidth: 1))
                                .onSubmit { addNewTag() }

                            Button("Add") { addNewTag() }
                                .font(.system(size: 12, weight: .heavy))
                                .foregroundColor(.black)
                                .padding(.horizontal, 14)
                                .frame(height: 36)
                                .background(newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.gray.opacity(0.4) : amber)
                                .cornerRadius(8)
                                .disabled(newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if audio.kitTagCatalog.catalogTags.isEmpty {
                            Text("Add tags above to filter this kit inside the Milky Way Constellation.")
                                .font(.system(size: 11.5))
                                .foregroundColor(.gray)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) {
                                ForEach(audio.kitTagCatalog.catalogTags, id: \.self) { tag in
                                    let isOn = selectedTags.contains(tag)
                                    Button {
                                        if isOn { selectedTags.remove(tag) }
                                        else { selectedTags.insert(tag) }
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

                    // 3. Existing Saved Kits (Tap to Overwrite or Manage)
                    if !audio.savedKitSummaries.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("SAVED KITS (\(audio.savedKitSummaries.count))")
                                .font(.system(size: 11, weight: .heavy, design: .monospaced))
                                .foregroundColor(.gray)

                            ForEach(audio.savedKitSummaries) { kit in
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(MilkyWayPalette.color(for: kit.colorIndex))
                                        .frame(width: 8, height: 8)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(kit.name)
                                            .font(.system(size: 12.5, weight: .bold))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                        if !kit.userTags.isEmpty {
                                            Text(kit.userTags.joined(separator: " · "))
                                                .font(.system(size: 9.5, design: .monospaced))
                                                .foregroundColor(amber.opacity(0.85))
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer()

                                    Button("Use Name") {
                                        kitNameDraft = kit.name
                                        selectedTags = Set(kit.userTags)
                                    }
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundColor(.white.opacity(0.85))
                                    .padding(.horizontal, 10)
                                    .frame(height: 28)
                                    .background(Color.white.opacity(0.08))
                                    .cornerRadius(6)
                                    .buttonStyle(.plain)

                                    Button {
                                        audio.deleteKit(named: kit.name)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 11.5, weight: .bold))
                                            .foregroundColor(.red)
                                            .frame(width: 28, height: 28)
                                            .background(Color.red.opacity(0.14))
                                            .cornerRadius(6)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 46)
                                .background(theme.cardFill)
                                .cornerRadius(8)
                            }
                        }
                    }
                }
                .padding(18)
            }
            .background(Color(red: 0.07, green: 0.075, blue: 0.09))
            .navigationTitle("Save Drum Kit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save Kit") { commitSaveKit() }
                        .fontWeight(.bold)
                        .foregroundColor(trimmedName.isEmpty ? .gray : amber)
                        .disabled(trimmedName.isEmpty)
                }
            }
            .onAppear {
                kitNameDraft = audio.currentKitName
                if let existing = audio.kitTagCatalog.tagsByKitName[audio.currentKitName] {
                    selectedTags = Set(existing)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func addNewTag() {
        guard let created = audio.createKitTag(newTagInput) else { return }
        selectedTags.insert(created)
        newTagInput = ""
    }

    private func commitSaveKit() {
        guard !trimmedName.isEmpty else { return }
        if !newTagInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let created = audio.createKitTag(newTagInput) {
            selectedTags.insert(created)
            newTagInput = ""
        }
        audio.saveKit(named: trimmedName, withTags: Array(selectedTags).sorted())
        dismiss()
    }
}

// MARK: - Temporary DSP / CPU / GPU Performance Monitor (Test Reference Only)

private struct PerformanceMonitorBar: View {
    @ObservedObject var meters: MeterStore
    @ObservedObject private var gpuMeter = DrumbaGPUMeter.shared
    let amber: Color

    var body: some View {
        let dspPct = max(0.0, meters.dspLoad * 100.0)
        let cpuPct = max(0.0, meters.cpuUsage * 100.0)
        let gpuPct = max(0.0, gpuMeter.gpuLoad * 100.0)

        VStack(spacing: 1) {
            metricRow(
                label: "DSP",
                percent: dspPct,
                fraction: CGFloat(min(max(meters.dspLoad, 0.0), 1.0)),
                color: barColor(for: meters.dspLoad)
            )
            metricRow(
                label: "CPU",
                percent: cpuPct,
                fraction: CGFloat(min(max(meters.cpuUsage, 0.0), 1.0)),
                color: barColor(for: meters.cpuUsage)
            )
            metricRow(
                label: "GPU",
                percent: gpuPct,
                fraction: CGFloat(min(max(gpuMeter.gpuLoad, 0.0), 1.0)),
                color: barColor(for: gpuMeter.gpuLoad)
            )
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .frame(width: 126, height: 34)
        .background(Color(red: 0.13, green: 0.14, blue: 0.16))
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color(red: 0.22, green: 0.23, blue: 0.26), lineWidth: 1)
        )
    }

    private func metricRow(label: String, percent: Float, fraction: CGFloat, color: Color) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                .foregroundColor(.gray)
                .frame(width: 20, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.10))
                    if fraction > 0.004 {
                        Capsule()
                            .fill(color)
                            .frame(width: max(2, geo.size.width * fraction))
                    }
                }
            }
            .frame(height: 3.5)

            Text(percent < 10.0 ? String(format: "%.1f%%", percent) : String(format: "%.0f%%", percent))
                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                .foregroundColor(color)
                .frame(width: 30, alignment: .trailing)
        }
    }

    private func barColor(for normalized: Float) -> Color {
        if normalized >= 0.80 { return .red }
        if normalized >= 0.50 { return amber }
        return .green
    }
}