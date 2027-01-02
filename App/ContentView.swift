import SwiftUI

// MARK: - Header Geometry Preference Keys (Exact Browser Centering Without Right-Cluster Overlap)

private struct HeaderWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct HeaderRightClusterWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

// MARK: - Standalone App Shell (Hosts Standalone Header Bar + Shared InstrumentView)

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var audio: AudioEngine
    @State private var showSaveKitSheet = false
    @State private var showSoundBrowser = false
    @State private var showWrenchSettings = false
    @State private var browserTab: BrowserLibraryTab = .oneShots

    // Blink-fade header alignment state (centered over browser toolbar when browsing, default center on Edit)
    @State private var modeTabsAlignedToBrowser = false
    @State private var modeTabsOpacity: Double = 1.0
    @State private var modeTabsTransitionTask: Task<Void, Never>? = nil
    @State private var headerContentWidth: CGFloat = 0
    @State private var rightClusterWidth: CGFloat = 0

    // Temporary test-reference performance bar (flip to false or remove for final release)
    private let showDebugPerfBar = true

    private let panelDark = Color(red: 0.09, green: 0.10, blue: 0.12)
    private let cardDark = Color(red: 0.13, green: 0.14, blue: 0.16)
    private let borderDark = Color(red: 0.22, green: 0.23, blue: 0.26)
    private let amber = Color(red: 0.96, green: 0.65, blue: 0.20)

    /// Exact offset from full-bar center to the center of the browser toolbar (`(174pt sidebar + 10pt spacing) / 2 = 92pt`),
    /// clamped only on narrow screens so the mode tabs never touch the right Undo/meter cluster.
    private var browserAlignedTabsOffsetX: CGFloat {
        guard modeTabsAlignedToBrowser else { return 0 }
        let idealOffset: CGFloat = 92.0
        guard headerContentWidth > 0, rightClusterWidth > 0 else { return idealOffset }
        let tabsHalfWidth: CGFloat = 143.0 // (92 * 3 + 4 + 6) / 2
        let minClearance: CGFloat = 10.0
        let maxSafeOffset = max(0, headerContentWidth * 0.5 - rightClusterWidth - tabsHalfWidth - minClearance)
        return min(idealOffset, maxSafeOffset)
    }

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

            DrumbaBootOverlay()
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSaveKitSheet) {
            SaveKitWithTagsSheet(audio: audio, amber: amber)
        }
        .onChange(of: showSoundBrowser) { _, isOpen in
            blinkRepositionModeTabs(alignToBrowser: isOpen)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .inactive || newPhase == .background {
                audio.saveSessionNow()
            }
        }
        .onDisappear {
            modeTabsTransitionTask?.cancel()
        }
    }

    private func blinkRepositionModeTabs(alignToBrowser: Bool) {
        modeTabsTransitionTask?.cancel()
        modeTabsTransitionTask = Task { @MainActor in
            withAnimation(.easeOut(duration: 0.09)) {
                modeTabsOpacity = 0.0
            }
            try? await Task.sleep(nanoseconds: 95_000_000)
            guard !Task.isCancelled else { return }

            // Snap position instantaneously while invisible so it blinks cleanly instead of sliding
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                modeTabsAlignedToBrowser = alignToBrowser
            }

            withAnimation(.easeIn(duration: 0.11)) {
                modeTabsOpacity = 1.0
            }
        }
    }

    // MARK: - Standalone Top Header Bar (Dead-Center on Edit | Browser-Centered Over RANDOM...TAGS When Browsing)

    private var topHeaderBar: some View {
        ZStack {
            HStack(spacing: 10) {
                // Left Cluster: Read-Only Kit Name Reader + SAVE / LOAD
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
                }

                Spacer(minLength: 8)

                // Right Cluster: Undo / Redo right beside DSP/CPU/GPU pill bar + MIDI + Help + Wrench
                HStack(spacing: 6) {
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
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: HeaderRightClusterWidthKey.self, value: geo.size.width)
                    }
                )
            }

            // Mode Tabs: Dead-center on Edit page, aligned dead-center over RANDOM...TAGS while browsing
            HStack(spacing: 2) {
                headerTab("Edit", isActive: true)
                headerTab("Sequencer", isActive: false)
                headerTab("Mixer", isActive: false)
            }
            .padding(3)
            .background(cardDark)
            .cornerRadius(8)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(borderDark, lineWidth: 1))
            .offset(x: browserAlignedTabsOffsetX)
            .opacity(modeTabsOpacity)
        }
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: HeaderWidthKey.self, value: geo.size.width)
            }
        )
        .onPreferenceChange(HeaderWidthKey.self) { width in
            headerContentWidth = width
        }
        .onPreferenceChange(HeaderRightClusterWidthKey.self) { width in
            rightClusterWidth = width
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(panelDark)
    }

    private func headerTab(_ title: String, isActive: Bool) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(isActive ? .black : .gray)
            .lineLimit(1)
            .frame(width: 92, height: 28)
            .background(isActive ? amber : Color.clear)
            .cornerRadius(6)
    }
}

