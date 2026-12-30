import SwiftUI
import UIKit
import simd
import Darwin

// MARK: - Hardware-Tier Performance Guardrail (Scales Visual Quality Safely Without Hard-Locking PIXEL)

enum DrumbaGraphicsTier: Int, Comparable, Sendable {
    case tier0Legacy = 0   // A10 / 2–3 GB floor (e.g., iPad 6th/7th gen, Air 2, mini 4)
    case tier1Mid = 1      // A12–A14 / 3–4 GB (e.g., iPad mini 5/6, Air 3/4, iPad 8th–10th)
    case tier2Modern = 2   // M-series / A17 Pro / 6 GB+ (full dialed-in baseline)

    static func < (lhs: DrumbaGraphicsTier, rhs: DrumbaGraphicsTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var badgeLabel: String {
        switch self {
        case .tier0Legacy: return "TIER 0 · SAFE"
        case .tier1Mid:    return "TIER 1 · BALANCED"
        case .tier2Modern: return "TIER 2 · FULL"
        }
    }
}

struct DrumbaQualityProfile: Equatable, Sendable {
    let tier: DrumbaGraphicsTier
    let targetFPS: Int
    let bhSoftScale: Float        // Offscreen Black Hole render scale (0.40 ... 0.73)
    let bloomStrength: Float      // 0.0 skips extra bloom tap work on legacy tier
    let nebulaPlanesPerSide: Int  // Caps overdraw per E/W wing
    let nebulaOctaves: Float      // 2.0 on legacy/warm, 3.0 on modern
    let nebulaOpacityScale: Double
}

enum DrumbaDeviceTierDetector {
    /// Hardware machine identifier (e.g., "iPad7,5", "iPad13,4")
    static let machineIdentifier: String = {
        var sysinfo = utsname()
        uname(&sysinfo)
        let mirror = Mirror(reflecting: sysinfo.machine)
        let chars = mirror.children.compactMap { elem -> Character? in
            guard let v = elem.value as? Int8, v != 0 else { return nil }
            return Character(UnicodeScalar(UInt8(v)))
        }
        return String(chars)
    }()

    /// Static base tier from generation lookup table + RAM floor
    static let baseTier: DrumbaGraphicsTier = {
        let id = machineIdentifier
        let memGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0

        // Tier 0: Legacy 2–3 GB / A8X–A10X generation iPads (incl. iPad 6th Gen iPad7,5 / iPad7,6)
        let tier0Models: Set<String> = [
            "iPad5,1", "iPad5,2", // iPad mini 4
            "iPad5,3", "iPad5,4", // iPad Air 2
            "iPad6,3", "iPad6,4", // iPad Pro 9.7"
            "iPad6,7", "iPad6,8", // iPad Pro 12.9" (1st gen)
            "iPad6,11", "iPad6,12", // iPad 5th gen
            "iPad7,5", "iPad7,6",   // iPad 6th gen (A10 / 2 GB)
            "iPad7,11", "iPad7,12"  // iPad 7th gen (A10 / 3 GB)
        ]
        if tier0Models.contains(id) || memGB < 3.2 {
            return .tier0Legacy
        }

        // Tier 1: Older A12–A15 / 3–4 GB iPads
        let tier1Models: Set<String> = [
            "iPad7,1", "iPad7,2", "iPad7,3", "iPad7,4",     // iPad Pro 2017
            "iPad8,1", "iPad8,2", "iPad8,3", "iPad8,4",     // iPad Pro 11" 2018
            "iPad8,5", "iPad8,6", "iPad8,7", "iPad8,8",     // iPad Pro 12.9" 2018
            "iPad8,9", "iPad8,10", "iPad8,11", "iPad8,12",  // iPad Pro 2020
            "iPad11,1", "iPad11,2", // iPad mini 5
            "iPad11,3", "iPad11,4", // iPad Air 3
            "iPad11,6", "iPad11,7", // iPad 8th gen
            "iPad12,1", "iPad12,2", // iPad 9th gen
            "iPad13,1", "iPad13,2", // iPad Air 4
            "iPad13,18", "iPad13,19", // iPad 10th gen
            "iPad14,1", "iPad14,2"  // iPad mini 6
        ]
        if tier1Models.contains(id) || memGB < 5.5 {
            return .tier1Mid
        }

        // Tier 2: M-series iPad Pro / Air, iPad mini A17 Pro, and future 6 GB+ hardware
        return .tier2Modern
    }()

