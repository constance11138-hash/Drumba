import SwiftUI
import UIKit

// MARK: - Centralized Theme Palette (Ready for Customizable User Themes + ALL Subsection)

struct DrumbaThemePalette {
    // Shell & Surfaces
    var background: Color = Color(red: 0.055, green: 0.060, blue: 0.072)
    var panelFill: Color = Color(red: 0.088, green: 0.095, blue: 0.112)
    var cardFill: Color = Color(red: 0.075, green: 0.082, blue: 0.098)
    var wellFill: Color = Color(red: 0.048, green: 0.052, blue: 0.064)
    var panelBorder: Color = Color.white.opacity(0.10)
    var textPrimary: Color = Color.white
    var textSecondary: Color = Color.white.opacity(0.58)
    var textMuted: Color = Color.white.opacity(0.36)

    // Layer Scope (L1–L4)
    var layerAccent: Color = Color(red: 0.96, green: 0.64, blue: 0.12)
    var layerBorder: Color = Color(red: 0.96, green: 0.64, blue: 0.12).opacity(0.55)
    var layerSurfaceTint: Color = Color(red: 0.96, green: 0.64, blue: 0.12).opacity(0.06)

    // ALL Scope (Summed Bus — Customizable in Future Theme Settings -> ALL)
    var allAccent: Color = Color(red: 0.06, green: 0.86, blue: 0.98)
    var allBorder: Color = Color(red: 0.06, green: 0.86, blue: 0.98).opacity(0.62)
    var allSurfaceTint: Color = Color(red: 0.06, green: 0.86, blue: 0.98).opacity(0.07)

    // Hardware Modifiers, Loop Markers & Meters
    var muteRed: Color = Color(red: 0.92, green: 0.28, blue: 0.28)
    var soloAmber: Color = Color(red: 0.96, green: 0.68, blue: 0.14)
    var loopMarker: Color = Color(red: 0.16, green: 0.86, blue: 0.68)
    var meterGreen: Color = Color(red: 0.16, green: 0.84, blue: 0.50)
    var meterAmber: Color = Color(red: 0.96, green: 0.68, blue: 0.14)
    var meterRed: Color = Color(red: 0.94, green: 0.25, blue: 0.26)
}

enum DrumbaTheme {
    static var current = DrumbaThemePalette()
}

// MARK: - Lightweight Vector Wireframe Earth Globe (GPU-Driven 24 FPS Spin When Active)

struct WireframeGlobeIcon: View {
    var size: CGFloat = 13
    var color: Color = DrumbaTheme.current.allAccent
    var isSpinning: Bool = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isSpinning)) { timeline in
            let phase: Double = isSpinning
                ? timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 8.0) / 8.0
                : 0.12

            Canvas { context, canvasSize in
                let w = canvasSize.width
                let h = canvasSize.height
                let pad: CGFloat = 1.0
                let d = min(w, h) - pad * 2
                let r = d * 0.5
                let cx = w * 0.5
                let cy = h * 0.5
                let strokeStyle = StrokeStyle(lineWidth: max(0.85, d * 0.085), lineCap: .round)

                // Outer sphere
                let circleRect = CGRect(x: cx - r, y: cy - r, width: d, height: d)
                context.stroke(Path(ellipseIn: circleRect), with: .color(color), style: strokeStyle)

                // Equator
                var eq = Path()
                eq.move(to: CGPoint(x: cx - r, y: cy))
                eq.addLine(to: CGPoint(x: cx + r, y: cy))
                context.stroke(eq, with: .color(color.opacity(0.85)), style: strokeStyle)

                // Upper & lower latitude arcs
                for sign in [-1.0, 1.0] {
                    let yOff = r * 0.48 * CGFloat(sign)
                    let halfChord = sqrt(max(0, r * r - yOff * yOff))
                    var lat = Path()
                    lat.move(to: CGPoint(x: cx - halfChord, y: cy + yOff))
                    lat.addLine(to: CGPoint(x: cx + halfChord, y: cy + yOff))
                    context.stroke(lat, with: .color(color.opacity(0.68)), style: strokeStyle)
                }

                // 3 rotating longitude meridians
                for m in 0..<3 {
                    let angle = (phase + Double(m) / 3.0) * Double.pi
                    let rx = max(0.4, abs(cos(angle)) * Double(r))
                    let meridianRect = CGRect(
                        x: cx - CGFloat(rx),
                        y: cy - r,
                        width: CGFloat(rx * 2.0),
                        height: d
                    )
                    context.stroke(Path(ellipseIn: meridianRect), with: .color(color.opacity(0.82)), style: strokeStyle)
                }
            }
            .frame(width: size, height: size)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - True Multi-Touch Press-and-Hold Recognizer (iPad Two-Handed Modifier Support)

