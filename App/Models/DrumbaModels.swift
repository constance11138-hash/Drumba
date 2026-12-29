import Foundation
import AVFoundation
import Combine

enum DrumbaConstants {
    static let channelCount = 16
    static let layerCount = 4
    static let unityFaderPosition: Float = 0.78
    static let spectrumBarCount = 32
    static let waveformBinCount = 100
    static let maxOffsetMs: Double = 500.0
    static let maxAllEnvelopeSpanMs: Double = 30_000.0
    static let fullDecaySentinelMs: Double = 600_000.0
    static let decayFullSnapThreshold: Double = 0.985
    static let decaySpanSplitNorm: Double = 0.72
    static let decayExtendedMultiplier: Double = 35.0
    static let minLoopSamples: Double = 64.0
    static let defaultShelfQ: Float = 0.71
    static let minShelfQ: Float = 0.35
    static let maxShelfQ: Float = 2.0
}

enum EQBandTarget: String, CaseIterable, Codable {
    case lowShelf
    case peak
    case highShelf
}

enum AuditionSlot: Int, CaseIterable, Identifiable, Codable {
    case main = 0
    case a = 1
    case b = 2
    case c = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .main: return "MAIN"
        case .a: return "A"
        case .b: return "B"
        case .c: return "C"
        }
    }

    var columnTitle: String {
        switch self {
        case .main: return "MAIN"
        case .a: return "AUDITION A"
        case .b: return "AUDITION B"
        case .c: return "AUDITION C"
        }
    }

    static var auditionColumns: [AuditionSlot] { [.a, .b, .c] }
}

struct AuditionSlotRef: Equatable, Identifiable {
    let channelIndex: Int
    let slot: AuditionSlot

    var id: String { "\(channelIndex)-\(slot.rawValue)" }
}

enum LayerPlayMode: String, CaseIterable, Identifiable, Codable {
    case stack = "Stack (All Loaded)"
    case cycle = "Cycle (1→2→3→4)"
    case random = "Random"
    case randomNoRepeat = "Random (No Repeat)"
    case velocity = "Velocity Split"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .stack: return "STACK"
        case .cycle: return "CYCLE"
        case .random: return "RAND"
        case .randomNoRepeat: return "RND-NR"
        case .velocity: return "VEL"
        }
    }
}

enum CopyScope {
    case sound
    case settings
    case soundAndSettings
}

struct LayerSoundData {
    var sampleName: String
    var relativeSampleFile: String?
    var syntheticStarterIndex: Int?
    var rawBuffer: AVAudioPCMBuffer?
    var waveformBins: [Float]
    var waveformMinBins: [Float] = []
    var waveformMaxBins: [Float] = []
    var trimStart: Double
    var trimEnd: Double
    var loopStart: Double
    var loopEnd: Double
    var reverseEnabled: Bool
    var loopEnabled: Bool
    var oneShotEnabled: Bool
    var preLoopOneShotEnabled: Bool
}

struct LayerSettingsData {
    var eqEnabled: Bool
    var invertPolarity: Bool = false
    var gainTrimDb: Float
    var pan: Float
    var lowShelfFreq: Float
    var lowShelfGain: Float
    var lowShelfQ: Float
    var lowShelfHardCut: Bool
    var peakFreq: Float
    var peakGain: Float
    var peakQ: Float
    var highShelfFreq: Float
    var highShelfGain: Float
    var highShelfQ: Float
    var highShelfHardCut: Bool
    var pitchEnabled: Bool
    var pitchSemitones: Float
    var steppedPitch: Bool
    var offsetMs: Double
    var attackMs: Double
    var holdMs: Double
    var decayMs: Double
    var velocityMin: Int
    var velocityMax: Int
}

struct LayerClipboard {
    var sound: LayerSoundData? = nil
    var settings: LayerSettingsData? = nil
    var sourceLabel: String = ""

    var hasSound: Bool { sound != nil }
    var hasSettings: Bool { settings != nil }
    var hasBoth: Bool { sound != nil && settings != nil }

    var summary: String {
        if hasBoth { return "Sound + Settings (\(sourceLabel))" }
        if hasSound { return "Sound (\(sourceLabel))" }
        if hasSettings { return "Settings (\(sourceLabel))" }
        return "Empty"
    }
}

struct ChannelLayer {
    static let fullDecaySentinelMs: Double = DrumbaConstants.fullDecaySentinelMs

    var sampleName: String = "Empty"
    var relativeSampleFile: String? = nil
    var syntheticStarterIndex: Int? = nil
    var rawBuffer: AVAudioPCMBuffer? = nil
    var waveformBins: [Float] = []
    var waveformMinBins: [Float] = []
    var waveformMaxBins: [Float] = []