    /// Live effective tier: steps down automatically under serious/critical thermal load
    static func effectiveProfile(requestedEco24Fps: Bool, requestedPlanesPerSide: Int) -> DrumbaQualityProfile {
        let thermal = ProcessInfo.processInfo.thermalState
        var tier = baseTier
        if thermal == .serious || thermal == .critical {
            tier = DrumbaGraphicsTier(rawValue: max(0, tier.rawValue - 1)) ?? .tier0Legacy
        }

        switch tier {
        case .tier0Legacy:
            return DrumbaQualityProfile(
                tier: .tier0Legacy,
                targetFPS: 24,
                bhSoftScale: 0.40,
                bloomStrength: 0.0,
                nebulaPlanesPerSide: min(requestedPlanesPerSide, 4),
                nebulaOctaves: 2.0,
                nebulaOpacityScale: 0.72
            )
        case .tier1Mid:
            return DrumbaQualityProfile(
                tier: .tier1Mid,
                targetFPS: 24,
                bhSoftScale: 0.56,
                bloomStrength: 0.52,
                nebulaPlanesPerSide: min(requestedPlanesPerSide, 6),
                nebulaOctaves: 2.0,
                nebulaOpacityScale: 0.88
            )
        case .tier2Modern:
            return DrumbaQualityProfile(
                tier: .tier2Modern,
                targetFPS: requestedEco24Fps ? 24 : 60,
                bhSoftScale: UniverseBlackHoleBaseline.bhSoftScale,
                bloomStrength: UniverseBlackHoleBaseline.opticalBloom,
                nebulaPlanesPerSide: min(requestedPlanesPerSide, UniverseNebulaGeometry.maxPlanesPerSide),
                nebulaOctaves: (thermal == .fair) ? 2.0 : 3.0,
                nebulaOpacityScale: 1.0
            )
        }
    }
}

// MARK: - Hardcoded UNIVERSE Gargantua & Gravitational Stretch Baseline (Locked From Final Screenshots)

enum UniverseBlackHoleBaseline {
    // Interstellar Black Hole Shader
    static let scaleSize: Float        = 1.15
    static let heightTopPeek: Double   = 1.35
    static let depthZ: Double          = -2.40
    static let diskTilt3D: Float       = 0.15
    static let plasmaIntensity: Float  = 1.20
    static let bhSoftScale: Float      = 0.73
    static let opticalBloom: Float     = 0.85
    static let gasBreakupMist: Float   = 0.72

    // Depth-Weighted Gravitational Stretch (Stars Only — Never Bends Nebulae)
    static let oppositeSidePull: Double = 0.80
    static let depthFalloff: Double     = 1.15
    static let horizonLensBend: Double  = 0.62
    static let starStreakStretch: Float = 0.00
}

// MARK: - Far-Background East & West Flanking Nebula Model (No Center Overlap Behind Black Hole)

enum UniverseNebulaSide: String, CaseIterable, Codable, Identifiable, Sendable {
    case west = "west" // Left flank
    case east = "east" // Right flank

    var id: String { rawValue }

    var label: String {
        switch self {
        case .west: return "WEST (L)"
        case .east: return "EAST (R)"
        }
    }

    /// Horizontal sign (-1 = West/Left, +1 = East/Right)
    var xSign: Double {
        switch self {
        case .west: return -1.0
        case .east: return  1.0
        }
    }

    var tintBase: Float {
        switch self {
        case .west: return 0.22 // Deep slate-sapphire / teal mist
        case .east: return 0.76 // Subtle muted amber / dusk rose mist
        }
    }

    var seed: UInt32 {
        switch self {
        case .west: return 104729
        case .east: return 224737
        }
    }
}

struct UniverseNebulaSnapshot: Codable, Equatable, Sendable {
    var showWest: Bool = true
    var showEast: Bool = true
    var opacity: Double = 0.34        // Restrained far-background presence
    var cloudScale: Double = 0.86     // Sized down slightly so black hole stays hero
    var dustCut: Double = 0.86
    var planesPerSide: Int = 6
    var use24FpsEco: Bool = true      // 24 FPS baseline

    static func defaultValue() -> UniverseNebulaSnapshot {
        UniverseNebulaSnapshot()
    }

