import SwiftUI

// MARK: - Standalone App Shell (Hosts Standalone Header Bar + Shared InstrumentView)

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var audio: AudioEngine
    @State private var showSaveKitSheet = false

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
                Rectangle().fill(Color.black.opacity(0.8)).frame(height: 1)

                InstrumentView(audio: audio, showSaveKitSheet: $showSaveKitSheet)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .inactive || newPhase == .background {
                audio.saveSessionNow()
            }
        }
    }

    // MARK: - Standalone Top Header Bar

    private var topHeaderBar: some View {
        HStack(spacing: 12) {
            Button(action: {
                audio.togglePlayback()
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
}

// MARK: - Temporary DSP / CPU Performance Monitor (Test Reference Only)

private struct PerformanceMonitorBar: View {
    @ObservedObject var meters: MeterStore
    let amber: Color

    var body: some View {
        let dspPct = max(0.0, meters.dspLoad * 100.0)
        let cpuPct = max(0.0, meters.cpuUsage * 100.0)

        VStack(spacing: 3) {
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
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(width: 130, height: 30)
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
                .font(.system(size: 8, weight: .bold, design: .monospaced))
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
            .frame(height: 4)

            Text(percent < 10.0 ? String(format: "%.1f%%", percent) : String(format: "%.0f%%", percent))
                .font(.system(size: 8, weight: .bold, design: .monospaced))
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