    var isEnabled: Bool = false
    var isSoloed: Bool = false
    var eqEnabled: Bool = false
    var pitchEnabled: Bool = false

    var trimStart: Double = 0.0
    var trimEnd: Double = 1.0
    var loopStart: Double = 0.0
    var loopEnd: Double = 1.0
    var loopEnabled: Bool = false
    var reverseEnabled: Bool = false
    var invertPolarity: Bool = false
    var gainTrimDb: Float = 0.0
    var pan: Float = 0.0
    var pitchSemitones: Float = 0.0
    var steppedPitch: Bool = false
    var oneShotEnabled: Bool = true
    var preLoopOneShotEnabled: Bool = true
    var offsetMs: Double = 0.0

    var velocityMin: Int = 1
    var velocityMax: Int = 127

    var lowShelfFreq: Float = 80.0
    var lowShelfGain: Float = 0.0
    var lowShelfQ: Float = DrumbaConstants.defaultShelfQ
    var lowShelfHardCut: Bool = false
    var peakFreq: Float = 1200.0
    var peakGain: Float = 0.0
    var peakQ: Float = 1.2
    var highShelfFreq: Float = 8500.0
    var highShelfGain: Float = 0.0
    var highShelfQ: Float = DrumbaConstants.defaultShelfQ
    var highShelfHardCut: Bool = false
    var lastTouchedEQBand: EQBandTarget = .peak

    var attackMs: Double = 0.0
    var holdMs: Double = 0.0
    var decayMs: Double = ChannelLayer.fullDecaySentinelMs

    var renderedBuffer: AVAudioPCMBuffer? { rawBuffer }
    var hasAudio: Bool { rawBuffer != nil }
    var isFullDecay: Bool { decayMs >= (ChannelLayer.fullDecaySentinelMs - 5.0) }

    var rawDurationMs: Double {
        guard let buf = rawBuffer else { return 250.0 }
        return Double(buf.frameLength) / max(1.0, buf.format.sampleRate) * 1000.0
    }

    var trimmedDurationMs: Double {
        max(5.0, rawDurationMs * max(0.01, trimEnd - trimStart))
    }

    var minLoopSpanNorm: Double {
        let frames = Double(rawBuffer?.frameLength ?? 44100)
        let minBySamples = DrumbaConstants.minLoopSamples / max(DrumbaConstants.minLoopSamples, frames)
        return min(0.5, max(0.015, minBySamples))
    }

    var maxHoldMs: Double {
        max(0.0, trimmedDurationMs - min(attackMs, trimmedDurationMs))
    }

    var effectiveHoldMs: Double {
        min(max(holdMs, 0.0), maxHoldMs)
    }

    var maxDecayMs: Double {
        let consumed = min(attackMs + effectiveHoldMs, max(0.0, trimmedDurationMs - 5.0))
        return max(5.0, trimmedDurationMs - consumed)
    }
}

struct AuditionSlotData {
    var layers: [ChannelLayer]
    var activeLayerIndex: Int = 0
    var editLayerIndex: Int = 0
    var layerPlayMode: LayerPlayMode = .stack
    var autoSplitVelocity: Bool = true
    var velocityToVolume: Bool = true
    var testVelocity: Int = 100
    var monoRetrigger: Bool = true
    var roundRobinCursor: Int = 0
    var lastTriggeredLayer: Int? = nil
    var lastVelocity: Int = 100

    static func empty() -> AuditionSlotData {
        let defaultZones: [(Int, Int)] = [(1, 32), (33, 64), (65, 96), (97, 127)]
        var layers = Array(repeating: ChannelLayer(), count: DrumbaConstants.layerCount)
        for l in 0..<DrumbaConstants.layerCount {
            layers[l].velocityMin = defaultZones[l].0
            layers[l].velocityMax = defaultZones[l].1
        }
        return AuditionSlotData(layers: layers)
    }

    var primaryLayerIndex: Int? {
        if let enabledIdx = layers.firstIndex(where: { $0.isEnabled && $0.hasAudio }) {
            return enabledIdx
        }
        return layers.firstIndex(where: { $0.hasAudio })
    }

    var hasAudio: Bool { primaryLayerIndex != nil }
    var primarySampleName: String {
        guard let idx = primaryLayerIndex else { return "Empty" }
        return layers[idx].sampleName
    }
    var primaryWaveformBins: [Float] {
        guard let idx = primaryLayerIndex else { return [] }
        return layers[idx].waveformBins
    }
    var activeLayerCount: Int {
        layers.filter { $0.isEnabled && $0.hasAudio }.count
    }
}