    func isVisible(_ side: UniverseNebulaSide) -> Bool {
        switch side {
        case .west: return showWest
        case .east: return showEast
        }
    }
}

@MainActor
final class UniverseNebulaSettings: ObservableObject {
    static let shared = UniverseNebulaSettings()

    private static let storageKey = "drumba.universe.nebula.ew_bg.v2"

    @Published var snapshot: UniverseNebulaSnapshot {
        didSet { persist() }
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode(UniverseNebulaSnapshot.self, from: data) {
            self.snapshot = decoded
        } else {
            self.snapshot = UniverseNebulaSnapshot.defaultValue()
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    func resetAll() {
        snapshot = UniverseNebulaSnapshot.defaultValue()
    }
}

// MARK: - Deterministic Far-Background East & West Nebula Geometry (Way Behind Black Hole, Clear Center)

struct NebulaWingSlot {
    let centerX: Double    // Guaranteed |x| >= 1.55 so center behind Black Hole stays clean
    let centerY: Double
    let centerZ: Double    // Way in the back (-3.45 ... -4.35, well behind BH at -2.40)
    let width: Double
    let height: Double
    let rollZ: Double      // Subtle 2D in-plane rotation only (no 3D tilt/bending needed)
    let seedOffset: Float
    let uvAngle: Float
    let tintMix: Float
    let alphaWeight: Float
}

enum UniverseNebulaGeometry {
    static let maxPlanesPerSide = 10

    /// Pre-generated deterministic far-background East & West cloud banks (zero per-frame allocations)
    static let slotsBySide: [UniverseNebulaSide: [NebulaWingSlot]] = {
        var result: [UniverseNebulaSide: [NebulaWingSlot]] = [:]
        for (sideIdx, side) in UniverseNebulaSide.allCases.enumerated() {
            var state: UInt32 = side.seed
            @inline(__always)
            func nextUnit() -> Double {
                state = state &+ 0x6d2b79f5
                var t = state
                t = (t ^ (t >> 15)) &* (t | 1)
                t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
                return Double(t ^ (t >> 14)) / 4294967296.0
            }

            var slots: [NebulaWingSlot] = []
            slots.reserveCapacity(maxPlanesPerSide)
            for i in 0..<maxPlanesPerSide {
                let frac = Double(i) / Double(max(1, maxPlanesPerSide - 1))
                let isHazeSheet = (i % 3 == 0)

                // Keep well outside center black hole silhouette (|x| from 1.65 out to 3.65)
                let distOut = 1.68 + frac * 1.65 + (nextUnit() - 0.5) * 0.42
                let cx = side.xSign * distOut

                // Gentle vertical distribution spanning upper-mid sky & flanks
                let cy = -0.65 + nextUnit() * 2.15

                // Deep background layer: way behind the Black Hole (z = -2.40)
                let cz = -3.45 - nextUnit() * 0.90

                let w = isHazeSheet ? (1.35 + nextUnit() * 0.55) : (0.95 + nextUnit() * 0.45)
                let h = isHazeSheet ? (1.15 + nextUnit() * 0.45) : (0.82 + nextUnit() * 0.38)
                let tint = min(max(side.tintBase + Float((nextUnit() - 0.5) * 0.24), 0.0), 1.0)

                slots.append(NebulaWingSlot(
                    centerX: cx,
                    centerY: cy,
                    centerZ: cz,
                    width: w,
                    height: h,
                    rollZ: (nextUnit() - 0.5) * 2.4,
                    seedOffset: Float(nextUnit() * 85.0 + Double(sideIdx) * 31.0),
                    uvAngle: Float(nextUnit() * Double.pi * 2.0),
                    tintMix: tint,
                    alphaWeight: isHazeSheet ? 0.64 : 0.92
                ))
            }
            result[side] = slots
        }
        return result
    }()
}

// MARK: - Thumb-Only Slider (ScrollView-Safe: Only Moves When Grabbing the Circular Knob)

struct DrumbaThumbOnlySlider: View {
    let value: Double
    let range: ClosedRange<Double>
    let accentColor: Color
    let onChange: (Double) -> Void
    let onDoubleTapReset: () -> Void

    @State private var isDraggingThumb: Bool = false
    @State private var dragStartValue: Double = 0.0

    private var norm: Double {
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        return min(max((value - range.lowerBound) / span, 0.0), 1.0)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1.0)
            let h = geo.size.height
            let knobRadius: CGFloat = 9.0
            let usableW = max(w - knobRadius * 2.0, 1.0)
            let knobX = knobRadius + CGFloat(norm) * usableW

            ZStack(alignment: .leading) {
                // Passive track (NO drag gesture here so ScrollView scrolls smoothly!)
                Capsule()
                    .fill(Color.white.opacity(0.14))
                    .frame(height: 4)
                    .allowsHitTesting(false)

                Capsule()
                    .fill(accentColor.opacity(isDraggingThumb ? 1.0 : 0.85))
                    .frame(width: max(4, knobX), height: 4)
                    .allowsHitTesting(false)

                // Interactive circular thumb ONLY
                ZStack {
                    // Comfortable touch target centered strictly on the knob
                    Circle()
                        .fill(Color.clear)
                        .frame(width: 34, height: 34)

                    Circle()
                        .fill(isDraggingThumb ? Color.white : accentColor)
                        .frame(width: knobRadius * 2.0, height: knobRadius * 2.0)
                        .overlay(
                            Circle()
                                .stroke(isDraggingThumb ? accentColor : Color.black.opacity(0.75), lineWidth: 2.0)
                        )
                        .shadow(color: accentColor.opacity(isDraggingThumb ? 0.65 : 0.25), radius: isDraggingThumb ? 6 : 2)
                }
                .contentShape(Circle())
                .position(x: knobX, y: h * 0.5)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("drumbaThumbTrack"))
                        .onChanged { drag in
                            if !isDraggingThumb {
                                isDraggingThumb = true
                                dragStartValue = value
                            }
                            let span = range.upperBound - range.lowerBound
                            let deltaNorm = Double(drag.translation.width) / Double(usableW)
                            let next = min(max(dragStartValue + deltaNorm * span, range.lowerBound), range.upperBound)
                            onChange(next)
                        }
                        .onEnded { _ in
                            isDraggingThumb = false
                        }
                )
                .onTapGesture(count: 2) {
                    onDoubleTapReset()
                }
            }
            .coordinateSpace(name: "drumbaThumbTrack")
        }
        .frame(height: 30)
    }
}