private final class MultiTouchResponderView: UIView {
    var onPressChanged: ((Bool) -> Void)?
    private var activeTouches: Set<UITouch> = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let wasEmpty = activeTouches.isEmpty
        activeTouches.formUnion(touches)
        if wasEmpty && !activeTouches.isEmpty {
            onPressChanged?(true)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.subtract(touches)
        if activeTouches.isEmpty {
            onPressChanged?(false)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        activeTouches.subtract(touches)
        if activeTouches.isEmpty {
            onPressChanged?(false)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil && !activeTouches.isEmpty {
            activeTouches.removeAll()
            onPressChanged?(false)
        }
    }
}

struct MultiTouchHoldView: UIViewRepresentable {
    var onPressChanged: (Bool) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = MultiTouchResponderView()
        view.onPressChanged = onPressChanged
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if let v = uiView as? MultiTouchResponderView {
            v.onPressChanged = onPressChanged
        }
    }
}

// MARK: - Hardware-Style Hold Modifier Button (Channel SOLO/MUTE & Layer M/S)

struct HoldModifierButton: View {
    let title: String
    @Binding var isHeld: Bool
    var hasActiveTargets: Bool = false
    var activeColor: Color
    var compact: Bool = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Text(title)
                .font(.system(size: compact ? 11.5 : 12, weight: .bold, design: .rounded))
                .tracking(compact ? 0.3 : 0.8)
                .foregroundColor(
                    isHeld ? Color.black : (hasActiveTargets ? activeColor : activeColor.opacity(0.85))
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: compact ? 5 : 7, style: .continuous)
                        .fill(
                            isHeld
                                ? activeColor
                                : (hasActiveTargets ? activeColor.opacity(0.18) : Color.white.opacity(0.05))
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: compact ? 5 : 7, style: .continuous)
                        .stroke(
                            isHeld
                                ? activeColor
                                : (hasActiveTargets ? activeColor.opacity(0.85) : activeColor.opacity(0.32)),
                            lineWidth: isHeld || hasActiveTargets ? 1.3 : 1.0
                        )
                )

            if hasActiveTargets && !isHeld {
                Circle()
                    .fill(activeColor)
                    .frame(width: 4.5, height: 4.5)
                    .padding(3.5)
            }
        }
        .overlay(
            MultiTouchHoldView { held in
                if isHeld != held {
                    isHeld = held
                }
            }
        )
        .shadow(color: isHeld ? activeColor.opacity(0.45) : .clear, radius: 6, x: 0, y: 0)
    }
}

// MARK: - Scope Badges ([L1]–[L4] Hard-Edged Brackets & Cyan Globe ALL — Fixed Width to Prevent UI Shift)

enum DrumbaScopeBadgeStyle {
    case header
    case inPill
}

struct ScopeBadgePill: View {
    let isAllMode: Bool
    let layerIndex: Int
    var style: DrumbaScopeBadgeStyle = .header
    var isSpinningGlobe: Bool = true

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    var body: some View {
        if isAllMode {
            switch style {
            case .header:
                HStack(spacing: 5) {
                    WireframeGlobeIcon(size: 13, color: .black, isSpinning: isSpinningGlobe)
                    Text("ALL")
                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        .foregroundColor(.black)
                }
                .frame(width: 62, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.allAccent)
                )
                .shadow(color: theme.allAccent.opacity(0.35), radius: 5, x: 0, y: 0)

            case .inPill:
                WireframeGlobeIcon(size: 12, color: theme.allAccent, isSpinning: isSpinningGlobe)
                    .frame(width: 32, height: 18)
            }
        } else {
            let label = "[L\(layerIndex + 1)]"
            switch style {
            case .header:
                Text(label)
                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .foregroundColor(.black)
                    .frame(width: 62, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(theme.layerAccent)
                    )

            case .inPill:
                Text(label)
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundColor(.black)
                    .frame(width: 32, height: 18)
                    .background(
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .fill(theme.layerAccent)
                    )
            }
        }
    }
}

// MARK: - Fixed-Width Auto-Scanning Channel Name Marquee (2s Hold -> Scan Across -> Pause -> Scan Back)