struct DrumChannel: Identifiable {
    static let fullAllDecaySentinelMs: Double = DrumbaConstants.fullDecaySentinelMs

    let id: Int
    var name: String
    let colorHex: String
    var chokeGroup: Int?
    var outputBus: Int
    var volume: Float = DrumbaConstants.unityFaderPosition
    var allGainDb: Float = 0.0
    var pan: Float = 0.0
    var isMuted: Bool = false
    var isSoloed: Bool = false
    var envelopeLocked: Bool = false
    var allInvertPolarity: Bool = false

    // Non-destructive ALL AHD envelope (gates summed 4-layer bus)
    var allAttackMs: Double = 0.0
    var allHoldMs: Double = 0.0
    var allDecayMs: Double = DrumChannel.fullAllDecaySentinelMs

    // Independent ALL 3-band Pre-EQ (5th EQ per channel)
    var allEqEnabled: Bool = false
    var allLowShelfFreq: Float = 80.0
    var allLowShelfGain: Float = 0.0
    var allLowShelfQ: Float = DrumbaConstants.defaultShelfQ
    var allLowShelfHardCut: Bool = false
    var allPeakFreq: Float = 1200.0
    var allPeakGain: Float = 0.0
    var allPeakQ: Float = 1.2
    var allHighShelfFreq: Float = 8500.0
    var allHighShelfGain: Float = 0.0
    var allHighShelfQ: Float = DrumbaConstants.defaultShelfQ
    var allHighShelfHardCut: Bool = false
    var allLastTouchedEQBand: EQBandTarget = .peak

    var slots: [AuditionSlotData] = (0..<4).map { _ in AuditionSlotData.empty() }

    var allIsFullDecay: Bool {
        allDecayMs >= (Self.fullAllDecaySentinelMs - 5.0)
    }

    func allEnvelopeSpanMs(for slot: AuditionSlot) -> Double {
        let slotData = slots[slot.rawValue]
        var maxEndMs: Double = 250.0
        for layer in slotData.layers where layer.hasAudio {
            let endMs = layer.trimmedDurationMs + layer.offsetMs
            if endMs > maxEndMs { maxEndMs = endMs }
        }
        return min(max(maxEndMs, 50.0), DrumbaConstants.maxAllEnvelopeSpanMs)
    }

    func allRemainingDecayMs(for slot: AuditionSlot) -> Double {
        let span = allEnvelopeSpanMs(for: slot)
        let consumed = min(allAttackMs + allHoldMs, max(0.0, span - 5.0))
        return max(5.0, span - consumed)
    }
}

enum CenterViewMode {
    case waveform
    case preEQ
}

// MARK: - Isolated Metering & Telemetry Store (Prevents Full-Screen SwiftUI Redraws)

final class MeterStore: ObservableObject {
    @Published var level: Float = 0.0
    @Published var levelL: Float = 0.0
    @Published var levelR: Float = 0.0
    @Published var masterLevel: Float = 0.0
    @Published var masterLevelL: Float = 0.0
    @Published var masterLevelR: Float = 0.0
    @Published var channelLevels: [Float] = Array(repeating: 0.0, count: DrumbaConstants.channelCount)
    @Published var spectrumBars: [Float] = Array(repeating: 0.0, count: DrumbaConstants.spectrumBarCount)
    @Published var dspLoad: Float = 0.0
    @Published var cpuUsage: Float = 0.0
}

// MARK: - Audio Taper, Smooth Extended Decay & Conversion Math

enum DrumbaMath {
    static func faderGain(for normalized: Float) -> Float {
        let v = min(max(normalized, 0.0), 1.0)
        if v <= 0.001 { return 0.0 }
        let db = faderDb(for: v)
        return pow(10.0, db / 20.0)
    }

    static func faderDb(for normalized: Float) -> Float {
        let v = min(max(normalized, 0.0), 1.0)
        if v <= 0.001 { return -96.0 }
        let unity = DrumbaConstants.unityFaderPosition
        if v >= unity {
            let t = (v - unity) / (1.0 - unity)
            return t * 6.0
        } else {
            let t = v / unity
            return -60.0 * pow(1.0 - t, 1.8)
        }
    }

    static func faderDbLabel(for normalized: Float) -> String {
        if normalized <= 0.001 { return "-∞ dB" }
        let db = faderDb(for: normalized)
        if abs(db) < 0.05 { return "0.0 dB" }
        return String(format: "%+.1f dB", db)
    }

