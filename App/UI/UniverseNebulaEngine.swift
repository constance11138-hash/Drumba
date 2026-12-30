import SwiftUI
import simd

// MARK: - UNIVERSE 4-Line Cross-Hatch Compass Definitions

enum UniverseNebulaLineID: String, CaseIterable, Codable, Identifiable, Sendable {
    case ns = "ns"
    case ew = "ew"
    case senw = "senw"
    case nesw = "nesw"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ns:   return "N–S"
        case .ew:   return "E–W"
        case .senw: return "SE–NW"
        case .nesw: return "NE–SW"
        }
    }

    /// Hardcoded compass axis (+dir = Back end, -dir = Front end)
    var dir: SIMD2<Double> {
        let invSqrt2 = 0.7071067811865475
        switch self {
        case .ns:   return SIMD2<Double>(0.0, 1.0)
        case .ew:   return SIMD2<Double>(1.0, 0.0)
        case .senw: return SIMD2<Double>(-invSqrt2, invSqrt2)
        case .nesw: return SIMD2<Double>(invSqrt2, invSqrt2)
        }
    }

    var perp: SIMD2<Double> {
        let invSqrt2 = 0.7071067811865475
        switch self {
        case .ns:   return SIMD2<Double>(-1.0, 0.0)
        case .ew:   return SIMD2<Double>(0.0, 1.0)
        case .senw: return SIMD2<Double>(-invSqrt2, -invSqrt2)
        case .nesw: return SIMD2<Double>(-invSqrt2, invSqrt2)
        }
    }

    var backLabel: String {
        switch self {
        case .ns:   return "Back (N)"
        case .ew:   return "Back (E)"
        case .senw: return "Back (NW)"
        case .nesw: return "Back (NE)"
        }
    }

    var frontLabel: String {
        switch self {
        case .ns:   return "Front (S)"
        case .ew:   return "Front (W)"
        case .senw: return "Front (SE)"
        case .nesw: return "Front (SW)"
        }
    }

    var tintBase: Float {
        switch self {
        case .ns:   return 0.18
        case .ew:   return 0.78
        case .senw: return 0.42
        case .nesw: return 0.58
        }
    }

    var seed: UInt32 {
        switch self {
        case .ns:   return 104729
        case .ew:   return 224737
        case .senw: return 350377
        case .nesw: return 479909
        }
    }

    var zBaseOffset: Double {
        switch self {
        case .ns:   return -0.27
        case .ew:   return -0.09
        case .senw: return  0.09
        case .nesw: return  0.27
        }
    }

    var debugColor: Color {
        switch self {
        case .ns:   return Color(red: 0.35, green: 0.72, blue: 0.98)
        case .ew:   return Color(red: 0.96, green: 0.65, blue: 0.24)
        case .senw: return Color(red: 0.68, green: 0.50, blue: 0.96)
        case .nesw: return Color(red: 0.20, green: 0.88, blue: 0.78)
        }
    }
}

enum UniverseNebulaTargetScope: String, CaseIterable, Identifiable, Sendable {
    case all = "ALL"
    case ns = "N–S"
    case ew = "E–W"
    case senw = "SE–NW"
    case nesw = "NE–SW"

    var id: String { rawValue }

    var lineIDs: [UniverseNebulaLineID] {
        switch self {
        case .all:  return UniverseNebulaLineID.allCases
        case .ns:   return [.ns]
        case .ew:   return [.ew]
        case .senw: return [.senw]
        case .nesw: return [.nesw]
        }
    }
}

// MARK: - Persistent Nebula Configuration Model

struct UniverseNebulaLineConfig: Codable, Equatable, Sendable {
    var visible: Bool = true
    var bend: Double = 0.0        // -1.0 (Ends Back) ... +1.0 (Ends Front) in 3D Z-depth
    var seesaw: Double = 0.0      // -1.0 (Tilt Left) ... +1.0 (Tilt Right)
    var frontBack: Double = 0.0   // -1.0 (Back along +dir) ... +1.0 (Front along -dir)
    var depthVolume: Double = 2.2 // 0.0 ... 4.5 (Z-thickness breaking flat face)
    var cardTilt: Double = 0.80   // 0.0 ... 1.5 (3D plane orientation angle)
}