struct MarqueeScrollingText: View {
    let text: String
    var font: Font = .system(size: 12, weight: .bold)
    var color: Color = .white
    var initialHoldSec: Double = 2.0
    var endHoldSec: Double = 1.0
    var pixelsPerSecond: Double = 34.0

    @State private var containerWidth: CGFloat = 0
    @State private var textWidth: CGFloat = 0
    @State private var offsetX: CGFloat = 0

    private var overflow: CGFloat {
        max(0, textWidth - containerWidth)
    }

    private var animationKey: String {
        "\(text)|\(Int(containerWidth.rounded()))|\(Int(textWidth.rounded()))"
    }

    var body: some View {
        Color.clear
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { containerWidth = geo.size.width }
                        .onChange(of: geo.size.width) { _, newWidth in
                            containerWidth = newWidth
                        }
                }
            )
            .overlay(alignment: .leading) {
                Text(text)
                    .font(font)
                    .foregroundColor(color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { textWidth = geo.size.width }
                                .onChange(of: geo.size.width) { _, newWidth in
                                    textWidth = newWidth
                                }
                        }
                    )
                    .offset(x: offsetX)
            }
            .clipped()
            .task(id: animationKey) {
                var snap = Transaction()
                snap.disablesAnimations = true
                withTransaction(snap) {
                    offsetX = 0
                }

                let dist = overflow
                guard dist > 1.5 else { return }

                let scanDuration = min(max(Double(dist) / max(10.0, pixelsPerSecond), 0.75), 3.5)

                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(initialHoldSec))
                    if Task.isCancelled { break }

                    withAnimation(.easeInOut(duration: scanDuration)) {
                        offsetX = -dist
                    }
                    try? await Task.sleep(for: .seconds(scanDuration + endHoldSec))
                    if Task.isCancelled { break }

                    withAnimation(.easeInOut(duration: scanDuration)) {
                        offsetX = 0
                    }
                    try? await Task.sleep(for: .seconds(scanDuration))
                }
            }
    }
}

// MARK: - Center-Out Bipolar Pan Slider (Reliable Double-Tap Reset Inside DragGesture)

struct BipolarPanSlider: View {
    let label: String
    let value: Float // -1.0 .. +1.0
    let accentColor: Color
    var onChange: (Float) -> Void
    var onReset: () -> Void

    @State private var lastTapTime: TimeInterval = 0
    @State private var lastTapLocation: CGPoint = .zero
    @State private var isGestureStarted = false
    @State private var gestureConsumedByDoubleTap = false
    @State private var maxDragDistance: CGFloat = 0

    private var readoutText: String {
        let pct = Int(round(value * 100.0))
        if abs(pct) < 2 { return "C" }
        return pct < 0 ? "L\(-pct)" : "R\(pct)"
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(label)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundColor(accentColor.opacity(0.85))
                Spacer(minLength: 4)
                Button(action: onReset) {
                    Text(readoutText)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(abs(value) < 0.02 ? Color.white.opacity(0.85) : accentColor)
                }
                .buttonStyle(.plain)
            }

            GeometryReader { geo in
                let w = max(geo.size.width, 1.0)
                let h = geo.size.height
                let midX = w * 0.5
                let norm = CGFloat((min(max(value, -1.0), 1.0) + 1.0) * 0.5)
                let thumbX = norm * w
                let fillStart = min(midX, thumbX)
                let fillWidth = abs(thumbX - midX)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 4.5)

                    Rectangle()
                        .fill(Color.white.opacity(0.35))
                        .frame(width: 1.5, height: 11)
                        .position(x: midX, y: h * 0.5)

                    if fillWidth > 0.5 {
                        Capsule()
                            .fill(accentColor)
                            .frame(width: fillWidth, height: 4.5)
                            .offset(x: fillStart)
                    }

                    Circle()
                        .fill(DrumbaTheme.current.panelFill)
                        .overlay(
                            Circle()
                                .stroke(accentColor, lineWidth: 2.0)
                        )
                        .frame(width: 15, height: 15)
                        .position(x: min(max(thumbX, 7.5), w - 7.5), y: h * 0.5)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let now = Date().timeIntervalSinceReferenceDate
                            if !isGestureStarted {
                                isGestureStarted = true
                                maxDragDistance = 0
                                let dt = now - lastTapTime
                                let dist = hypot(drag.startLocation.x - lastTapLocation.x, drag.startLocation.y - lastTapLocation.y)
                                if dt <= 0.34 && dist <= 32 {
                                    gestureConsumedByDoubleTap = true
                                    lastTapTime = 0
                                    onReset()
                                    return
                                } else {
                                    gestureConsumedByDoubleTap = false
                                }
                            }