    static func octaveBandwidth(forQ q: Float) -> Float {
        let safeQ = max(Double(q), 0.2)
        let bw = (2.0 / log(2.0)) * asinh(1.0 / (2.0 * safeQ))
        return Float(min(max(bw, 0.05), 5.0))
    }

    static func ahdDecayGain(progress p: Double) -> Double {
        let cp = min(max(p, 0.0), 1.0)
        return pow(1.0 - cp, 2.2)
    }

    /// Maps normalized slider [0..1] to smooth timed decay extending up to 35x remaining span before FULL.
    static func decayMsFromSliderNorm(
        _ norm: Double,
        minDecayMs: Double = 5.0,
        remainingMs: Double,
        sentinelMs: Double = DrumbaConstants.fullDecaySentinelMs
    ) -> Double {
        let snap = DrumbaConstants.decayFullSnapThreshold
        if norm >= snap { return sentinelMs }

        let split = DrumbaConstants.decaySpanSplitNorm
        let safeRem = max(minDecayMs + 1.0, remainingMs)
        let maxTimed = max(
            safeRem + 1.0,
            min(safeRem * DrumbaConstants.decayExtendedMultiplier, sentinelMs - 500.0)
        )
        let clamped = min(max(norm, 0.0), snap)

        if clamped <= split {
            let u = min(max(clamped / split, 0.0), 1.0)
            return minDecayMs + pow(u, 1.5) * (safeRem - minDecayMs)
        } else {
            let u = min(max((clamped - split) / (snap - split), 0.0), 1.0)
            return safeRem * pow(maxTimed / safeRem, u)
        }
    }

    /// Exact inverse of `decayMsFromSliderNorm` so slider position matches current decay smoothly.
    static func decaySliderNorm(
        decayMs: Double,
        isFullDecay: Bool,
        minDecayMs: Double = 5.0,
        remainingMs: Double,
        sentinelMs: Double = DrumbaConstants.fullDecaySentinelMs
    ) -> Double {
        if isFullDecay || decayMs >= (sentinelMs - 5.0) { return 1.0 }

        let snap = DrumbaConstants.decayFullSnapThreshold
        let split = DrumbaConstants.decaySpanSplitNorm
        let safeRem = max(minDecayMs + 1.0, remainingMs)
        let maxTimed = max(
            safeRem + 1.0,
            min(safeRem * DrumbaConstants.decayExtendedMultiplier, sentinelMs - 500.0)
        )
        let d = min(max(decayMs, minDecayMs), maxTimed)

        if d <= safeRem {
            let frac = (d - minDecayMs) / max(1e-6, safeRem - minDecayMs)
            let u = pow(min(max(frac, 0.0), 1.0), 1.0 / 1.5)
            return u * split
        } else {
            let u = log(d / safeRem) / max(1e-6, log(maxTimed / safeRem))
            return split + min(max(u, 0.0), 1.0) * (snap - split)
        }
    }

    static func formatDurationMs(_ ms: Double) -> String {
        if ms >= 1000.0 {
            let sec = ms / 1000.0
            return sec >= 10.0 ? String(format: "%.1fs", sec) : String(format: "%.2fs", sec)
        }
        return "\(Int(round(ms)))ms"
    }
}

// MARK: - Codable Save State Schema v7 (Backward-Compatible with v1–v7)

struct LayerState: Codable {
    var sampleName: String
    var relativeSampleFile: String?
    var isSyntheticStarter: Bool
    var syntheticStarterIndex: Int?

    var isEnabled: Bool
    var isSoloed: Bool
    var eqEnabled: Bool
    var pitchEnabled: Bool

    var trimStart: Double
    var trimEnd: Double
    var loopStart: Double
    var loopEnd: Double
    var loopEnabled: Bool
    var reverseEnabled: Bool
    var invertPolarity: Bool
    var gainTrimDb: Float
    var pan: Float
    var pitchSemitones: Float
    var steppedPitch: Bool
    var oneShotEnabled: Bool
    var preLoopOneShotEnabled: Bool
    var offsetMs: Double

    var velocityMin: Int
    var velocityMax: Int

    var lowShelfFreq: Float
    var lowShelfGain: Float
    var lowShelfQ: Float
    var lowShelfHardCut: Bool
    var peakFreq: Float
    var peakGain: Float
    var peakQ: Float
    var highShelfFreq: Float
    var highShelfGain: Float
    var highShelfQ: Float
    var highShelfHardCut: Bool
    var lastTouchedEQBand: EQBandTarget

    var attackMs: Double
    var holdMs: Double
    var decayMs: Double