// MARK: - Wrench Settings Popover UI (Clean E/W Background Nebula Controls + Device Tier Badge)

struct UniverseNebulaControlsView: View {
    @ObservedObject var settings = UniverseNebulaSettings.shared
    var onResetInitKit: (() -> Void)? = nil

    private var theme: DrumbaThemePalette { DrumbaTheme.current }
    private var amber: Color { theme.layerAccent }
    private var cyan: Color { theme.allAccent }

    private var liveProfile: DrumbaQualityProfile {
        DrumbaDeviceTierDetector.effectiveProfile(
            requestedEco24Fps: settings.snapshot.use24FpsEco,
            requestedPlanesPerSide: settings.snapshot.planesPerSide
        )
    }

    var body: some View {
        let profile = liveProfile

        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 12) {
                // Header + Hardware Tier Status
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("UNIVERSE BACKDROP")
                            .font(.system(size: 12, weight: .heavy, design: .monospaced))
                            .foregroundColor(.white)
                        Text("Far E/W Nebulae · Drag knob to adjust")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundColor(.gray)
                    }
                    Spacer()
                    Button("Reset") {
                        settings.resetAll()
                    }
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(amber)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(theme.cardFill)
                    .cornerRadius(6)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(amber.opacity(0.45), lineWidth: 1))
                    .buttonStyle(.plain)
                }

                // Device Tier Performance Guardrail Pill
                HStack(spacing: 6) {
                    Circle()
                        .fill(profile.tier == .tier2Modern ? Color(red: 0.22, green: 0.92, blue: 0.62) : amber)
                        .frame(width: 6, height: 6)
                    Text(profile.tier.badgeLabel)
                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(.white.opacity(0.9))
                    Spacer()
                    Text("\(profile.targetFPS) FPS · BH \(String(format: "%.2f", profile.bhSoftScale))")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.gray)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(theme.wellFill)
                .cornerRadius(7)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(theme.panelBorder, lineWidth: 1))

                Divider().background(theme.panelBorder)

                // East / West Flanking Cloud Toggles
                VStack(alignment: .leading, spacing: 6) {
                    Text("FAR BACKGROUND WINGS")
                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(.gray)

                    HStack(spacing: 8) {
                        wingToggleButton(
                            title: "WEST (L)",
                            isOn: settings.snapshot.showWest,
                            accent: cyan
                        ) {
                            settings.snapshot.showWest.toggle()
                        }

                        wingToggleButton(
                            title: "EAST (R)",
                            isOn: settings.snapshot.showEast,
                            accent: amber
                        ) {
                            settings.snapshot.showEast.toggle()
                        }
                    }
                }

                // Thumb-Only Sliders (Scroll-Safe)
                VStack(alignment: .leading, spacing: 10) {
                    nebulaSlider(
                        title: "BACKGROUND ALPHA",
                        valueText: String(format: "%.2f", settings.snapshot.opacity),
                        value: settings.snapshot.opacity,
                        range: 0.05...0.75,
                        accent: amber,
                        onChange: { settings.snapshot.opacity = $0 },
                        onReset: { settings.snapshot.opacity = 0.34 }
                    )

                    nebulaSlider(
                        title: "CLOUD SIZE",
                        valueText: String(format: "%.2f", settings.snapshot.cloudScale),
                        value: settings.snapshot.cloudScale,
                        range: 0.45...1.35,
                        accent: amber,
                        onChange: { settings.snapshot.cloudScale = $0 },
                        onReset: { settings.snapshot.cloudScale = 0.86 }
                    )

                    nebulaSlider(
                        title: "DUST CUT",
                        valueText: String(format: "%.2f", settings.snapshot.dustCut),
                        value: settings.snapshot.dustCut,
                        range: 0.30...0.95,
                        accent: amber,
                        onChange: { settings.snapshot.dustCut = $0 },
                        onReset: { settings.snapshot.dustCut = 0.86 }
                    )

                    nebulaSlider(
                        title: "LAYERS / SIDE",
                        valueText: "\(settings.snapshot.planesPerSide)",
                        value: Double(settings.snapshot.planesPerSide),
                        range: 2.0...Double(UniverseNebulaGeometry.maxPlanesPerSide),
                        accent: cyan,
                        onChange: { settings.snapshot.planesPerSide = max(2, min(UniverseNebulaGeometry.maxPlanesPerSide, Int(round($0)))) },
                        onReset: { settings.snapshot.planesPerSide = 6 }
                    )
                }
                .padding(10)
                .background(theme.wellFill)
                .cornerRadius(9)
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(theme.panelBorder, lineWidth: 1))

                // Frame Pacing Toggle (24 FPS Baseline Default)
                Button {
                    settings.snapshot.use24FpsEco.toggle()
                } label: {
                    let is24 = (profile.targetFPS == 24)
                    Text(settings.snapshot.use24FpsEco ? "UNIVERSE FPS: 24 (BASELINE)" : (is24 ? "UNIVERSE FPS: 24 (TIER CAP)" : "UNIVERSE FPS: 60"))
                        .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(settings.snapshot.use24FpsEco ? .black : .white.opacity(0.88))
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background(settings.snapshot.use24FpsEco ? amber : theme.cardFill)
                        .cornerRadius(7)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(settings.snapshot.use24FpsEco ? amber : theme.panelBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)

                if let onResetInitKit {
                    Divider().background(theme.panelBorder)

                    Button(role: .destructive, action: onResetInitKit) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 11, weight: .bold))
                            Text("Reset to Init Kit")
                                .font(.system(size: 11.5, weight: .bold))
                        }
                        .foregroundColor(Color(red: 0.96, green: 0.42, blue: 0.42))
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background(Color(red: 0.22, green: 0.10, blue: 0.11))
                        .cornerRadius(7)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(Color.red.opacity(0.45), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(14)
        }
        .background(theme.panelFill)
    }

    private func wingToggleButton(title: String, isOn: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("\(title): \(isOn ? "ON" : "OFF")")
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundColor(isOn ? .black : .white.opacity(0.72))
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(isOn ? accent : theme.wellFill)
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isOn ? accent : theme.panelBorder, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func nebulaSlider(
        title: String,
        valueText: String,
        value: Double,
        range: ClosedRange<Double>,
        accent: Color,
        onChange: @escaping (Double) -> Void,
        onReset: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(.white.opacity(0.84))
                Spacer()
                Button(action: onReset) {
                    Text(valueText)
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundColor(accent)
                }
                .buttonStyle(.plain)
            }

            DrumbaThumbOnlySlider(
                value: value,
                range: range,
                accentColor: accent,
                onChange: onChange,
                onDoubleTapReset: onReset
            )
        }
    }
}