                            guard !gestureConsumedByDoubleTap else { return }
                            let travel = hypot(drag.translation.width, drag.translation.height)
                            if travel > maxDragDistance { maxDragDistance = travel }
                            let t = min(max(drag.location.x / w, 0.0), 1.0)
                            let pan = Float(t * 2.0 - 1.0)
                            onChange(abs(pan) < 0.03 ? 0.0 : pan)
                        }
                        .onEnded { drag in
                            if !gestureConsumedByDoubleTap && maxDragDistance < 10 {
                                lastTapTime = Date().timeIntervalSinceReferenceDate
                                lastTapLocation = drag.location
                            } else {
                                lastTapTime = 0
                            }
                            isGestureStarted = false
                            gestureConsumedByDoubleTap = false
                            maxDragDistance = 0
                        }
                )
            }
            .frame(height: 22)
        }
    }
}

// MARK: - Clean Accent Horizontal Slider (Configurable Size + Reliable Double-Tap Reset)

struct DrumbaAccentSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    let accentColor: Color
    var isDisabled: Bool = false
    var trackHeight: CGFloat = 4.5
    var thumbSize: CGFloat = 15.5
    var controlHeight: CGFloat = 22
    var onChange: (Double) -> Void
    var onDoubleTapReset: (() -> Void)? = nil

    @State private var lastTapTime: TimeInterval = 0
    @State private var lastTapLocation: CGPoint = .zero
    @State private var isGestureStarted = false
    @State private var gestureConsumedByDoubleTap = false
    @State private var maxDragDistance: CGFloat = 0

    private var normalized: CGFloat {
        let span = max(range.upperBound - range.lowerBound, 1e-6)
        return CGFloat(min(max((value - range.lowerBound) / span, 0.0), 1.0))
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1.0)
            let h = geo.size.height
            let thumbX = normalized * w
            let halfThumb = thumbSize * 0.5
            let activeTint = isDisabled ? Color.white.opacity(0.22) : accentColor

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(isDisabled ? 0.06 : 0.14))
                    .frame(height: trackHeight)

                Capsule()
                    .fill(activeTint)
                    .frame(width: max(0, thumbX), height: trackHeight)

                Circle()
                    .fill(DrumbaTheme.current.panelFill)
                    .overlay(
                        Circle()
                            .stroke(activeTint, lineWidth: 2.2)
                    )
                    .frame(width: thumbSize, height: thumbSize)
                    .position(x: min(max(thumbX, halfThumb), w - halfThumb), y: h * 0.5)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        guard !isDisabled else { return }
                        let now = Date().timeIntervalSinceReferenceDate
                        if !isGestureStarted {
                            isGestureStarted = true
                            maxDragDistance = 0
                            let dt = now - lastTapTime
                            let dist = hypot(drag.startLocation.x - lastTapLocation.x, drag.startLocation.y - lastTapLocation.y)
                            if onDoubleTapReset != nil && dt <= 0.34 && dist <= 32 {
                                gestureConsumedByDoubleTap = true
                                lastTapTime = 0
                                onDoubleTapReset?()
                                return
                            } else {
                                gestureConsumedByDoubleTap = false
                            }
                        }

                        guard !gestureConsumedByDoubleTap else { return }
                        let travel = hypot(drag.translation.width, drag.translation.height)
                        if travel > maxDragDistance { maxDragDistance = travel }
                        let t = min(max(Double(drag.location.x / w), 0.0), 1.0)
                        onChange(range.lowerBound + t * (range.upperBound - range.lowerBound))
                    }
                    .onEnded { drag in
                        guard !isDisabled else {
                            isGestureStarted = false
                            gestureConsumedByDoubleTap = false
                            maxDragDistance = 0
                            return
                        }
                        if !gestureConsumedByDoubleTap && maxDragDistance < 10 {
                            lastTapTime = Date().timeIntervalSinceReferenceDate
                            lastTapLocation = drag.location
                        } else {
                            lastTapTime = 0
                        }
                        isGestureStarted = false
                        gestureConsumedByDoubleTap = false
                        maxDragDistance = 0
                    }
            )
        }
        .frame(height: max(controlHeight, thumbSize + 6))
        .opacity(isDisabled ? 0.55 : 1.0)
    }
}