    private enum LegacyKeys: String, CodingKey {
        case releaseMs
    }

    init(from layer: ChannelLayer) {
        self.sampleName = layer.sampleName
        self.relativeSampleFile = layer.relativeSampleFile
        self.isSyntheticStarter = layer.syntheticStarterIndex != nil
        self.syntheticStarterIndex = layer.syntheticStarterIndex
        self.isEnabled = layer.isEnabled
        self.isSoloed = layer.isSoloed
        self.eqEnabled = layer.eqEnabled
        self.pitchEnabled = layer.pitchEnabled
        self.trimStart = layer.trimStart
        self.trimEnd = layer.trimEnd
        self.loopStart = layer.loopStart
        self.loopEnd = layer.loopEnd
        self.loopEnabled = layer.loopEnabled
        self.reverseEnabled = layer.reverseEnabled
        self.invertPolarity = layer.invertPolarity
        self.gainTrimDb = layer.gainTrimDb
        self.pan = layer.pan
        self.pitchSemitones = layer.pitchSemitones
        self.steppedPitch = layer.steppedPitch
        self.oneShotEnabled = layer.oneShotEnabled
        self.preLoopOneShotEnabled = layer.preLoopOneShotEnabled
        self.offsetMs = layer.offsetMs
        self.velocityMin = layer.velocityMin
        self.velocityMax = layer.velocityMax
        self.lowShelfFreq = layer.lowShelfFreq
        self.lowShelfGain = layer.lowShelfGain
        self.lowShelfQ = layer.lowShelfQ
        self.lowShelfHardCut = layer.lowShelfHardCut
        self.peakFreq = layer.peakFreq
        self.peakGain = layer.peakGain
        self.peakQ = layer.peakQ
        self.highShelfFreq = layer.highShelfFreq
        self.highShelfGain = layer.highShelfGain
        self.highShelfQ = layer.highShelfQ
        self.highShelfHardCut = layer.highShelfHardCut
        self.lastTouchedEQBand = layer.lastTouchedEQBand
        self.attackMs = layer.attackMs
        self.holdMs = layer.holdMs
        self.decayMs = layer.decayMs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sampleName = try c.decodeIfPresent(String.self, forKey: .sampleName) ?? "Empty"
        self.relativeSampleFile = try c.decodeIfPresent(String.self, forKey: .relativeSampleFile)
        self.syntheticStarterIndex = try c.decodeIfPresent(Int.self, forKey: .syntheticStarterIndex)
        self.isSyntheticStarter = try c.decodeIfPresent(Bool.self, forKey: .isSyntheticStarter) ?? (self.syntheticStarterIndex != nil)
        self.isSoloed = try c.decodeIfPresent(Bool.self, forKey: .isSoloed) ?? false

        self.trimStart = try c.decodeIfPresent(Double.self, forKey: .trimStart) ?? 0.0
        self.trimEnd = try c.decodeIfPresent(Double.self, forKey: .trimEnd) ?? 1.0
        self.loopStart = try c.decodeIfPresent(Double.self, forKey: .loopStart) ?? self.trimStart
        self.loopEnd = try c.decodeIfPresent(Double.self, forKey: .loopEnd) ?? self.trimEnd
        self.loopEnabled = try c.decodeIfPresent(Bool.self, forKey: .loopEnabled) ?? false
        self.reverseEnabled = try c.decodeIfPresent(Bool.self, forKey: .reverseEnabled) ?? false
        self.invertPolarity = try c.decodeIfPresent(Bool.self, forKey: .invertPolarity) ?? false
        self.gainTrimDb = try c.decodeIfPresent(Float.self, forKey: .gainTrimDb) ?? 0.0
        self.pan = try c.decodeIfPresent(Float.self, forKey: .pan) ?? 0.0
        self.pitchSemitones = try c.decodeIfPresent(Float.self, forKey: .pitchSemitones) ?? 0.0
        self.steppedPitch = try c.decodeIfPresent(Bool.self, forKey: .steppedPitch) ?? false
        let decodedOneShot = try c.decodeIfPresent(Bool.self, forKey: .oneShotEnabled) ?? true
        self.oneShotEnabled = self.loopEnabled ? false : decodedOneShot
        self.preLoopOneShotEnabled = try c.decodeIfPresent(Bool.self, forKey: .preLoopOneShotEnabled) ?? (self.loopEnabled ? true : decodedOneShot)
        self.offsetMs = try c.decodeIfPresent(Double.self, forKey: .offsetMs) ?? 0.0

        self.velocityMin = try c.decodeIfPresent(Int.self, forKey: .velocityMin) ?? 1
        self.velocityMax = try c.decodeIfPresent(Int.self, forKey: .velocityMax) ?? 127

        self.lowShelfFreq = try c.decodeIfPresent(Float.self, forKey: .lowShelfFreq) ?? 80.0
        self.lowShelfGain = try c.decodeIfPresent(Float.self, forKey: .lowShelfGain) ?? 0.0
        self.lowShelfQ = try c.decodeIfPresent(Float.self, forKey: .lowShelfQ) ?? DrumbaConstants.defaultShelfQ
        self.lowShelfHardCut = try c.decodeIfPresent(Bool.self, forKey: .lowShelfHardCut) ?? false
        self.peakFreq = try c.decodeIfPresent(Float.self, forKey: .peakFreq) ?? 1200.0
        self.peakGain = try c.decodeIfPresent(Float.self, forKey: .peakGain) ?? 0.0
        self.peakQ = try c.decodeIfPresent(Float.self, forKey: .peakQ) ?? 1.2
        self.highShelfFreq = try c.decodeIfPresent(Float.self, forKey: .highShelfFreq) ?? 8500.0
        self.highShelfGain = try c.decodeIfPresent(Float.self, forKey: .highShelfGain) ?? 0.0
        self.highShelfQ = try c.decodeIfPresent(Float.self, forKey: .highShelfQ) ?? DrumbaConstants.defaultShelfQ
        self.highShelfHardCut = try c.decodeIfPresent(Bool.self, forKey: .highShelfHardCut) ?? false
        self.lastTouchedEQBand = try c.decodeIfPresent(EQBandTarget.self, forKey: .lastTouchedEQBand) ?? .peak

        self.attackMs = try c.decodeIfPresent(Double.self, forKey: .attackMs) ?? 0.0
        self.holdMs = try c.decodeIfPresent(Double.self, forKey: .holdMs) ?? 0.0

        if let savedDecay = try c.decodeIfPresent(Double.self, forKey: .decayMs) {
            self.decayMs = savedDecay
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            self.decayMs = try legacy.decodeIfPresent(Double.self, forKey: .releaseMs) ?? ChannelLayer.fullDecaySentinelMs
        }

        let hasSavedSample = (self.relativeSampleFile != nil) || self.isSyntheticStarter || (self.syntheticStarterIndex != nil)
        let nonDefaultEQ =
            self.lowShelfHardCut || abs(self.lowShelfGain) >= 0.1 ||
            abs(self.peakGain) >= 0.1 ||
            self.highShelfHardCut || abs(self.highShelfGain) >= 0.1
        let nonDefaultPitch = abs(self.pitchSemitones) >= 0.01

        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? hasSavedSample
        self.eqEnabled = try c.decodeIfPresent(Bool.self, forKey: .eqEnabled) ?? (hasSavedSample && nonDefaultEQ)
        self.pitchEnabled = try c.decodeIfPresent(Bool.self, forKey: .pitchEnabled) ?? (hasSavedSample && nonDefaultPitch)
    }
}