// MARK: - Save Drum Kit With Custom Tags Sheet (Shared by Top Header & Sound Browser)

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
                            Text("Add tags above to filter this kit inside the Drum Kits browser.")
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

// MARK: - Boot Overlay (Red Diagnostic Cascade + Bottom-Up Particle Fizzle -> 0.30s Fade-Out)

struct DrumbaBootOverlay: View {
    @State private var startDate: Date?
    @State private var isFadingOut = false
    @State private var isDismissed = false

    private let revealDuration: Double = 0.48
    private let holdDuration: Double = 0.38
    private let fadeDuration: Double = 0.30
    private let particles: [FizzleParticle] = FizzleParticle.generate(count: 95)

    private static let terminalLines: [String] = [
        "ALLOC_SPSC_RING [256] ... OK",
        "INIT_16CH_BUS [MAIN/A/B/C]",
        "MOUNT_4X4_LAYERS .. LOCKED",
        "SOFT_CLIP_KNEE +/-0.95 DB",
        "RBJ_EQ_COEFFS ... SYNCED",
        "GATE_FADE_3MS ... ARMED",
        "LOOP_GUARD_64F .. VERIFIED",
        "CADISPLAYLINK 60HZ ACTIVE",
        "VDSP_FFT_1024 ... READY",
        "KIT_SCHEMA_V7 ... LOADED",
        "ZERO_ALLOC_RT ... PASS",
        "ENGINE_EPOCH_0x01 ... OK"
    ]