// MARK: - Canvas-Drawn Dual-Bar Stereo LED VU Meter (With Optional dB Scale Ticks)

struct StereoLEDMeterView: View {
    let levelL: Float
    let levelR: Float
    var showScaleTicks: Bool = false
    var showLRLabels: Bool = false
    var segmentCount: Int = 34

    private static let scaleLabels: [(String, CGFloat)] = [
        ("0", 0.02),
        ("-6", 0.24),
        ("-12", 0.48),
        ("-24", 0.74),
        ("-48", 0.96)
    ]

    private func dbNormalized(_ lin: Float) -> CGFloat {
        if lin <= 0.0008 { return 0.0 }
        let db = 20.0 * log10(Double(lin))
        let clamped = min(max(db, -48.0), 0.0)
        return CGFloat((clamped + 48.0) / 48.0)
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                if showScaleTicks {
                    scaleColumn(alignment: .trailing)
                }

                Canvas { context, size in
                    let gapBetweenBars: CGFloat = 4.0
                    let barWidth = max(4.0, (size.width - gapBetweenBars) * 0.5)
                    let segGap: CGFloat = 1.6
                    let totalGap = segGap * CGFloat(max(0, segmentCount - 1))
                    let segH = max(1.5, (size.height - totalGap) / CGFloat(segmentCount))

                    let normL = dbNormalized(levelL)
                    let normR = dbNormalized(levelR)
                    let litL = Int(round(normL * CGFloat(segmentCount)))
                    let litR = Int(round(normR * CGFloat(segmentCount)))

                    let theme = DrumbaTheme.current

                    for i in 0..<segmentCount {
                        let frac = CGFloat(i) / CGFloat(max(1, segmentCount - 1))
                        let baseColor: Color
                        if frac >= 0.88 {
                            baseColor = theme.meterRed
                        } else if frac >= 0.68 {
                            baseColor = theme.meterAmber
                        } else {
                            baseColor = theme.meterGreen
                        }

                        let y = size.height - CGFloat(i + 1) * segH - CGFloat(i) * segGap
                        let rectL = CGRect(x: 0, y: y, width: barWidth, height: segH)
                        let rectR = CGRect(x: barWidth + gapBetweenBars, y: y, width: barWidth, height: segH)

                        context.fill(
                            Path(roundedRect: rectL, cornerRadius: 1.0),
                            with: .color(i < litL ? baseColor : baseColor.opacity(0.14))
                        )
                        context.fill(
                            Path(roundedRect: rectR, cornerRadius: 1.0),
                            with: .color(i < litR ? baseColor : baseColor.opacity(0.14))
                        )
                    }
                }
                .frame(width: showScaleTicks ? 22 : 18)

                if showScaleTicks {
                    scaleColumn(alignment: .leading)
                }
            }

            if showLRLabels {
                HStack(spacing: 8) {
                    Text("L")
                    Text("R")
                }
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundColor(DrumbaTheme.current.textMuted)
            }
        }
    }

    private func scaleColumn(alignment: HorizontalAlignment) -> some View {
        GeometryReader { geo in
            ZStack(alignment: alignment == .trailing ? .topTrailing : .topLeading) {
                ForEach(Self.scaleLabels, id: \.0) { item in
                    let y = max(5, min(geo.size.height - 5, item.1 * geo.size.height))
                    Text(item.0)
                        .font(.system(size: 7.5, weight: .medium, design: .monospaced))
                        .foregroundColor(DrumbaTheme.current.textMuted)
                        .position(
                            x: alignment == .trailing ? geo.size.width - 10 : 10,
                            y: y
                        )
                }
            }
        }
        .frame(width: 20)
    }
}

// MARK: - Centered Right-Hand GLOBAL Master Stereo Meter Rail (Isolated MeterStore Observer)

struct GlobalStereoMeterRail: View {
    @ObservedObject var meters: MeterStore
    var engineTitle: String = "SAMPLER"

    private var peakDbText: String {
        let peak = meters.masterLevel
        if peak <= 0.0008 { return "-∞ dB" }
        let db = 20.0 * log10(Double(peak))
        if db >= -0.05 { return "0.0 dB" }
        return String(format: "%.1f dB", db)
    }

    private var isClipping: Bool {
        meters.masterLevel >= 0.94
    }