struct AuditionSlotState: Codable {
    var activeLayerIndex: Int
    var editLayerIndex: Int
    var layerPlayMode: LayerPlayMode
    var autoSplitVelocity: Bool
    var velocityToVolume: Bool
    var testVelocity: Int
    var monoRetrigger: Bool
    var layers: [LayerState]

    init(from slot: AuditionSlotData) {
        self.activeLayerIndex = slot.activeLayerIndex
        self.editLayerIndex = slot.editLayerIndex
        self.layerPlayMode = slot.layerPlayMode
        self.autoSplitVelocity = slot.autoSplitVelocity
        self.velocityToVolume = slot.velocityToVolume
        self.testVelocity = slot.testVelocity
        self.monoRetrigger = slot.monoRetrigger
        self.layers = slot.layers.map { LayerState(from: $0) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.activeLayerIndex = try c.decodeIfPresent(Int.self, forKey: .activeLayerIndex) ?? 0
        self.editLayerIndex = try c.decodeIfPresent(Int.self, forKey: .editLayerIndex) ?? 0
        self.layerPlayMode = try c.decodeIfPresent(LayerPlayMode.self, forKey: .layerPlayMode) ?? .stack
        self.autoSplitVelocity = try c.decodeIfPresent(Bool.self, forKey: .autoSplitVelocity) ?? true
        self.velocityToVolume = try c.decodeIfPresent(Bool.self, forKey: .velocityToVolume) ?? true
        self.testVelocity = try c.decodeIfPresent(Int.self, forKey: .testVelocity) ?? 100
        self.monoRetrigger = try c.decodeIfPresent(Bool.self, forKey: .monoRetrigger) ?? true
        self.layers = try c.decodeIfPresent([LayerState].self, forKey: .layers) ?? []
    }
}

struct ChannelState: Codable {
    var id: Int
    var name: String
    var chokeGroup: Int?
    var outputBus: Int
    var volume: Float
    var allGainDb: Float
    var pan: Float
    var isMuted: Bool
    var isSoloed: Bool
    var envelopeLocked: Bool
    var allInvertPolarity: Bool
    var allAttackMs: Double
    var allHoldMs: Double
    var allDecayMs: Double
    var allEqEnabled: Bool
    var allLowShelfFreq: Float
    var allLowShelfGain: Float
    var allLowShelfQ: Float
    var allLowShelfHardCut: Bool
    var allPeakFreq: Float
    var allPeakGain: Float
    var allPeakQ: Float
    var allHighShelfFreq: Float
    var allHighShelfGain: Float
    var allHighShelfQ: Float
    var allHighShelfHardCut: Bool
    var allLastTouchedEQBand: EQBandTarget
    var auditionSlots: [AuditionSlotState]