    var body: some View {
        if !isDismissed {
            TimelineView(.animation(paused: isDismissed)) { timeline in
                let elapsed = startDate.map { max(0, timeline.date.timeIntervalSince($0)) } ?? 0
                let activeWindow = revealDuration + holdDuration
                let streamProgress = min(1.0, elapsed / activeWindow)
                let revealT = min(1.0, elapsed / revealDuration)

                ZStack {
                    Color.black.ignoresSafeArea()

                    // 1. Tiny red terminal diagnostics cascading downward behind the wordmark
                    terminalCascadeLayer(progress: streamProgress, elapsed: elapsed)
                        .allowsHitTesting(false)

                    // Soft dark core behind DRUMBA so the white wordmark stays crisp
                    RadialGradient(
                        colors: [
                            Color.black.opacity(0.78),
                            Color.black.opacity(0.32),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 24,
                        endRadius: 225
                    )
                    .frame(width: 480, height: 180)
                    .allowsHitTesting(false)

                    // 2. Bottom-up wordmark reveal + rising particle fizzle
                    ZStack {
                        logoWordmark(glowOpacity: revealT * 0.75)
                            .mask(bottomUpMask(progress: revealT))
                            .blur(radius: (1.0 - revealT) * 3.5)

                        Canvas { context, size in
                            for p in particles {
                                let birth = p.yBirth * revealDuration * 0.80
                                let age = elapsed - birth
                                guard age > 0, age < p.life else { continue }

                                let norm = age / p.life
                                let alpha = sin(norm * .pi) * (1.0 - norm * 0.35)
                                let x = p.xFrac * size.width
                                    + p.driftX * age
                                    + sin(age * 36.0 + p.phase) * 2.2
                                let y = (1.0 - p.yBirth) * size.height - p.speedY * age
                                let s = p.size * (1.0 - norm * 0.45)

                                let rect = CGRect(x: x - s / 2, y: y - s / 2, width: s, height: s)
                                let color: Color = p.isCyan
                                    ? Color.cyan.opacity(alpha)
                                    : Color.white.opacity(alpha)

                                context.fill(Path(rect), with: .color(color))
                            }
                        }
                        .frame(width: 340, height: 90)
                        .allowsHitTesting(false)
                    }
                }
            }
            .opacity(isFadingOut ? 0.0 : 1.0)
            .allowsHitTesting(!isFadingOut)
            .onTapGesture {
                dismissNow()
            }
            .task {
                startDate = Date()
                let totalWaitMs = Int((revealDuration + holdDuration) * 1000)
                try? await Task.sleep(for: .milliseconds(totalWaitMs))
                dismissNow()
            }
        }
    }

    private func terminalCascadeLayer(progress: Double, elapsed: Double) -> some View {
        let count = Self.terminalLines.count
        let eased = 1.0 - pow(1.0 - progress, 2.2)
        let settleFade = progress > 0.82 ? max(0.0, (1.0 - progress) / 0.18) : 1.0

        return Canvas { context, size in
            let colWidths: [CGFloat] = [0.08, 0.36, 0.66]
            let rowHeight: CGFloat = 13.0
            let totalTravel = size.height * 0.72

            for (colIdx, xFrac) in colWidths.enumerated() {
                let colLag = CGFloat(colIdx) * 0.08
                let localT = max(0.0, min(1.0, (eased - colLag) / max(0.001, 1.0 - colLag)))
                let baseY = -totalTravel * (1.0 - localT) + size.height * 0.12

                for row in 0..<count {
                    let lineIndex = (row + colIdx * 5) % count
                    let jitter = sin(elapsed * 48.0 + Double(row * 17 + colIdx * 31)) * 0.6
                    let y = baseY + CGFloat(row) * rowHeight + CGFloat(jitter)
                    guard y > -16, y < size.height + 16 else { continue }

                    let edgeFade = min(
                        1.0,
                        max(0.0, (y + 12.0) / 70.0),
                        max(0.0, (size.height - y + 12.0) / 80.0)
                    )
                    let alpha = (0.28 + 0.12 * Double((row + colIdx) % 2)) * edgeFade * (0.35 + 0.65 * settleFade)

                    let text = Text(Self.terminalLines[lineIndex])
                        .font(.system(size: 7.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(Color(red: 1.0, green: 0.16, blue: 0.18).opacity(alpha))

                    context.draw(
                        context.resolve(text),
                        at: CGPoint(x: size.width * xFrac, y: y),
                        anchor: .topLeading
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func logoWordmark(glowOpacity: Double) -> some View {
        HStack(alignment: .top, spacing: 2) {
            Text("DRUMBA")
                .font(.system(size: 46, weight: .bold))
                .tracking(10)
                .foregroundStyle(.white)
                .shadow(color: Color.cyan.opacity(glowOpacity), radius: 14)

            Text("™")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .offset(y: 4)
        }
    }

    private func bottomUpMask(progress: Double) -> some View {
        let edge = 1.15 - progress * 1.30
        let topStop = max(0.0, min(1.0, edge - 0.12))
        let botStop = max(topStop, min(1.0, edge + 0.12))

        return LinearGradient(
            stops: [
                .init(color: .clear, location: 0.0),
                .init(color: .clear, location: topStop),
                .init(color: .white, location: botStop),
                .init(color: .white, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func dismissNow() {
        guard !isFadingOut else { return }
        withAnimation(.easeOut(duration: fadeDuration)) {
            isFadingOut = true
        }
        Task {
            try? await Task.sleep(for: .milliseconds(Int((fadeDuration + 0.02) * 1000)))
            isDismissed = true
        }
    }
}

private struct FizzleParticle {
    let xFrac: Double
    let yBirth: Double
    let life: Double
    let speedY: Double
    let driftX: Double
    let size: Double
    let phase: Double
    let isCyan: Bool

    static func generate(count: Int) -> [FizzleParticle] {
        var state: UInt64 = 0xD20B_A001
        func nextUnit() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double((state >> 33) & 0x7FFF_FFFF) / Double(0x7FFF_FFFF)
        }

        return (0..<count).map { _ in
            FizzleParticle(
                xFrac: 0.06 + nextUnit() * 0.88,
                yBirth: 0.05 + nextUnit() * 0.90,
                life: 0.22 + nextUnit() * 0.22,
                speedY: 22.0 + nextUnit() * 38.0,
                driftX: (nextUnit() - 0.5) * 24.0,
                size: 1.8 + nextUnit() * 2.6,
                phase: nextUnit() * .pi * 2.0,
                isCyan: nextUnit() < 0.45
            )
        }
    }
}