    var body: some View {
        let theme = DrumbaTheme.current

        VStack(spacing: 10) {
            VStack(spacing: 4) {
                Text("ENGINE")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(1.0)
                    .foregroundColor(theme.textSecondary)
                Divider().background(Color.white.opacity(0.08))
                Text(engineTitle)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(theme.textPrimary.opacity(0.9))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.wellFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(theme.panelBorder, lineWidth: 1)
            )

            VStack(spacing: 5) {
                Text("GLOBAL")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .tracking(1.1)
                    .foregroundColor(theme.textSecondary)

                Text(peakDbText)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundColor(isClipping ? theme.meterRed : theme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(theme.wellFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .stroke(isClipping ? theme.meterRed.opacity(0.75) : theme.panelBorder, lineWidth: 1)
                    )
            }

            StereoLEDMeterView(
                levelL: meters.masterLevelL,
                levelR: meters.masterLevelR,
                showScaleTicks: true,
                showLRLabels: true,
                segmentCount: 36
            )
            .frame(maxHeight: .infinity)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(theme.panelFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(theme.panelBorder, lineWidth: 1)
        )
    }
}

// MARK: - Canvas-Drawn Mini Channel VU Meter (Left Sidebar Pads)

struct MiniChannelVUMeterView: View {
    let level: Float
    var accentColor: Color = DrumbaTheme.current.meterGreen
    var segmentCount: Int = 10

    var body: some View {
        Canvas { context, size in
            let segGap: CGFloat = 1.4
            let totalGap = segGap * CGFloat(max(0, segmentCount - 1))
            let segH = max(1.5, (size.height - totalGap) / CGFloat(segmentCount))
            let norm: CGFloat
            if level <= 0.001 {
                norm = 0
            } else {
                let db = 20.0 * log10(Double(level))
                norm = CGFloat(min(max((db + 48.0) / 48.0, 0.0), 1.0))
            }
            let lit = Int(round(norm * CGFloat(segmentCount)))

            for i in 0..<segmentCount {
                let y = size.height - CGFloat(i + 1) * segH - CGFloat(i) * segGap
                let rect = CGRect(x: 0, y: y, width: size.width, height: segH)
                let color: Color = (i >= segmentCount - 1) ? DrumbaTheme.current.meterRed : accentColor
                context.fill(
                    Path(roundedRect: rect, cornerRadius: 1.0),
                    with: .color(i < lit ? color : Color.white.opacity(0.08))
                )
            }
        }
    }
}

struct ChannelPadVUMeter: View {
    @ObservedObject var meters: MeterStore
    let channelIndex: Int
    var accentColor: Color

    var body: some View {
        let lvl = (channelIndex >= 0 && channelIndex < meters.channelLevels.count)
            ? meters.channelLevels[channelIndex]
            : 0.0
        MiniChannelVUMeterView(level: lvl, accentColor: accentColor)
    }
}

// MARK: - Interactive Draggable ALL ENVELOPE Graph (Smooth Extended Decay + Reliable Double-Tap Reset)

struct AllEnvelopeGraphView: View {
    let attackMs: Double
    let holdMs: Double
    let decayMs: Double
    let isFullDecay: Bool
    let spanMs: Double
    var accentColor: Color = DrumbaTheme.current.allAccent

    var onAttackChange: (Double) -> Void
    var onHoldChange: (Double) -> Void
    var onDecayChange: (Double) -> Void
    var onSetFullDecay: () -> Void

    private enum DragHandle {
        case attack
        case hold
        case decay
    }

    @State private var activeHandle: DragHandle? = nil
    @State private var lastTapTime: TimeInterval = 0
    @State private var lastTapLocation: CGPoint = .zero
    @State private var gestureConsumedByDoubleTap = false
    @State private var maxDragDistance: CGFloat = 0

    private var safeSpanMs: Double {
        min(max(spanMs, 50.0), DrumbaConstants.maxAllEnvelopeSpanMs)
    }

    var body: some View {
        let theme = DrumbaTheme.current
        let span = safeSpanMs
        let tA = min(max(attackMs, 0.0), span)
        let tH = min(max(tA + holdMs, tA), span)
        let remSpan = max(1.0, span - tH)
        let safeDecay = max(5.0, decayMs)
        let extendsPastEdge = !isFullDecay && (tH + safeDecay > span)
        let edgeGain: Double = {
            if isFullDecay { return 1.0 }
            if extendsPastEdge {
                return DrumbaMath.ahdDecayGain(progress: remSpan / safeDecay)
            }
            return 0.0
        }()
        let tD = isFullDecay ? span : min(max(tH + safeDecay, tH + 1.0), span)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("ALL ENVELOPE")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .tracking(0.6)
                    .foregroundColor(theme.textPrimary)

                WireframeGlobeIcon(size: 13, color: accentColor, isSpinning: true)

                Spacer()

                HStack(spacing: 4) {
                    Text("SPAN:")
                        .foregroundColor(accentColor.opacity(0.75))
                    Text(DrumbaMath.formatDurationMs(span))
                        .foregroundColor(accentColor)
                    if isFullDecay {
                        Text("· FULL")
                            .foregroundColor(theme.textSecondary)
                    }
                }
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(accentColor.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(accentColor.opacity(0.35), lineWidth: 1)
                )
            }

            GeometryReader { geo in
                let padL: CGFloat = 8
                let padR: CGFloat = 8
                let padT: CGFloat = 12
                let padB: CGFloat = 20
                let plotW = max(1, geo.size.width - padL - padR)
                let plotH = max(1, geo.size.height - padT - padB)

                let xForMs: (Double) -> CGFloat = { ms in
                    padL + CGFloat(min(max(ms / span, 0.0), 1.0)) * plotW
                }
                let yForGain: (Double) -> CGFloat = { g in
                    padT + CGFloat(1.0 - min(max(g, 0.0), 1.0)) * plotH
                }

                let ptA = CGPoint(x: xForMs(tA), y: yForGain(1.0))
                let ptH = CGPoint(x: xForMs(tH), y: yForGain(1.0))
                let ptD = CGPoint(x: xForMs(tD), y: yForGain(edgeGain))

                ZStack {
                    Canvas { context, _ in
                        for i in 0...4 {
                            let gx = padL + plotW * CGFloat(i) / 4.0
                            var vLine = Path()
                            vLine.move(to: CGPoint(x: gx, y: padT))
                            vLine.addLine(to: CGPoint(x: gx, y: padT + plotH))
                            context.stroke(vLine, with: .color(Color.white.opacity(0.06)), lineWidth: 1)
                        }
                        for j in 0...3 {
                            let gy = padT + plotH * CGFloat(j) / 3.0
                            var hLine = Path()
                            hLine.move(to: CGPoint(x: padL, y: gy))
                            hLine.addLine(to: CGPoint(x: padL + plotW, y: gy))
                            context.stroke(hLine, with: .color(Color.white.opacity(0.06)), lineWidth: 1)
                        }

                        var strokePath = Path()
                        let baseY = yForGain(0.0)
                        strokePath.move(to: CGPoint(x: padL, y: tA < 1.0 ? yForGain(1.0) : baseY))
                        strokePath.addLine(to: ptA)
                        strokePath.addLine(to: ptH)

                        if isFullDecay {
                            strokePath.addLine(to: CGPoint(x: padL + plotW, y: yForGain(1.0)))
                        } else {
                            let steps = 40
                            let visibleDecayEnd = min(span, tH + safeDecay)
                            let visibleSpan = max(visibleDecayEnd - tH, 0.001)
                            for s in 1...steps {
                                let frac = Double(s) / Double(steps)
                                let ms = tH + frac * visibleSpan
                                let p = min(max((ms - tH) / safeDecay, 0.0), 1.0)
                                let gain = DrumbaMath.ahdDecayGain(progress: p)
                                strokePath.addLine(to: CGPoint(x: xForMs(ms), y: yForGain(gain)))
                            }
                            if visibleDecayEnd < span {
                                strokePath.addLine(to: CGPoint(x: padL + plotW, y: baseY))
                            }
                        }

                        var fillPath = strokePath
                        fillPath.addLine(to: CGPoint(x: padL + plotW, y: baseY))
                        fillPath.addLine(to: CGPoint(x: padL, y: baseY))
                        fillPath.closeSubpath()

                        context.fill(
                            fillPath,
                            with: .linearGradient(
                                Gradient(colors: [
                                    accentColor.opacity(0.32),
                                    accentColor.opacity(0.03)
                                ]),
                                startPoint: CGPoint(x: 0, y: padT),
                                endPoint: CGPoint(x: 0, y: baseY)
                            )
                        )

                        context.stroke(
                            strokePath,
                            with: .color(accentColor.opacity(0.35)),
                            style: StrokeStyle(lineWidth: 5.0, lineCap: .round, lineJoin: .round)
                        )
                        context.stroke(
                            strokePath,
                            with: .color(accentColor),
                            style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
                        )

                        let handles: [(CGPoint, DragHandle)] = [
                            (ptA, .attack),
                            (ptH, .hold),
                            (ptD, .decay)
                        ]
                        for (pt, kind) in handles {
                            let isSelected = (activeHandle == kind)
                            let outerR: CGFloat = isSelected ? 10.0 : 8.0
                            let innerR: CGFloat = isSelected ? 5.2 : 4.2
                            context.fill(
                                Path(ellipseIn: CGRect(x: pt.x - outerR, y: pt.y - outerR, width: outerR * 2, height: outerR * 2)),
                                with: .color(accentColor.opacity(isSelected ? 0.38 : 0.22))
                            )
                            context.fill(
                                Path(ellipseIn: CGRect(x: pt.x - innerR, y: pt.y - innerR, width: innerR * 2, height: innerR * 2)),
                                with: .color(accentColor)
                            )
                        }
                    }

                    ForEach(0..<5, id: \.self) { i in
                        let frac = Double(i) / 4.0
                        let x = padL + plotW * CGFloat(frac)
                        Text(DrumbaMath.formatDurationMs(span * frac))
                            .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                            .foregroundColor(theme.textMuted)
                            .position(
                                x: i == 0 ? padL + 12 : (i == 4 ? padL + plotW - 14 : x),
                                y: padT + plotH + 11
                            )
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let loc = drag.location
                            let now = Date().timeIntervalSinceReferenceDate

                            if activeHandle == nil && !gestureConsumedByDoubleTap {
                                maxDragDistance = 0
                                let dA = hypot(loc.x - ptA.x, loc.y - ptA.y)
                                let dH = hypot(loc.x - ptH.x, loc.y - ptH.y)
                                let dD = hypot(loc.x - ptD.x, loc.y - ptD.y)

                                let dt = now - lastTapTime
                                let tapDist = hypot(drag.startLocation.x - lastTapLocation.x, drag.startLocation.y - lastTapLocation.y)
                                if dt <= 0.34 && tapDist <= 32 {
                                    gestureConsumedByDoubleTap = true
                                    lastTapTime = 0
                                    if dA <= 32 && dA <= dH && dA <= dD {
                                        onAttackChange(0.0)
                                    } else if dH <= 32 && dH <= dD {
                                        onHoldChange(0.0)
                                    } else {
                                        onSetFullDecay()
                                    }
                                    return
                                }

                                if dD <= dH && dD <= dA {
                                    activeHandle = .decay
                                } else if dH <= dA {
                                    activeHandle = .hold
                                } else {
                                    activeHandle = .attack
                                }
                            }

                            guard !gestureConsumedByDoubleTap else { return }
                            let travel = hypot(drag.translation.width, drag.translation.height)
                            if travel > maxDragDistance { maxDragDistance = travel }

                            let normX = min(max(Double((loc.x - padL) / plotW), 0.0), 1.0)
                            let normGain = min(max(1.0 - Double((loc.y - padT) / plotH), 0.0), 1.0)
                            let targetMs = normX * span

                            switch activeHandle {
                            case .attack:
                                onAttackChange(min(max(targetMs, 0.0), min(5000.0, span)))
                            case .hold:
                                onHoldChange(max(0.0, targetMs - tA))
                            case .decay:
                                if normX >= 0.96 && normGain > 0.03 {
                                    if normGain >= 0.965 {
                                        onSetFullDecay()
                                    } else {
                                        let pAtEdge = max(0.005, 1.0 - pow(normGain, 1.0 / 2.2))
                                        let maxTimed = min(
                                            remSpan * DrumbaConstants.decayExtendedMultiplier,
                                            DrumChannel.fullAllDecaySentinelMs - 500.0
                                        )
                                        let computed = min(max(remSpan / pAtEdge, remSpan), maxTimed)
                                        onDecayChange(computed)
                                    }
                                } else {
                                    onDecayChange(max(5.0, targetMs - tH))
                                }
                            case .none:
                                break
                            }
                        }
                        .onEnded { drag in
                            if !gestureConsumedByDoubleTap && maxDragDistance < 10 {
                                lastTapTime = Date().timeIntervalSinceReferenceDate
                                lastTapLocation = drag.location
                            } else {
                                lastTapTime = 0
                            }
                            activeHandle = nil
                            gestureConsumedByDoubleTap = false
                            maxDragDistance = 0
                        }
                )
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.wellFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(accentColor.opacity(0.18), lineWidth: 1)
            )
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(theme.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(theme.allBorder.opacity(0.65), lineWidth: 1)
        )
    }
}