    init(from ch: DrumChannel) {
        self.id = ch.id
        self.name = ch.name
        self.chokeGroup = ch.chokeGroup
        self.outputBus = ch.outputBus
        self.volume = ch.volume
        self.allGainDb = ch.allGainDb
        self.pan = ch.pan
        self.isMuted = ch.isMuted
        self.isSoloed = ch.isSoloed
        self.envelopeLocked = ch.envelopeLocked
        self.allInvertPolarity = ch.allInvertPolarity
        self.allAttackMs = ch.allAttackMs
        self.allHoldMs = ch.allHoldMs
        self.allDecayMs = ch.allDecayMs
        self.allEqEnabled = ch.allEqEnabled
        self.allLowShelfFreq = ch.allLowShelfFreq
        self.allLowShelfGain = ch.allLowShelfGain
        self.allLowShelfQ = ch.allLowShelfQ
        self.allLowShelfHardCut = ch.allLowShelfHardCut
        self.allPeakFreq = ch.allPeakFreq
        self.allPeakGain = ch.allPeakGain
        self.allPeakQ = ch.allPeakQ
        self.allHighShelfFreq = ch.allHighShelfFreq
        self.allHighShelfGain = ch.allHighShelfGain
        self.allHighShelfQ = ch.allHighShelfQ
        self.allHighShelfHardCut = ch.allHighShelfHardCut
        self.allLastTouchedEQBand = ch.allLastTouchedEQBand
        self.auditionSlots = ch.slots.map { AuditionSlotState(from: $0) }
    }

    private enum LegacyKeys: String, CodingKey {
        case monoRetrigger, activeLayerIndex, editLayerIndex, layerPlayMode
        case autoSplitVelocity, velocityToVolume, testVelocity, layers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(Int.self, forKey: .id)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? "CH \(self.id + 1)"
        self.chokeGroup = try c.decodeIfPresent(Int.self, forKey: .chokeGroup)
        self.outputBus = try c.decodeIfPresent(Int.self, forKey: .outputBus) ?? self.id
        self.volume = try c.decodeIfPresent(Float.self, forKey: .volume) ?? DrumbaConstants.unityFaderPosition
        self.allGainDb = try c.decodeIfPresent(Float.self, forKey: .allGainDb) ?? 0.0
        self.pan = try c.decodeIfPresent(Float.self, forKey: .pan) ?? 0.0
        self.isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        self.isSoloed = try c.decodeIfPresent(Bool.self, forKey: .isSoloed) ?? false
        self.envelopeLocked = try c.decodeIfPresent(Bool.self, forKey: .envelopeLocked) ?? false
        self.allInvertPolarity = try c.decodeIfPresent(Bool.self, forKey: .allInvertPolarity) ?? false
        self.allAttackMs = try c.decodeIfPresent(Double.self, forKey: .allAttackMs) ?? 0.0
        self.allHoldMs = try c.decodeIfPresent(Double.self, forKey: .allHoldMs) ?? 0.0
        self.allDecayMs = try c.decodeIfPresent(Double.self, forKey: .allDecayMs) ?? DrumChannel.fullAllDecaySentinelMs
        self.allEqEnabled = try c.decodeIfPresent(Bool.self, forKey: .allEqEnabled) ?? false
        self.allLowShelfFreq = try c.decodeIfPresent(Float.self, forKey: .allLowShelfFreq) ?? 80.0
        self.allLowShelfGain = try c.decodeIfPresent(Float.self, forKey: .allLowShelfGain) ?? 0.0
        self.allLowShelfQ = try c.decodeIfPresent(Float.self, forKey: .allLowShelfQ) ?? DrumbaConstants.defaultShelfQ
        self.allLowShelfHardCut = try c.decodeIfPresent(Bool.self, forKey: .allLowShelfHardCut) ?? false
        self.allPeakFreq = try c.decodeIfPresent(Float.self, forKey: .allPeakFreq) ?? 1200.0
        self.allPeakGain = try c.decodeIfPresent(Float.self, forKey: .allPeakGain) ?? 0.0
        self.allPeakQ = try c.decodeIfPresent(Float.self, forKey: .allPeakQ) ?? 1.2
        self.allHighShelfFreq = try c.decodeIfPresent(Float.self, forKey: .allHighShelfFreq) ?? 8500.0
        self.allHighShelfGain = try c.decodeIfPresent(Float.self, forKey: .allHighShelfGain) ?? 0.0
        self.allHighShelfQ = try c.decodeIfPresent(Float.self, forKey: .allHighShelfQ) ?? DrumbaConstants.defaultShelfQ
        self.allHighShelfHardCut = try c.decodeIfPresent(Bool.self, forKey: .allHighShelfHardCut) ?? false
        self.allLastTouchedEQBand = try c.decodeIfPresent(EQBandTarget.self, forKey: .allLastTouchedEQBand) ?? .peak