struct UniverseNebulaSnapshot: Codable, Equatable, Sendable {
    var lines: [UniverseNebulaLineID: UniverseNebulaLineConfig]
    var dustCut: Double = 0.92
    var spread: Double = 1.00
    var planesPerLine: Int = 10
    var opacity: Double = 0.48
    var use24FpsEco: Bool = true
    var showSpines: Bool = false

    static func defaultValue() -> UniverseNebulaSnapshot {
        var dict: [UniverseNebulaLineID: UniverseNebulaLineConfig] = [:]
        for id in UniverseNebulaLineID.allCases {
            dict[id] = UniverseNebulaLineConfig()
        }
        return UniverseNebulaSnapshot(
            lines: dict,
            dustCut: 0.92,
            spread: 1.00,
            planesPerLine: 10,
            opacity: 0.48,
            use24FpsEco: true,
            showSpines: false
        )
    }

    func config(for id: UniverseNebulaLineID) -> UniverseNebulaLineConfig {
        lines[id] ?? UniverseNebulaLineConfig()
    }
}

@MainActor
final class UniverseNebulaSettings: ObservableObject {
    static let shared = UniverseNebulaSettings()

    private static let storageKey = "drumba.universe.nebula.crosshatch.v1"

    @Published var snapshot: UniverseNebulaSnapshot {
        didSet { persist() }
    }

    @Published var selectedScope: UniverseNebulaTargetScope = .all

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

    var referenceConfig: UniverseNebulaLineConfig {
        let firstID = selectedScope.lineIDs.first ?? .ns
        return snapshot.config(for: firstID)
    }

    var isSelectedScopeVisible: Bool {
        selectedScope.lineIDs.contains { snapshot.config(for: $0).visible }
    }

    func toggleSelectedScopeVisible() {
        let next = !isSelectedScopeVisible
        for id in selectedScope.lineIDs {
            var cfg = snapshot.config(for: id)
            cfg.visible = next
            snapshot.lines[id] = cfg
        }
    }

    func updateScope(_ mutate: (inout UniverseNebulaLineConfig) -> Void) {
        for id in selectedScope.lineIDs {
            var cfg = snapshot.config(for: id)
            mutate(&cfg)
            snapshot.lines[id] = cfg
        }
    }

    func resetAll() {
        snapshot = UniverseNebulaSnapshot.defaultValue()
    }
}

// MARK: - Deterministic 3D Cross-Hatch Nebula Geometry (Calibrated to Drumba UNIVERSE Scale)

struct NebulaPlaneSlot {
    let jitterAlong: Double
    let jitterPerp: Double
    let jitterZ: Double
    let rotX: Double
    let rotY: Double
    let rotZ: Double
    let scaleX: Double
    let scaleY: Double
    let seedOffset: Float
    let uvAngle: Float
    let tintMix: Float
    let alphaWeight: Float
}

enum UniverseNebulaGeometry {
    static let maxPlanesPerLine = 20
    /// Scaled 0.20x from the WebGL sandbox (half-span 7.4 -> 1.48) to span Drumba's [-1.41, +1.41] UNIVERSE width
    static let worldScale: Double = 0.20
    static let baseHalfSpan: Double = 1.48
    static let frontBackDepth: Double = 1.24
    static let frontBackSlide: Double = 0.92

