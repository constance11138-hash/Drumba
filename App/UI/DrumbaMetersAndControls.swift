import SwiftUI

// MARK: - Dual-Bar Stereo L/R LED VU Meter (Right CH SUM Channel Strip)

struct StereoLEDMeterView: View {
    @ObservedObject var meters: MeterStore
    let amber: Color

    private let segmentCount = 24
    private let meterGreen = Color(red: 0.18, green: 0.84, blue: 0.52)
    private let meterRed = Color(red: 0.92, green: 0.25, blue: 0.22)

    var body: some View {
        VStack(spacing: 3) {
            Canvas { context, size in
                let colGap: CGFloat = 3
                let colW = max(3, (size.width - colGap) * 0.5)
                let segGap: CGFloat = 2
                let segH = max(1.5, (size.height - segGap * CGFloat(segmentCount - 1)) / CGFloat(segmentCount))

                drawColumn(
                    context: context,
                    x: 0,
                    width: colW,
                    totalHeight: size.height,
                    segHeight: segH,
                    segGap: segGap,
                    level: CGFloat(min(max(meters.levelL, 0.0), 1.0))
                )
                drawColumn(
                    context: context,
                    x: colW + colGap,
                    width: colW,
                    totalHeight: size.height,
                    segHeight: segH,
                    segGap: segGap,
                    level: CGFloat(min(max(meters.levelR, 0.0), 1.0))
                )
            }
            .padding(2)
            .background(Color.black.opacity(0.45))
            .cornerRadius(4)
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )

            HStack(spacing: 3) {
                Text("L")
                    .frame(maxWidth: .infinity)
                Text("R")
                    .frame(maxWidth: .infinity)
            }
            .font(.system(size: 7, weight: .bold, design: .monospaced))
            .foregroundColor(.gray.opacity(0.85))
        }
    }

    private func drawColumn(
        context: GraphicsContext,
        x: CGFloat,
        width: CGFloat,
        totalHeight: CGFloat,
        segHeight: CGFloat,
        segGap: CGFloat,
        level: CGFloat
    ) {
        let litCount = Int(round(level * CGFloat(segmentCount)))
        for idx in 0..<segmentCount {
            // idx 0 = bottom, segmentCount - 1 = top
            let frac = CGFloat(idx + 1) / CGFloat(segmentCount)
            let y = totalHeight - CGFloat(idx + 1) * segHeight - CGFloat(idx) * segGap
            let rect = CGRect(x: x, y: y, width: width, height: segHeight)
            let isLit = idx < litCount

            let baseColor: Color
            if frac > 0.86 {
                baseColor = meterRed
            } else if frac > 0.66 {
                baseColor = amber
            } else {
                baseColor = meterGreen
            }

            let fillColor = isLit ? baseColor : baseColor.opacity(0.14)
            context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(fillColor))
        }
    }
}

// MARK: - Per-Channel Mini Vertical VU Meter (Left Sidebar Drum Pads)

struct MiniChannelVUMeterView: View {
    @ObservedObject var meters: MeterStore
    let channelIndex: Int
    let channelColor: Color
    let isSelected: Bool
    let hasActiveLayers: Bool
    let amber: Color

    private let segmentCount = 10
    private let meterGreen = Color(red: 0.18, green: 0.84, blue: 0.52)
    private let meterRed = Color(red: 0.92, green: 0.25, blue: 0.22)

    var body: some View {
        let level: Float = (channelIndex >= 0 && channelIndex < meters.channelLevels.count)
            ? meters.channelLevels[channelIndex]
            : 0.0

        Canvas { context, size in
            let w = size.width
            let h = size.height
            let segGap: CGFloat = 1.2
            let segH = max(1.0, (h - segGap * CGFloat(segmentCount - 1)) / CGFloat(segmentCount))
            let litCount = Int(round(CGFloat(min(max(level, 0.0), 1.0)) * CGFloat(segmentCount)))

            for idx in 0..<segmentCount {
                let frac = CGFloat(idx + 1) / CGFloat(segmentCount)
                let y = h - CGFloat(idx + 1) * segH - CGFloat(idx) * segGap
                let rect = CGRect(x: 0, y: y, width: w, height: segH)

                let color: Color
                if litCount > 0 {
                    let segBase: Color = frac > 0.85 ? meterRed : (frac > 0.65 ? amber : meterGreen)
                    color = idx < litCount ? segBase : Color.white.opacity(0.08)
                } else if hasActiveLayers {
                    // Subtle idle channel color indicator on bottom 2 ticks so pad state stays readable
                    color = idx < 2
                        ? channelColor.opacity(isSelected ? 0.9 : 0.45)
                        : Color.white.opacity(0.08)
                } else {
                    color = Color.white.opacity(0.06)
                }

                context.fill(Path(roundedRect: rect, cornerRadius: 0.8), with: .color(color))
            }
        }
        .padding(1.5)
        .background(Color.black.opacity(0.5))
        .cornerRadius(2.5)
        .overlay(
            RoundedRectangle(cornerRadius: 2.5)
                .stroke(Color.white.opacity(0.08), lineWidth: 0.75)
        )
    }
}

// MARK: - Center-Out Bipolar Pan Slider (Fills Left or Right from Center Only)

struct BipolarPanSlider: View {
    @Binding var value: Double // -1.0 (L) ... 0.0 (C) ... +1.0 (R)
    let amber: Color
    var onReset: (() -> Void)? = nil

    private let trackHeight: CGFloat = 4
    private let thumbDiameter: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let w = max(thumbDiameter + 2, geo.size.width)
            let midY = geo.size.height * 0.5
            let radius = thumbDiameter * 0.5
            let usableW = w - thumbDiameter
            let clamped = min(max(value, -1.0), 1.0)
            let norm = CGFloat((clamped + 1.0) * 0.5)
            let centerX = w * 0.5
            let thumbX = radius + norm * usableW
            let isOffCenter = abs(clamped) >= 0.015

            ZStack {
                // Full recessed neutral track
                Capsule()
                    .fill(Color.white.opacity(0.14))
                    .frame(height: trackHeight)
                    .position(x: centerX, y: midY)

                // Center detent tick mark
                Rectangle()
                    .fill(Color.white.opacity(0.35))
                    .frame(width: 1, height: 10)
                    .position(x: centerX, y: midY)

                // Center-outward amber fill (expands ONLY left or right from center)
                if isOffCenter {
                    let fillStart = min(centerX, thumbX)
                    let fillWidth = abs(thumbX - centerX)
                    Capsule()
                        .fill(amber)
                        .frame(width: max(2, fillWidth), height: trackHeight)
                        .position(x: fillStart + fillWidth * 0.5, y: midY)
                }

                // Thumb
                Circle()
                    .fill(Color(red: 0.14, green: 0.15, blue: 0.18))
                    .frame(width: thumbDiameter, height: thumbDiameter)
                    .overlay(
                        Circle()
                            .stroke(isOffCenter ? amber : amber.opacity(0.75), lineWidth: 1.8)
                    )
                    .position(x: thumbX, y: midY)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let localX = min(max(gesture.location.x - radius, 0), usableW)
                        let pct = Double(localX / max(1, usableW))
                        let raw = pct * 2.0 - 1.0
                        // Gentle deadzone snap to exact Center (0.0)
                        value = abs(raw) < 0.03 ? 0.0 : min(max(raw, -1.0), 1.0)
                    }
            )
            .onTapGesture(count: 2) {
                if let onReset = onReset {
                    onReset()
                } else {
                    value = 0.0
                }
            }
        }
        .frame(height: 24)
    }
}