        if let slots = try c.decodeIfPresent([AuditionSlotState].self, forKey: .auditionSlots), !slots.isEmpty {
            self.auditionSlots = slots
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            var mainSlot = AuditionSlotData.empty()
            mainSlot.activeLayerIndex = try legacy.decodeIfPresent(Int.self, forKey: .activeLayerIndex) ?? 0
            mainSlot.editLayerIndex = try legacy.decodeIfPresent(Int.self, forKey: .editLayerIndex) ?? 0
            mainSlot.layerPlayMode = try legacy.decodeIfPresent(LayerPlayMode.self, forKey: .layerPlayMode) ?? .stack
            mainSlot.autoSplitVelocity = try legacy.decodeIfPresent(Bool.self, forKey: .autoSplitVelocity) ?? true
            mainSlot.velocityToVolume = try legacy.decodeIfPresent(Bool.self, forKey: .velocityToVolume) ?? true
            mainSlot.testVelocity = try legacy.decodeIfPresent(Int.self, forKey: .testVelocity) ?? 100
            mainSlot.monoRetrigger = try legacy.decodeIfPresent(Bool.self, forKey: .monoRetrigger) ?? true
            var slotState = AuditionSlotState(from: mainSlot)
            slotState.layers = try legacy.decodeIfPresent([LayerState].self, forKey: .layers) ?? []
            self.auditionSlots = [
                slotState,
                AuditionSlotState(from: .empty()),
                AuditionSlotState(from: .empty()),
                AuditionSlotState(from: .empty())
            ]
        }
    }
}

struct KitState: Codable {
    var schemaVersion: Int
    var kitName: String
    var savedAt: Date
    var bpm: Double
    var selectedChannelId: Int
    var selectedBank: Int
    var globalAuditionSlot: AuditionSlot
    var channels: [ChannelState]

    init(
        schemaVersion: Int,
        kitName: String,
        savedAt: Date,
        bpm: Double,
        selectedChannelId: Int,
        selectedBank: Int,
        globalAuditionSlot: AuditionSlot,
        channels: [ChannelState]
    ) {
        self.schemaVersion = schemaVersion
        self.kitName = kitName
        self.savedAt = savedAt
        self.bpm = bpm
        self.selectedChannelId = selectedChannelId
        self.selectedBank = selectedBank
        self.globalAuditionSlot = globalAuditionSlot
        self.channels = channels
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.kitName = try c.decodeIfPresent(String.self, forKey: .kitName) ?? "SONG KIT"
        self.savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt) ?? Date()
        self.bpm = try c.decodeIfPresent(Double.self, forKey: .bpm) ?? 133.0
        self.selectedChannelId = try c.decodeIfPresent(Int.self, forKey: .selectedChannelId) ?? 0
        self.selectedBank = try c.decodeIfPresent(Int.self, forKey: .selectedBank) ?? 0
        self.globalAuditionSlot = try c.decodeIfPresent(AuditionSlot.self, forKey: .globalAuditionSlot) ?? .main
        self.channels = try c.decodeIfPresent([ChannelState].self, forKey: .channels) ?? []
    }
}