    /// Pre-generated deterministic plane slots per compass line (zero per-frame allocations)
    static let slotsByLine: [UniverseNebulaLineID: [NebulaPlaneSlot]] = {
        var result: [UniverseNebulaLineID: [NebulaPlaneSlot]] = [:]
        for (lineIdx, id) in UniverseNebulaLineID.allCases.enumerated() {
            var state: UInt32 = id.seed
            @inline(__always)
            func nextUnit() -> Double {
                state = state &+ 0x6d2b79f5
                var t = state
                t = (t ^ (t >> 15)) &* (t | 1)
                t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
                return Double(t ^ (t >> 14)) / 4294967296.0
            }

            var slots: [NebulaPlaneSlot] = []
            slots.reserveCapacity(maxPlanesPerLine)
            for i in 0..<maxPlanesPerLine {
                let layerBand = Double((i % 3) - 1) // -1, 0, +1 volumetric Z bands
                let isHazeSheet = (i % 4 == 0)
                let sx = isHazeSheet ? (4.1 + nextUnit() * 1.9) : (2.4 + nextUnit() * 1.5)
                let sy = isHazeSheet ? (3.2 + nextUnit() * 1.5) : (2.0 + nextUnit() * 1.3)
                let tint = min(max(id.tintBase + Float((nextUnit() - 0.5) * 0.30), 0.0), 1.0)

                slots.append(NebulaPlaneSlot(
                    jitterAlong: (nextUnit() - 0.5) * 0.16,
                    jitterPerp: (nextUnit() - 0.5) * 1.35 * worldScale,
                    jitterZ: (layerBand * 0.72 + (nextUnit() - 0.5) * 0.65) * worldScale,
                    rotX: (nextUnit() - 0.5) * 1.15,
                    rotY: (nextUnit() - 0.5) * 1.25,
                    rotZ: (nextUnit() - 0.5) * 2.80,
                    scaleX: sx * worldScale,
                    scaleY: sy * worldScale,
                    seedOffset: Float(nextUnit() * 90.0 + Double(lineIdx) * 23.0),
                    uvAngle: Float(nextUnit() * Double.pi * 2.0),
                    tintMix: tint,
                    alphaWeight: isHazeSheet ? 0.68 : 1.0
                ))
            }
            result[id] = slots
        }
        return result
    }()

    /// Evaluates a 3D world point along a compass nebula line at s in [-1, 1]:
    ///  1) Straight compass span across UNIVERSE width
    ///  2) 3D U-Bend: bows deeply forward/backward in Z-space like Front/Back with subtle compass drift
    ///  3) Seesaw tilt: raises one end and lowers the other (and vice versa)
    ///  4) Compass-coupled Front/Back: e.g. NE–SW slides SW when pulled Front, NE when pushed Back
    @inline(__always)
    static func evalSpinePoint(
        lineID: UniverseNebulaLineID,
        config: UniverseNebulaLineConfig,
        s: Double,
        spread: Double
    ) -> SIMD3<Double> {
        let dir = lineID.dir
        let perp = lineID.perp
        let halfSpan = baseHalfSpan * spread
        let along = s * halfSpan

        let uShape = s * s - 0.45
        let bendDepthZ = uShape * config.bend * (1.36 * spread)
        let across = uShape * config.bend * (0.23 * spread)

        var px = along * dir.x + across * perp.x - bendDepthZ * 0.24 * dir.x
        var py = along * dir.y + across * perp.y - bendDepthZ * 0.24 * dir.y
        var pz = lineID.zBaseOffset + bendDepthZ

        // Seesaw tilt
        let tiltAngle = config.seesaw * 0.72
        let cosT = cos(tiltAngle)
        let sinT = sin(tiltAngle)
        let rx = px * cosT - py * sinT
        let ry = px * sinT + py * cosT
        px = rx
        py = ry
        pz += along * config.seesaw * 0.28

        // Compass-coupled Front / Back
        px += -config.frontBack * frontBackSlide * dir.x
        py += -config.frontBack * frontBackSlide * dir.y
        pz +=  config.frontBack * frontBackDepth

        return SIMD3<Double>(px, py, pz)
    }
}

// MARK: - Wrench Settings Popover UI (Live UNIVERSE Nebula Controls)

struct UniverseNebulaControlsView: View {
    @ObservedObject var settings = UniverseNebulaSettings.shared
    var onResetInitKit: (() -> Void)? = nil

    private var theme: DrumbaThemePalette { DrumbaTheme.current }
    private var amber: Color { theme.layerAccent }
    private var cyan: Color { theme.allAccent }

    private var backAxisText: String {
        if settings.selectedScope == .all { return "Back (N/E/NW/NE)" }
        return settings.selectedScope.lineIDs.first?.backLabel ?? "Back"
    }

    private var frontAxisText: String {
        if settings.selectedScope == .all { return "Front (S/W/SE/SW)" }
        return settings.selectedScope.lineIDs.first?.frontLabel ?? "Front"
    }

    var body: some View {
        let ref = settings.referenceConfig
        let visible = settings.isSelectedScopeVisible

        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 12) {
                // Header
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("UNIVERSE NEBULA")
                            .font(.system(size: 12, weight: .heavy, design: .monospaced))
                            .foregroundColor(.white)
                        Text("4 Cross-Hatch Lines · 3D Depth")
                            .font(.system(size: 10, design: .monospaced))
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

                Divider().background(theme.panelBorder)

                // Target Line Selector Tabs + Visibility Toggle
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("TARGET LINE")
                            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(.gray)
                        Spacer()
                        Button {
                            settings.toggleSelectedScopeVisible()
                        } label: {
                            let scopeLabel = settings.selectedScope == .all ? "All" : settings.selectedScope.rawValue
                            Text("\(scopeLabel): \(visible ? "ON" : "OFF")")
                                .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                .foregroundColor(visible ? Color(red: 0.22, green: 0.92, blue: 0.62) : .gray)
                                .padding(.horizontal, 8)
                                .frame(height: 22)
                                .background(visible ? Color(red: 0.12, green: 0.28, blue: 0.20) : theme.cardFill)
                                .cornerRadius(5)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(visible ? Color(red: 0.22, green: 0.92, blue: 0.62).opacity(0.6) : theme.panelBorder, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 4) {
                        ForEach(UniverseNebulaTargetScope.allCases) { scope in
                            let isActive = (settings.selectedScope == scope)
                            Button {
                                settings.selectedScope = scope
                            } label: {
                                Text(scope.rawValue)
                                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                                    .foregroundColor(isActive ? .black : .white.opacity(0.84))
                                    .frame(maxWidth: .infinity, minHeight: 28)
                                    .background(isActive ? amber : theme.wellFill)
                                    .cornerRadius(6)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(isActive ? amber : theme.panelBorder, lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Line Geometry Sliders
                VStack(spacing: 10) {
                    nebulaSlider(
                        title: "3D U-BEND (DEPTH)",
                        valueText: String(format: "%+.2f", ref.bend),
                        value: ref.bend,
                        range: -1.0...1.0,
                        accent: amber,
                        leftHint: "Ends Back",
                        midHint: "Straight",
                        rightHint: "Ends Front",
                        onChange: { v in settings.updateScope { $0.bend = abs(v) < 0.03 ? 0.0 : v } },
                        onReset: { settings.updateScope { $0.bend = 0.0 } }
                    )

                    nebulaSlider(
                        title: "SEESAW TILT",
                        valueText: String(format: "%+.2f", ref.seesaw),
                        value: ref.seesaw,
                        range: -1.0...1.0,
                        accent: amber,
                        leftHint: "Tilt Left",
                        midHint: "Level",
                        rightHint: "Tilt Right",
                        onChange: { v in settings.updateScope { $0.seesaw = abs(v) < 0.03 ? 0.0 : v } },
                        onReset: { settings.updateScope { $0.seesaw = 0.0 } }
                    )

                    nebulaSlider(
                        title: "FRONT / BACK",
                        valueText: String(format: "%+.2f", ref.frontBack),
                        value: ref.frontBack,
                        range: -1.0...1.0,
                        accent: cyan,
                        leftHint: backAxisText,
                        midHint: "Center",
                        rightHint: frontAxisText,
                        onChange: { v in settings.updateScope { $0.frontBack = abs(v) < 0.03 ? 0.0 : v } },
                        onReset: { settings.updateScope { $0.frontBack = 0.0 } }
                    )

                    nebulaSlider(
                        title: "DEPTH VOLUME",
                        valueText: String(format: "%.2f", ref.depthVolume),
                        value: ref.depthVolume,
                        range: 0.0...4.5,
                        accent: amber,
                        leftHint: "Flat Sheet",
                        midHint: "Layered",
                        rightHint: "Deep 3D",
                        onChange: { v in settings.updateScope { $0.depthVolume = v } },
                        onReset: { settings.updateScope { $0.depthVolume = 2.2 } }
                    )

                    nebulaSlider(
                        title: "3D CARD TILT",
                        valueText: String(format: "%.2f", ref.cardTilt),
                        value: ref.cardTilt,
                        range: 0.0...1.5,
                        accent: amber,
                        leftHint: "Flat Face",
                        midHint: "Angled",
                        rightHint: "Tumbled",
                        onChange: { v in settings.updateScope { $0.cardTilt = v } },
                        onReset: { settings.updateScope { $0.cardTilt = 0.80 } }
                    )
                }
                .padding(10)
                .background(theme.wellFill)
                .cornerRadius(9)
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(theme.panelBorder, lineWidth: 1))

                // Nebula Gas Shader Sliders
                VStack(alignment: .leading, spacing: 9) {
                    Text("NEBULA SHADER")
                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(.gray)

                    nebulaSlider(
                        title: "DUST CUT",
                        valueText: String(format: "%.2f", settings.snapshot.dustCut),
                        value: settings.snapshot.dustCut,
                        range: 0.0...0.92,
                        accent: amber,
                        onChange: { settings.snapshot.dustCut = $0 },
                        onReset: { settings.snapshot.dustCut = 0.92 }
                    )

                    nebulaSlider(
                        title: "WIDTH / SPREAD",
                        valueText: String(format: "%.2f", settings.snapshot.spread),
                        value: settings.snapshot.spread,
                        range: 0.55...1.75,
                        accent: amber,
                        onChange: { settings.snapshot.spread = $0 },
                        onReset: { settings.snapshot.spread = 1.00 }
                    )

                    nebulaSlider(
                        title: "PLANES / LINE",
                        valueText: "\(settings.snapshot.planesPerLine)",
                        value: Double(settings.snapshot.planesPerLine),
                        range: 3.0...Double(UniverseNebulaGeometry.maxPlanesPerLine),
                        accent: amber,
                        onChange: { settings.snapshot.planesPerLine = max(3, min(UniverseNebulaGeometry.maxPlanesPerLine, Int(round($0)))) },
                        onReset: { settings.snapshot.planesPerLine = 10 }
                    )

                    nebulaSlider(
                        title: "CLOUD ALPHA",
                        valueText: String(format: "%.2f", settings.snapshot.opacity),
                        value: settings.snapshot.opacity,
                        range: 0.10...1.0,
                        accent: amber,
                        onChange: { settings.snapshot.opacity = $0 },
                        onReset: { settings.snapshot.opacity = 0.48 }
                    )
                }

                // Performance & Debug Toggles
                HStack(spacing: 8) {
                    Button {
                        settings.snapshot.use24FpsEco.toggle()
                    } label: {
                        Text(settings.snapshot.use24FpsEco ? "FPS: 24 (Eco)" : "FPS: 60")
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

                    Button {
                        settings.snapshot.showSpines.toggle()
                    } label: {
                        Text(settings.snapshot.showSpines ? "Spines: ON" : "Spines: OFF")
                            .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(settings.snapshot.showSpines ? .black : .white.opacity(0.88))
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .background(settings.snapshot.showSpines ? cyan : theme.cardFill)
                            .cornerRadius(7)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(settings.snapshot.showSpines ? cyan : theme.panelBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }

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

    private func nebulaSlider(
        title: String,
        valueText: String,
        value: Double,
        range: ClosedRange<Double>,
        accent: Color,
        leftHint: String? = nil,
        midHint: String? = nil,
        rightHint: String? = nil,
        onChange: @escaping (Double) -> Void,
        onReset: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 3) {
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

            DrumbaAccentSlider(
                value: value,
                range: range,
                accentColor: accent,
                onChange: onChange,
                onDoubleTapReset: onReset
            )

            if let l = leftHint, let m = midHint, let r = rightHint {
                HStack {
                    Text(l)
                    Spacer()
                    Text(m)
                    Spacer()
                    Text(r)
                }
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundColor(.gray)
            }
        }
    }
}