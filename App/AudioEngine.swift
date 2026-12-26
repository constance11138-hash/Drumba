import Foundation
import AVFoundation
import AudioToolbox
import Accelerate
import Darwin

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
    var renderedBuffer: AVAudioPCMBuffer?
    var waveformBins: [Float]
    var trimStart: Double
    var trimEnd: Double
    var reverseEnabled: Bool
    var loopEnabled: Bool
    var oneShotEnabled: Bool
}

struct LayerSettingsData {
    var eqEnabled: Bool
    var gainTrimDb: Float
    var lowShelfFreq: Float
    var lowShelfGain: Float
    var lowShelfHardCut: Bool
    var peakFreq: Float
    var peakGain: Float
    var peakQ: Float
    var highShelfFreq: Float
    var highShelfGain: Float
    var highShelfHardCut: Bool
    var pitchEnabled: Bool
    var pitchSemitones: Float
    var steppedPitch: Bool
    var attackMs: Double
    var releaseMs: Double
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
    static let fullReleaseSentinelMs: Double = 60_000.0

    var sampleName: String = "Empty"
    var relativeSampleFile: String? = nil // Saved in Documents/DrumbaState/Samples/
    var syntheticStarterIndex: Int? = nil // Preserves exact starter sound across Move / Copy
    var rawBuffer: AVAudioPCMBuffer? = nil
    var renderedBuffer: AVAudioPCMBuffer? = nil
    var waveformBins: [Float] = [] // Cached normalized preview bins (raw order)

    // Explicit power / bypass switches (default OFF / bypassed to preserve CPU)
    var isEnabled: Bool = false
    var eqEnabled: Bool = false
    var pitchEnabled: Bool = false

    var trimStart: Double = 0.0
    var trimEnd: Double = 1.0
    var loopEnabled: Bool = false
    var reverseEnabled: Bool = false
    var gainTrimDb: Float = 0.0 // -24.0...12.0 dB applied via EQ globalGain (independent of EQ bypass)
    var pitchSemitones: Float = 0.0
    var steppedPitch: Bool = false
    var oneShotEnabled: Bool = true

    // Custom MIDI velocity zone (1...127) used when Auto-Split is off
    var velocityMin: Int = 1
    var velocityMax: Int = 127

    // Pre EQ per layer (Low Shelf / Hard Cut, Peak, High Shelf / Hard Cut)
    var lowShelfFreq: Float = 80.0
    var lowShelfGain: Float = 0.0
    var lowShelfHardCut: Bool = false
    var peakFreq: Float = 1200.0
    var peakGain: Float = 0.0
    var peakQ: Float = 1.2
    var highShelfFreq: Float = 8500.0
    var highShelfGain: Float = 0.0
    var highShelfHardCut: Bool = false

    // Envelope per layer (Attack & Release only; 0ms = full punch, >=fullReleaseSentinelMs-5 = FULL un-faded)
    var attackMs: Double = 0.0
    var releaseMs: Double = ChannelLayer.fullReleaseSentinelMs

    var hasAudio: Bool {
        renderedBuffer != nil || rawBuffer != nil
    }

    var isFullRelease: Bool {
        releaseMs >= (ChannelLayer.fullReleaseSentinelMs - 5.0)
    }

    var rawDurationMs: Double {
        guard let buf = rawBuffer else { return 250.0 }
        return Double(buf.frameLength) / max(1.0, buf.format.sampleRate) * 1000.0
    }

    var trimmedDurationMs: Double {
        max(5.0, rawDurationMs * max(0.01, trimEnd - trimStart))
    }

    var maxReleaseMs: Double {
        max(5.0, trimmedDurationMs - min(attackMs, max(0.0, trimmedDurationMs - 5.0)))
    }
}

struct AuditionSlotData {
    var layers: [ChannelLayer]
    var activeLayerIndex: Int = 0 // -1 = ALL (runs layerPlayMode), 0...3 = single layer
    var editLayerIndex: Int = 0   // Always 0...3 (active waveform/control target)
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
        var layers = Array(repeating: ChannelLayer(), count: AudioEngine.layerCount)
        for l in 0..<AudioEngine.layerCount {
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

    var hasAudio: Bool {
        primaryLayerIndex != nil
    }

    var primarySampleName: String {
        guard let idx = primaryLayerIndex else { return "Empty" }
        return layers[idx].sampleName
    }

    var primaryWaveformBins: [Float] {
        guard let idx = primaryLayerIndex else { return [] }
        return layers[idx].waveformBins
    }

    var activeLayerCount: Int {
        layers.filter { $0.isEnabled && $0.renderedBuffer != nil }.count
    }
}

struct DrumChannel: Identifiable {
    let id: Int
    var name: String
    let colorHex: String
    var chokeGroup: Int?
    var outputBus: Int // 0 = Main, 1...15 = Individual Bus (for future AUv3 multi-out)
    var volume: Float = 0.78 // Normalized fader position (0.78 ≈ 0.0 dB unity, 1.0 = +6 dB)
    var pan: Float = 0.0
    var isMuted: Bool = false
    var isSoloed: Bool = false
    var envelopeLocked: Bool = false // Preserves A/R when loading new WAVs on this channel

    // 4 slots: 0 = MAIN, 1 = A, 2 = B, 3 = C
    var slots: [AuditionSlotData] = (0..<4).map { _ in AuditionSlotData.empty() }
}

enum CenterViewMode {
    case waveform
    case preEQ
}

// MARK: - Isolated Metering Store (Prevents Full-Screen SwiftUI Redraws)

final class MeterStore: ObservableObject {
    @Published var level: Float = 0.0
    @Published var spectrumBars: [Float] = Array(repeating: 0.0, count: 32)
}

// MARK: - Codable Save State Schema v3 (Reusable for AUv3 fullState)

struct LayerState: Codable {
    var sampleName: String
    var relativeSampleFile: String?
    var isSyntheticStarter: Bool
    var syntheticStarterIndex: Int?

    var isEnabled: Bool
    var eqEnabled: Bool
    var pitchEnabled: Bool

    var trimStart: Double
    var trimEnd: Double
    var loopEnabled: Bool
    var reverseEnabled: Bool
    var gainTrimDb: Float
    var pitchSemitones: Float
    var steppedPitch: Bool
    var oneShotEnabled: Bool

    var velocityMin: Int
    var velocityMax: Int

    var lowShelfFreq: Float
    var lowShelfGain: Float
    var lowShelfHardCut: Bool
    var peakFreq: Float
    var peakGain: Float
    var peakQ: Float
    var highShelfFreq: Float
    var highShelfGain: Float
    var highShelfHardCut: Bool

    var attackMs: Double
    var releaseMs: Double

    init(from layer: ChannelLayer) {
        self.sampleName = layer.sampleName
        self.relativeSampleFile = layer.relativeSampleFile
        self.isSyntheticStarter = layer.syntheticStarterIndex != nil
        self.syntheticStarterIndex = layer.syntheticStarterIndex
        self.isEnabled = layer.isEnabled
        self.eqEnabled = layer.eqEnabled
        self.pitchEnabled = layer.pitchEnabled
        self.trimStart = layer.trimStart
        self.trimEnd = layer.trimEnd
        self.loopEnabled = layer.loopEnabled
        self.reverseEnabled = layer.reverseEnabled
        self.gainTrimDb = layer.gainTrimDb
        self.pitchSemitones = layer.pitchSemitones
        self.steppedPitch = layer.steppedPitch
        self.oneShotEnabled = layer.oneShotEnabled
        self.velocityMin = layer.velocityMin
        self.velocityMax = layer.velocityMax
        self.lowShelfFreq = layer.lowShelfFreq
        self.lowShelfGain = layer.lowShelfGain
        self.lowShelfHardCut = layer.lowShelfHardCut
        self.peakFreq = layer.peakFreq
        self.peakGain = layer.peakGain
        self.peakQ = layer.peakQ
        self.highShelfFreq = layer.highShelfFreq
        self.highShelfGain = layer.highShelfGain
        self.highShelfHardCut = layer.highShelfHardCut
        self.attackMs = layer.attackMs
        self.releaseMs = layer.releaseMs
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.sampleName = try c.decodeIfPresent(String.self, forKey: .sampleName) ?? "Empty"
        self.relativeSampleFile = try c.decodeIfPresent(String.self, forKey: .relativeSampleFile)
        self.syntheticStarterIndex = try c.decodeIfPresent(Int.self, forKey: .syntheticStarterIndex)
        self.isSyntheticStarter = try c.decodeIfPresent(Bool.self, forKey: .isSyntheticStarter) ?? (self.syntheticStarterIndex != nil)

        self.trimStart = try c.decodeIfPresent(Double.self, forKey: .trimStart) ?? 0.0
        self.trimEnd = try c.decodeIfPresent(Double.self, forKey: .trimEnd) ?? 1.0
        self.loopEnabled = try c.decodeIfPresent(Bool.self, forKey: .loopEnabled) ?? false
        self.reverseEnabled = try c.decodeIfPresent(Bool.self, forKey: .reverseEnabled) ?? false
        self.gainTrimDb = try c.decodeIfPresent(Float.self, forKey: .gainTrimDb) ?? 0.0
        self.pitchSemitones = try c.decodeIfPresent(Float.self, forKey: .pitchSemitones) ?? 0.0
        self.steppedPitch = try c.decodeIfPresent(Bool.self, forKey: .steppedPitch) ?? false
        self.oneShotEnabled = try c.decodeIfPresent(Bool.self, forKey: .oneShotEnabled) ?? true

        self.velocityMin = try c.decodeIfPresent(Int.self, forKey: .velocityMin) ?? 1
        self.velocityMax = try c.decodeIfPresent(Int.self, forKey: .velocityMax) ?? 127

        self.lowShelfFreq = try c.decodeIfPresent(Float.self, forKey: .lowShelfFreq) ?? 80.0
        self.lowShelfGain = try c.decodeIfPresent(Float.self, forKey: .lowShelfGain) ?? 0.0
        self.lowShelfHardCut = try c.decodeIfPresent(Bool.self, forKey: .lowShelfHardCut) ?? false
        self.peakFreq = try c.decodeIfPresent(Float.self, forKey: .peakFreq) ?? 1200.0
        self.peakGain = try c.decodeIfPresent(Float.self, forKey: .peakGain) ?? 0.0
        self.peakQ = try c.decodeIfPresent(Float.self, forKey: .peakQ) ?? 1.2
        self.highShelfFreq = try c.decodeIfPresent(Float.self, forKey: .highShelfFreq) ?? 8500.0
        self.highShelfGain = try c.decodeIfPresent(Float.self, forKey: .highShelfGain) ?? 0.0
        self.highShelfHardCut = try c.decodeIfPresent(Bool.self, forKey: .highShelfHardCut) ?? false

        self.attackMs = try c.decodeIfPresent(Double.self, forKey: .attackMs) ?? 0.0
        self.releaseMs = try c.decodeIfPresent(Double.self, forKey: .releaseMs) ?? ChannelLayer.fullReleaseSentinelMs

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
    var pan: Float
    var isMuted: Bool
    var isSoloed: Bool
    var envelopeLocked: Bool
    var auditionSlots: [AuditionSlotState]

    init(from ch: DrumChannel) {
        self.id = ch.id
        self.name = ch.name
        self.chokeGroup = ch.chokeGroup
        self.outputBus = ch.outputBus
        self.volume = ch.volume
        self.pan = ch.pan
        self.isMuted = ch.isMuted
        self.isSoloed = ch.isSoloed
        self.envelopeLocked = ch.envelopeLocked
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
        self.volume = try c.decodeIfPresent(Float.self, forKey: .volume) ?? 0.78
        self.pan = try c.decodeIfPresent(Float.self, forKey: .pan) ?? 0.0
        self.isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        self.isSoloed = try c.decodeIfPresent(Bool.self, forKey: .isSoloed) ?? false
        self.envelopeLocked = try c.decodeIfPresent(Bool.self, forKey: .envelopeLocked) ?? false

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

// MARK: - Internal Audio Graph (16 ch × 4 layers + Master Safety Peak Limiter)

private struct LayerNodeChain {
    let player: AVAudioPlayerNode
    let eq: AVAudioUnitEQ
    let varispeed: AVAudioUnitVarispeed
}

private final class ChannelGraph {
    let layers: [LayerNodeChain]
    let layerMixer: AVAudioMixerNode
    let outMixer: AVAudioMixerNode

    init(
        layers: [LayerNodeChain],
        layerMixer: AVAudioMixerNode,
        outMixer: AVAudioMixerNode
    ) {
        self.layers = layers
        self.layerMixer = layerMixer
        self.outMixer = outMixer
    }
}

private struct RenderJobKey: Hashable {
    let channelIndex: Int
    let slotRaw: Int
    let layerIndex: Int
}

final class AudioEngine: ObservableObject {
    static let channelCount = 16
    static let layerCount = 4
    static let unityFaderPosition: Float = 0.78
    private static let sampleRate: Double = 44100.0
    private static let fftSize: Int = 1024
    private static let spectrumBarCount: Int = 32
    private static let waveformBinCount: Int = 100

    private let engine = AVAudioEngine()
    private let masterBusMixer = AVAudioMixerNode()
    private let masterLimiter: AVAudioUnitEffect
    private let canonicalFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: sampleRate,
        channels: 2,
        interleaved: false
    )!

    private var graphs: [ChannelGraph] = []
    private var loadedGraphSlot: [Int] = Array(repeating: 0, count: channelCount)

    // Queues & thread-safe state
    private let tapQueue = DispatchQueue(label: "com.drumba.tapQueue", qos: .userInteractive)
    private let renderQueue = DispatchQueue(label: "com.drumba.renderQueue", qos: .userInitiated)
    private let ioQueue = DispatchQueue(label: "com.drumba.ioQueue", qos: .utility)

    // Accessed ONLY on tapQueue
    private var tappedChannelIndex: Int? = nil
    private var isSpectrumVisible: Bool = false

    // Accessed on main thread
    private var renderGenerations: [RenderJobKey: Int] = [:]
    private var flashTokens: [Int: Int] = [:]
    private var auditionFlashToken: Int = 0
    private var isRestoringState = false
    private var autosaveWorkItem: DispatchWorkItem?
    private var statusClearWorkItem: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []
    private var hostTimebase = mach_timebase_info_data_t()

    // Pre-allocated Accelerate FFT scratch buffers (used exclusively on tapQueue -> zero heap churn)
    private let log2n = vDSP_Length(10) // 2^10 = 1024
    private var fftSetup: FFTSetup?
    private var hannWindow: [Float]
    private var tapMono: [Float]
    private var tapWindowed: [Float]
    private var tapReal: [Float]
    private var tapImag: [Float]
    private var tapMagnitudes: [Float]
    private var smoothedBars: [Float]
    private var smoothedMeter: Float = 0.0

    // Isolated meter store (does NOT trigger AudioEngine.objectWillChange)
    let meters = MeterStore()

    @Published var isReady = false
    @Published var lastError: String?
    @Published var statusMessage: String?
    @Published var activePads: Set<Int> = []
    @Published var activeLayerFlash: [Int: Set<Int>] = [:]
    @Published var auditionFlash: AuditionSlotRef? = nil
    @Published var channels: [DrumChannel] = []
    @Published var selectedChannelId: Int = 0
    @Published var selectedBank: Int = 0 // 0 = Bank 1 (1-8), 1 = Bank 2 (9-16)
    @Published var globalAuditionSlot: AuditionSlot = .main
    @Published var centerViewMode: CenterViewMode = .waveform
    @Published var isPlaying = false
    @Published var bpm: Double = 133.0
    @Published var currentKitName: String = "SONG KIT"
    @Published var savedKitNames: [String] = []
    @Published var clipboard = LayerClipboard()

    private static let defaultNames = [
        "KICK", "SNARE", "HH OPEN", "HH CLOSED", "RIMSHOT", "COWBELL", "TOM", "CYMBAL",
        "SUB/808", "CLAP", "PERC 1", "PERC 2", "SHAKER", "CONGA", "CRASH", "RIDE"
    ]
    private static let defaultColors = [
        "E63946", "F77F00", "FCBF49", "2A9D8F", "457B9D", "1D3557", "8338EC", "FF006E",
        "E63946", "F77F00", "FCBF49", "2A9D8F", "457B9D", "1D3557", "8338EC", "FF006E"
    ]

    init() {
        mach_timebase_info(&hostTimebase)

        let limiterDesc = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_PeakLimiter,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        masterLimiter = AVAudioUnitEffect(audioComponentDescription: limiterDesc)

        let halfSize = Self.fftSize / 2
        fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        hannWindow = [Float](repeating: 0.0, count: Self.fftSize)
        vDSP_hann_window(&hannWindow, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        tapMono = [Float](repeating: 0.0, count: Self.fftSize)
        tapWindowed = [Float](repeating: 0.0, count: Self.fftSize)
        tapReal = [Float](repeating: 0.0, count: halfSize)
        tapImag = [Float](repeating: 0.0, count: halfSize)
        tapMagnitudes = [Float](repeating: 0.0, count: halfSize)
        smoothedBars = [Float](repeating: 0.0, count: Self.spectrumBarCount)

        ensureStorageDirectories()
        setupChannels()
        setupAudioSession()
        setupEngine()
        registerAudioLifecycleObservers()
        refreshSavedKitList()

        // Avoid wasted startup synthesis when a saved session restores cleanly
        if !restoreLastSessionIfAvailable() {
            populateDefaultStarterBuffers()
        }
        installMeterTap(on: selectedChannelId)
    }

    deinit {
        autosaveWorkItem?.cancel()
        statusClearWorkItem?.cancel()
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
        tapQueue.sync {
            if let tapped = tappedChannelIndex, tapped < graphs.count {
                graphs[tapped].outMixer.removeTap(onBus: 0)
            }
            tappedChannelIndex = nil
        }
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }

    // MARK: - Audio Taper & Conversion Helpers

    /// Maps normalized fader 0...1 -> linear gain (0.78 = 0.0 dB unity, 1.0 = +6.0 dB, 0.0 = silence)
    static func faderGain(for normalized: Float) -> Float {
        let v = min(max(normalized, 0.0), 1.0)
        if v <= 0.001 { return 0.0 }
        let db = faderDb(for: v)
        return pow(10.0, db / 20.0)
    }

    static func faderDb(for normalized: Float) -> Float {
        let v = min(max(normalized, 0.0), 1.0)
        if v <= 0.001 { return -96.0 }
        if v >= unityFaderPosition {
            let t = (v - unityFaderPosition) / (1.0 - unityFaderPosition)
            return t * 6.0
        } else {
            let t = v / unityFaderPosition
            return -60.0 * pow(1.0 - t, 1.8)
        }
    }

    static func faderDbLabel(for normalized: Float) -> String {
        if normalized <= 0.001 { return "-∞ dB" }
        let db = faderDb(for: normalized)
        if abs(db) < 0.05 { return "0.0 dB" }
        return String(format: "%+.1f dB", db)
    }

    /// Exact conversion from Quality Factor (Q) to AVAudioUnitEQ octave bandwidth (0.05...5.0)
    static func octaveBandwidth(forQ q: Float) -> Float {
        let safeQ = max(Double(q), 0.2)
        let bw = (2.0 / log(2.0)) * asinh(1.0 / (2.0 * safeQ))
        return Float(min(max(bw, 0.05), 5.0))
    }

    private func futureAudioTime(offsetMs: Double) -> AVAudioTime {
        guard hostTimebase.numer > 0 else {
            return AVAudioTime(hostTime: mach_absolute_time())
        }
        let nanos = UInt64(max(0.0, offsetMs) * 1_000_000.0)
        let ticks = (nanos &* UInt64(hostTimebase.denom)) / UInt64(hostTimebase.numer)
        return AVAudioTime(hostTime: mach_absolute_time() &+ ticks)
    }

    // MARK: - Storage Paths

    private var rootStateURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("DrumbaState", isDirectory: true)
    }

    private var kitsDirectoryURL: URL {
        rootStateURL.appendingPathComponent("Kits", isDirectory: true)
    }

    private var samplesDirectoryURL: URL {
        rootStateURL.appendingPathComponent("Samples", isDirectory: true)
    }

    private var sessionFileURL: URL {
        rootStateURL.appendingPathComponent("session_state.json")
    }

    private func ensureStorageDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: kitsDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: samplesDirectoryURL, withIntermediateDirectories: true)
    }

    private func sanitizeFileName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let mapped = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let cleaned = String(mapped).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Kit" : cleaned
    }

    private func kitFileURL(for name: String) -> URL {
        kitsDirectoryURL.appendingPathComponent("\(sanitizeFileName(name)).json")
    }

    private func showStatus(_ text: String) {
        statusClearWorkItem?.cancel()
        statusMessage = text
        let work = DispatchWorkItem { [weak self] in
            self?.statusMessage = nil
        }
        statusClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    // MARK: - Default Channel, Engine Setup & Lifecycle Recovery

    private func makeDefaultChannelArray() -> [DrumChannel] {
        return (0..<Self.channelCount).map { i in
            var ch = DrumChannel(
                id: i,
                name: Self.defaultNames[i],
                colorHex: Self.defaultColors[i],
                chokeGroup: (i == 2 || i == 3) ? 2 : (i == 8 ? 1 : nil),
                outputBus: i
            )
            // MAIN slot gets starter hit in L1 (EQ and Pitch start bypassed); A/B/C start empty
            ch.slots[0].layers[0].sampleName = "\(Self.defaultNames[i].replacingOccurrences(of: "/", with: "_"))_Init.wav"
            ch.slots[0].layers[0].syntheticStarterIndex = i
            ch.slots[0].layers[0].isEnabled = true
            return ch
        }
    }

    private func setupChannels() {
        channels = makeDefaultChannelArray()
    }

    private func setupAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try? session.setPreferredSampleRate(Self.sampleRate)
            try? session.setPreferredIOBufferDuration(0.0058) // ~256 frames for tight finger drumming
            try session.setActive(true)
        } catch {
            lastError = "Audio session error: \(error.localizedDescription)"
        }
    }

    private func setupEngine() {
        let mainMixer = engine.mainMixerNode

        // Configure master peak limiter (fast 2ms attack, 40ms decay, 0 dB pre-gain)
        AudioUnitSetParameter(masterLimiter.audioUnit, kLimiterParam_AttackTime, kAudioUnitScope_Global, 0, 0.002, 0)
        AudioUnitSetParameter(masterLimiter.audioUnit, kLimiterParam_DecayTime, kAudioUnitScope_Global, 0, 0.04, 0)
        AudioUnitSetParameter(masterLimiter.audioUnit, kLimiterParam_PreGain, kAudioUnitScope_Global, 0, 0.0, 0)

        engine.attach(masterBusMixer)
        engine.attach(masterLimiter)

        for _ in 0..<Self.channelCount {
            let layerMixer = AVAudioMixerNode()
            let outMixer = AVAudioMixerNode()

            engine.attach(layerMixer)
            engine.attach(outMixer)

            var chains: [LayerNodeChain] = []
            for _ in 0..<Self.layerCount {
                let player = AVAudioPlayerNode()
                let eq = AVAudioUnitEQ(numberOfBands: 3)
                let varispeed = AVAudioUnitVarispeed()

                eq.bypass = true
                varispeed.rate = 1.0
                varispeed.bypass = true

                engine.attach(player)
                engine.attach(eq)
                engine.attach(varispeed)

                engine.connect(player, to: eq, format: canonicalFormat)
                engine.connect(eq, to: varispeed, format: canonicalFormat)
                engine.connect(varispeed, to: layerMixer, format: canonicalFormat)

                chains.append(LayerNodeChain(player: player, eq: eq, varispeed: varispeed))
            }

            engine.connect(layerMixer, to: outMixer, format: canonicalFormat)
            engine.connect(outMixer, to: masterBusMixer, format: canonicalFormat)

            graphs.append(ChannelGraph(layers: chains, layerMixer: layerMixer, outMixer: outMixer))
        }

        // Route masterBusMixer -> masterLimiter -> mainMixerNode (mainMixerNode adapts to any HW sample rate)
        engine.connect(masterBusMixer, to: masterLimiter, format: canonicalFormat)
        engine.connect(masterLimiter, to: mainMixer, format: canonicalFormat)

        applyMixStates()
        startEngineIfNeeded()
    }

    private func populateDefaultStarterBuffers() {
        for i in 0..<Self.channelCount {
            channels[i].slots[0].layers[0].rawBuffer = makeSyntheticSample(for: i, format: canonicalFormat)
            rebuildLayerBufferSync(channelIndex: i, slot: .main, layerIndex: 0)
            syncGraph(for: i, to: .main)
        }
    }

    private func startEngineIfNeeded() {
        guard !engine.isRunning else {
            isReady = true
            return
        }
        do {
            engine.prepare()
            try engine.start()
            isReady = true
        } catch {
            isReady = false
            lastError = "Engine start error: \(error.localizedDescription)"
        }
    }

    private func registerAudioLifecycleObservers() {
        let nc = NotificationCenter.default

        let intObs = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            self?.handleAudioInterruption(note)
        }

        let routeObs = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            self?.recoverEngineAfterRouteOrConfigChange()
        }

        let cfgObs = nc.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            self?.recoverEngineAfterRouteOrConfigChange()
        }

        observers = [intObs, routeObs, cfgObs]
    }

    private func handleAudioInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }

        switch type {
        case .began:
            stopAll()
            engine.pause()
        case .ended:
            try? AVAudioSession.sharedInstance().setActive(true)
            startEngineIfNeeded()
            reinstallCurrentMeterTap()
        @unknown default:
            break
        }
    }

    private func recoverEngineAfterRouteOrConfigChange() {
        stopAll()
        try? AVAudioSession.sharedInstance().setActive(true)
        startEngineIfNeeded()
        syncAllGraphsToGlobalSlot()
        applyMixStates()
        reinstallCurrentMeterTap()
    }

    // MARK: - View Mode & Audition Kit Switching

    func setCenterViewMode(_ mode: CenterViewMode) {
        centerViewMode = mode
        let wantSpectrum = (mode == .preEQ)
        tapQueue.async { [weak self] in
            self?.isSpectrumVisible = wantSpectrum
        }
    }

    func setGlobalAuditionSlot(_ slot: AuditionSlot) {
        guard globalAuditionSlot != slot else { return }
        stopAll()
        globalAuditionSlot = slot
        syncAllGraphsToGlobalSlot()
        showStatus("Kit Slot: \(slot.label)")
        scheduleAutosave()
    }

    func syncAllGraphsToGlobalSlot() {
        for i in 0..<graphs.count {
            syncGraph(for: i, to: globalAuditionSlot)
        }
    }

    func syncGraph(for channelIndex: Int, to slot: AuditionSlot) {
        guard channelIndex >= 0, channelIndex < graphs.count else { return }
        loadedGraphSlot[channelIndex] = slot.rawValue
        for l in 0..<Self.layerCount {
            updateEQNode(for: channelIndex, slot: slot, layerIndex: l)
            updatePitchNode(for: channelIndex, slot: slot, layerIndex: l)
        }
    }

    // MARK: - Audition Manager: Move, Swap, Replace & Clear (Cross-Bank)

    private func relocateSlot(from src: AuditionSlotRef, to dst: AuditionSlotRef, statusText: String) {
        guard src != dst,
              src.channelIndex >= 0, src.channelIndex < channels.count,
              dst.channelIndex >= 0, dst.channelIndex < channels.count else { return }

        stopChannel(src.channelIndex)
        stopChannel(dst.channelIndex)

        var moved = channels[src.channelIndex].slots[src.slot.rawValue]
        moved.roundRobinCursor = 0
        moved.lastTriggeredLayer = nil

        channels[dst.channelIndex].slots[dst.slot.rawValue] = moved
        channels[src.channelIndex].slots[src.slot.rawValue] = .empty()

        syncGraph(for: src.channelIndex, to: globalAuditionSlot)
        syncGraph(for: dst.channelIndex, to: globalAuditionSlot)
        showStatus(statusText)
        scheduleAutosave()
    }

    func moveSlot(from src: AuditionSlotRef, to dst: AuditionSlotRef) {
        relocateSlot(from: src, to: dst, statusText: "Moved \(shortRefLabel(src)) → \(shortRefLabel(dst))")
    }

    func replaceSlot(from src: AuditionSlotRef, to dst: AuditionSlotRef) {
        relocateSlot(from: src, to: dst, statusText: "Replaced \(shortRefLabel(dst)) with \(shortRefLabel(src))")
    }

    func swapSlots(_ a: AuditionSlotRef, _ b: AuditionSlotRef) {
        guard a != b,
              a.channelIndex >= 0, a.channelIndex < channels.count,
              b.channelIndex >= 0, b.channelIndex < channels.count else { return }

        stopChannel(a.channelIndex)
        stopChannel(b.channelIndex)

        var slotA = channels[a.channelIndex].slots[a.slot.rawValue]
        var slotB = channels[b.channelIndex].slots[b.slot.rawValue]
        slotA.roundRobinCursor = 0
        slotA.lastTriggeredLayer = nil
        slotB.roundRobinCursor = 0
        slotB.lastTriggeredLayer = nil

        channels[a.channelIndex].slots[a.slot.rawValue] = slotB
        channels[b.channelIndex].slots[b.slot.rawValue] = slotA

        syncGraph(for: a.channelIndex, to: globalAuditionSlot)
        syncGraph(for: b.channelIndex, to: globalAuditionSlot)
        showStatus("Swapped \(shortRefLabel(a)) ⇄ \(shortRefLabel(b))")
        scheduleAutosave()
    }

    func clearSlot(_ ref: AuditionSlotRef) {
        guard ref.channelIndex >= 0, ref.channelIndex < channels.count else { return }
        stopChannel(ref.channelIndex)
        channels[ref.channelIndex].slots[ref.slot.rawValue] = .empty()
        syncGraph(for: ref.channelIndex, to: globalAuditionSlot)
        showStatus("Cleared \(shortRefLabel(ref))")
        scheduleAutosave()
    }

    func shortRefLabel(_ ref: AuditionSlotRef) -> String {
        guard ref.channelIndex >= 0, ref.channelIndex < channels.count else { return "?" }
        return "CH\(ref.channelIndex + 1) \(channels[ref.channelIndex].name) [\(ref.slot.label)]"
    }

    // MARK: - Copy / Paste (Sound, Settings, Sound + Settings)

    func copyLayer(scope: CopyScope, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }

        let layer = channels[channelIndex].slots[slot.rawValue].layers[layerIndex]
        let label = "CH\(channelIndex + 1) \(slot.label) L\(layerIndex + 1)"

        let soundData = LayerSoundData(
            sampleName: layer.sampleName,
            relativeSampleFile: layer.relativeSampleFile,
            syntheticStarterIndex: layer.syntheticStarterIndex,
            rawBuffer: layer.rawBuffer,
            renderedBuffer: layer.renderedBuffer,
            waveformBins: layer.waveformBins,
            trimStart: layer.trimStart,
            trimEnd: layer.trimEnd,
            reverseEnabled: layer.reverseEnabled,
            loopEnabled: layer.loopEnabled,
            oneShotEnabled: layer.oneShotEnabled
        )

        let settingsData = LayerSettingsData(
            eqEnabled: layer.eqEnabled,
            gainTrimDb: layer.gainTrimDb,
            lowShelfFreq: layer.lowShelfFreq,
            lowShelfGain: layer.lowShelfGain,
            lowShelfHardCut: layer.lowShelfHardCut,
            peakFreq: layer.peakFreq,
            peakGain: layer.peakGain,
            peakQ: layer.peakQ,
            highShelfFreq: layer.highShelfFreq,
            highShelfGain: layer.highShelfGain,
            highShelfHardCut: layer.highShelfHardCut,
            pitchEnabled: layer.pitchEnabled,
            pitchSemitones: layer.pitchSemitones,
            steppedPitch: layer.steppedPitch,
            attackMs: layer.attackMs,
            releaseMs: layer.releaseMs,
            velocityMin: layer.velocityMin,
            velocityMax: layer.velocityMax
        )

        switch scope {
        case .sound:
            clipboard = LayerClipboard(sound: soundData, settings: nil, sourceLabel: label)
            showStatus("Copied Sound (\(label))")
        case .settings:
            clipboard = LayerClipboard(sound: nil, settings: settingsData, sourceLabel: label)
            showStatus("Copied Settings (\(label))")
        case .soundAndSettings:
            clipboard = LayerClipboard(sound: soundData, settings: settingsData, sourceLabel: label)
            showStatus("Copied Sound + Settings (\(label))")
        }
    }

    func pasteLayer(scope: CopyScope, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }

        var applied = false
        let sIdx = slot.rawValue

        if (scope == .sound || scope == .soundAndSettings), let s = clipboard.sound {
            channels[channelIndex].slots[sIdx].layers[layerIndex].sampleName = s.sampleName
            channels[channelIndex].slots[sIdx].layers[layerIndex].relativeSampleFile = s.relativeSampleFile
            channels[channelIndex].slots[sIdx].layers[layerIndex].syntheticStarterIndex = s.syntheticStarterIndex
            channels[channelIndex].slots[sIdx].layers[layerIndex].rawBuffer = s.rawBuffer
            channels[channelIndex].slots[sIdx].layers[layerIndex].waveformBins = s.waveformBins
            channels[channelIndex].slots[sIdx].layers[layerIndex].trimStart = s.trimStart
            channels[channelIndex].slots[sIdx].layers[layerIndex].trimEnd = s.trimEnd
            channels[channelIndex].slots[sIdx].layers[layerIndex].reverseEnabled = s.reverseEnabled
            channels[channelIndex].slots[sIdx].layers[layerIndex].loopEnabled = s.loopEnabled
            channels[channelIndex].slots[sIdx].layers[layerIndex].oneShotEnabled = s.oneShotEnabled
            channels[channelIndex].slots[sIdx].layers[layerIndex].isEnabled = (s.rawBuffer != nil)
            applied = true
        }

        if (scope == .settings || scope == .soundAndSettings), let cfg = clipboard.settings {
            channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = cfg.eqEnabled
            channels[channelIndex].slots[sIdx].layers[layerIndex].gainTrimDb = cfg.gainTrimDb
            channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfFreq = cfg.lowShelfFreq
            channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfGain = cfg.lowShelfGain
            channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfHardCut = cfg.lowShelfHardCut
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakFreq = cfg.peakFreq
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakGain = cfg.peakGain
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakQ = cfg.peakQ
            channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfFreq = cfg.highShelfFreq
            channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfGain = cfg.highShelfGain
            channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfHardCut = cfg.highShelfHardCut
            channels[channelIndex].slots[sIdx].layers[layerIndex].pitchEnabled = cfg.pitchEnabled
            channels[channelIndex].slots[sIdx].layers[layerIndex].pitchSemitones = cfg.pitchSemitones
            channels[channelIndex].slots[sIdx].layers[layerIndex].steppedPitch = cfg.steppedPitch
            if !channels[channelIndex].envelopeLocked || scope == .settings {
                channels[channelIndex].slots[sIdx].layers[layerIndex].attackMs = cfg.attackMs
                channels[channelIndex].slots[sIdx].layers[layerIndex].releaseMs = cfg.releaseMs
            }
            channels[channelIndex].slots[sIdx].layers[layerIndex].velocityMin = cfg.velocityMin
            channels[channelIndex].slots[sIdx].layers[layerIndex].velocityMax = cfg.velocityMax
            applied = true
        }

        guard applied else { return }

        if channels[channelIndex].slots[sIdx].layers[layerIndex].rawBuffer != nil {
            scheduleLayerBufferRebuild(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        } else {
            channels[channelIndex].slots[sIdx].layers[layerIndex].renderedBuffer = nil
            channels[channelIndex].slots[sIdx].layers[layerIndex].waveformBins = []
        }

        if loadedGraphSlot[channelIndex] == sIdx {
            updateEQNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
            updatePitchNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
        }

        let target = "CH\(channelIndex + 1) \(slot.label) L\(layerIndex + 1)"
        switch scope {
        case .sound: showStatus("Pasted Sound → \(target)")
        case .settings: showStatus("Pasted Settings → \(target)")
        case .soundAndSettings: showStatus("Pasted Sound + Settings → \(target)")
        }
        scheduleAutosave()
    }

    func clearClipboard() {
        clipboard = LayerClipboard()
        showStatus("Clipboard Cleared")
    }

    // MARK: - Save / Load / Async Session Persistence

    func buildKitState(name: String? = nil) -> KitState {
        KitState(
            schemaVersion: 3,
            kitName: name ?? currentKitName,
            savedAt: Date(),
            bpm: bpm,
            selectedChannelId: selectedChannelId,
            selectedBank: selectedBank,
            globalAuditionSlot: globalAuditionSlot,
            channels: channels.map { ChannelState(from: $0) }
        )
    }

    private static func encodeKitState(_ state: KitState) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(state)
    }

    func scheduleAutosave() {
        guard !isRestoringState else { return }
        autosaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.writeSessionFileAsync()
        }
        autosaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func saveSessionNow() {
        autosaveWorkItem?.cancel()
        let snapshot = buildKitState()
        let url = sessionFileURL
        let kitsDir = kitsDirectoryURL
        let samplesDir = samplesDirectoryURL

        // Synchronous flush on ioQueue ensures persistence before iOS suspends
        ioQueue.sync {
            let fm = FileManager.default
            try? fm.createDirectory(at: kitsDir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: samplesDir, withIntermediateDirectories: true)
            guard let data = Self.encodeKitState(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    private func writeSessionFileAsync() {
        let snapshot = buildKitState()
        let url = sessionFileURL
        let kitsDir = kitsDirectoryURL
        let samplesDir = samplesDirectoryURL

        ioQueue.async { [weak self] in
            let fm = FileManager.default
            try? fm.createDirectory(at: kitsDir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: samplesDir, withIntermediateDirectories: true)
            guard let data = Self.encodeKitState(snapshot) else { return }
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                DispatchQueue.main.async {
                    self?.lastError = "Session save error: \(error.localizedDescription)"
                }
            }
        }
    }

    func refreshSavedKitList() {
        ensureStorageDirectories()
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: kitsDirectoryURL,
            includingPropertiesForKeys: nil
        ) else {
            savedKitNames = []
            return
        }
        savedKitNames = urls
            .filter { $0.pathExtension.lowercased() == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func saveKit(named rawName: String) {
        let cleanName = sanitizeFileName(rawName)
        let snapshot = buildKitState(name: cleanName)
        let targetURL = kitFileURL(for: cleanName)
        let sessionURL = sessionFileURL
        let kitsDir = kitsDirectoryURL
        let samplesDir = samplesDirectoryURL

        ioQueue.async { [weak self] in
            let fm = FileManager.default
            try? fm.createDirectory(at: kitsDir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: samplesDir, withIntermediateDirectories: true)
            guard let data = Self.encodeKitState(snapshot) else {
                DispatchQueue.main.async { self?.lastError = "Failed to encode kit '\(cleanName)'." }
                return
            }
            do {
                try data.write(to: targetURL, options: .atomic)
                try? data.write(to: sessionURL, options: .atomic)
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.currentKitName = cleanName
                    self.refreshSavedKitList()
                    self.lastError = nil
                    self.showStatus("Saved '\(cleanName)'")
                }
            } catch {
                DispatchQueue.main.async {
                    self?.lastError = "Kit save error: \(error.localizedDescription)"
                }
            }
        }
    }

    func loadKit(named name: String) {
        let url = kitFileURL(for: name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            lastError = "Kit '\(name)' not found."
            return
        }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let state = try decoder.decode(KitState.self, from: data)
            applyKitState(state)
            writeSessionFileAsync()
            showStatus("Loaded '\(state.kitName)'")
        } catch {
            lastError = "Kit load error: \(error.localizedDescription)"
        }
    }

    func deleteKit(named name: String) {
        let url = kitFileURL(for: name)
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            refreshSavedKitList()
            showStatus("Deleted '\(name)'")
        } catch {
            lastError = "Delete error: \(error.localizedDescription)"
        }
    }

    func resetToInitKit() {
        stopAll()
        isRestoringState = true
        defer { isRestoringState = false }

        channels = makeDefaultChannelArray()
        currentKitName = "SONG KIT"
        bpm = 133.0
        selectedBank = 0
        selectedChannelId = 0
        globalAuditionSlot = .main

        populateDefaultStarterBuffers()
        applyMixStates()
        installMeterTap(on: 0)
        writeSessionFileAsync()
        lastError = nil
        showStatus("Reset to Init Kit")
    }

    @discardableResult
    private func restoreLastSessionIfAvailable() -> Bool {
        guard FileManager.default.fileExists(atPath: sessionFileURL.path) else { return false }
        do {
            let data = try Data(contentsOf: sessionFileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let state = try decoder.decode(KitState.self, from: data)
            applyKitState(state)
            return true
        } catch {
            lastError = "Session restore error: \(error.localizedDescription)"
            return false
        }
    }

    func applyKitState(_ state: KitState) {
        stopAll()
        isRestoringState = true
        defer { isRestoringState = false }

        var missingFiles: [String] = []
        var rebuilt = makeDefaultChannelArray()

        for savedCh in state.channels {
            let chIdx = savedCh.id
            guard chIdx >= 0, chIdx < Self.channelCount else { continue }

            rebuilt[chIdx].name = savedCh.name
            rebuilt[chIdx].chokeGroup = savedCh.chokeGroup
            rebuilt[chIdx].outputBus = min(max(savedCh.outputBus, 0), Self.channelCount - 1)
            rebuilt[chIdx].volume = min(max(savedCh.volume, 0.0), 1.0)
            rebuilt[chIdx].pan = min(max(savedCh.pan, -1.0), 1.0)
            rebuilt[chIdx].isMuted = savedCh.isMuted
            rebuilt[chIdx].isSoloed = savedCh.isSoloed
            rebuilt[chIdx].envelopeLocked = savedCh.envelopeLocked

            for sIdx in 0..<AuditionSlot.allCases.count {
                guard sIdx < savedCh.auditionSlots.count else {
                    rebuilt[chIdx].slots[sIdx] = .empty()
                    continue
                }
                let savedSlot = savedCh.auditionSlots[sIdx]
                var slotData = AuditionSlotData.empty()
                slotData.activeLayerIndex = min(max(savedSlot.activeLayerIndex, -1), Self.layerCount - 1)
                slotData.editLayerIndex = min(max(savedSlot.editLayerIndex, 0), Self.layerCount - 1)
                slotData.layerPlayMode = savedSlot.layerPlayMode
                slotData.autoSplitVelocity = savedSlot.autoSplitVelocity
                slotData.velocityToVolume = savedSlot.velocityToVolume
                slotData.testVelocity = min(max(savedSlot.testVelocity, 1), 127)
                slotData.monoRetrigger = savedSlot.monoRetrigger

                for lIdx in 0..<Self.layerCount {
                    guard lIdx < savedSlot.layers.count else { continue }
                    let s = savedSlot.layers[lIdx]
                    var layer = ChannelLayer()
                    layer.sampleName = s.sampleName
                    layer.relativeSampleFile = s.relativeSampleFile
                    layer.syntheticStarterIndex = s.syntheticStarterIndex ?? (s.isSyntheticStarter ? chIdx : nil)
                    layer.isEnabled = s.isEnabled
                    layer.eqEnabled = s.eqEnabled
                    layer.pitchEnabled = s.pitchEnabled
                    layer.trimStart = min(max(s.trimStart, 0.0), 0.97)
                    layer.trimEnd = min(max(s.trimEnd, layer.trimStart + 0.03), 1.0)
                    layer.loopEnabled = s.loopEnabled
                    layer.reverseEnabled = s.reverseEnabled
                    layer.gainTrimDb = min(max(s.gainTrimDb, -24.0), 12.0)
                    layer.pitchSemitones = min(max(s.pitchSemitones, -12.0), 12.0)
                    layer.steppedPitch = s.steppedPitch
                    layer.oneShotEnabled = s.oneShotEnabled
                    layer.velocityMin = min(max(s.velocityMin, 1), 127)
                    layer.velocityMax = min(max(s.velocityMax, layer.velocityMin), 127)
                    layer.lowShelfFreq = min(max(s.lowShelfFreq, 20.0), 600.0)
                    layer.lowShelfGain = min(max(s.lowShelfGain, -24.0), 12.0)
                    layer.lowShelfHardCut = s.lowShelfHardCut
                    layer.peakFreq = min(max(s.peakFreq, 120.0), 12000.0)
                    layer.peakGain = min(max(s.peakGain, -24.0), 12.0)
                    layer.peakQ = min(max(s.peakQ, 0.3), 4.0)
                    layer.highShelfFreq = min(max(s.highShelfFreq, 2000.0), 18000.0)
                    layer.highShelfGain = min(max(s.highShelfGain, -24.0), 12.0)
                    layer.highShelfHardCut = s.highShelfHardCut
                    layer.attackMs = min(max(s.attackMs, 0.0), 500.0)

                    if state.schemaVersion < 3 && s.releaseMs >= 1995.0 {
                        layer.releaseMs = ChannelLayer.fullReleaseSentinelMs
                    } else {
                        layer.releaseMs = min(max(s.releaseMs, 5.0), ChannelLayer.fullReleaseSentinelMs)
                    }

                    if let rel = s.relativeSampleFile {
                        let sampleURL = samplesDirectoryURL.appendingPathComponent(rel)
                        if let buf = readAndConvertAudioFile(at: sampleURL) {
                            layer.rawBuffer = buf
                        } else {
                            missingFiles.append(s.sampleName)
                            layer.isEnabled = false
                            layer.eqEnabled = false
                            layer.pitchEnabled = false
                        }
                    } else if let starterIdx = layer.syntheticStarterIndex {
                        layer.rawBuffer = makeSyntheticSample(for: starterIdx, format: canonicalFormat)
                    }

                    if layer.rawBuffer == nil {
                        layer.isEnabled = false
                    }

                    slotData.layers[lIdx] = layer
                }

                rebuilt[chIdx].slots[sIdx] = slotData
            }
        }

        channels = rebuilt
        currentKitName = state.kitName
        bpm = max(40.0, min(300.0, state.bpm))
        selectedBank = min(max(state.selectedBank, 0), 1)
        selectedChannelId = min(max(state.selectedChannelId, 0), Self.channelCount - 1)
        globalAuditionSlot = state.globalAuditionSlot

        for i in 0..<Self.channelCount {
            for slot in AuditionSlot.allCases {
                for l in 0..<Self.layerCount {
                    if channels[i].slots[slot.rawValue].layers[l].rawBuffer != nil {
                        rebuildLayerBufferSync(channelIndex: i, slot: slot, layerIndex: l)
                    }
                }
            }
            syncGraph(for: i, to: globalAuditionSlot)
        }

        applyMixStates()
        installMeterTap(on: selectedChannelId)

        if !missingFiles.isEmpty {
            lastError = "Missing sample(s): \(missingFiles.prefix(2).joined(separator: ", "))"
        } else {
            lastError = nil
        }
    }

    // MARK: - Selection, Bypass & Layer Controls

    func selectChannel(_ idx: Int) {
        guard idx >= 0, idx < channels.count else { return }
        selectedChannelId = idx
        installMeterTap(on: idx)
        scheduleAutosave()
    }

    func selectLayerButton(_ index: Int, for channelIndex: Int, slot: AuditionSlot? = nil) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        let sIdx = (slot ?? globalAuditionSlot).rawValue
        channels[channelIndex].slots[sIdx].activeLayerIndex = index
        if index >= 0 && index < Self.layerCount {
            channels[channelIndex].slots[sIdx].editLayerIndex = index
        }
        scheduleAutosave()
    }

    func toggleLayerEnabled(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        channels[channelIndex].slots[sIdx].layers[layerIndex].isEnabled.toggle()
        if !channels[channelIndex].slots[sIdx].layers[layerIndex].isEnabled && loadedGraphSlot[channelIndex] == sIdx {
            graphs[channelIndex].layers[layerIndex].player.stop()
        }
        if loadedGraphSlot[channelIndex] == sIdx {
            updateEQNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
            updatePitchNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
        }
        scheduleAutosave()
    }

    func setEQEnabled(_ enabled: Bool, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].eqEnabled = enabled
        if loadedGraphSlot[channelIndex] == slot.rawValue {
            updateEQNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
        }
        scheduleAutosave()
    }

    func setPitchEnabled(_ enabled: Bool, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].pitchEnabled = enabled
        if loadedGraphSlot[channelIndex] == slot.rawValue {
            updatePitchNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
        }
        scheduleAutosave()
    }

    func setLayerPlayMode(_ mode: LayerPlayMode, for channelIndex: Int, slot: AuditionSlot? = nil) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        let sIdx = (slot ?? globalAuditionSlot).rawValue
        channels[channelIndex].slots[sIdx].layerPlayMode = mode
        channels[channelIndex].slots[sIdx].activeLayerIndex = -1
        channels[channelIndex].slots[sIdx].roundRobinCursor = 0
        channels[channelIndex].slots[sIdx].lastTriggeredLayer = nil
        scheduleAutosave()
    }

    func resetRoundRobin(for channelIndex: Int, slot: AuditionSlot? = nil) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        let sIdx = (slot ?? globalAuditionSlot).rawValue
        channels[channelIndex].slots[sIdx].roundRobinCursor = 0
        channels[channelIndex].slots[sIdx].lastTriggeredLayer = nil
    }

    func clearLayer(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        if loadedGraphSlot[channelIndex] == sIdx {
            graphs[channelIndex].layers[layerIndex].player.stop()
        }
        let defaultZones: [(Int, Int)] = [(1, 32), (33, 64), (65, 96), (97, 127)]
        var empty = ChannelLayer()
        empty.velocityMin = defaultZones[layerIndex].0
        empty.velocityMax = defaultZones[layerIndex].1
        channels[channelIndex].slots[sIdx].layers[layerIndex] = empty
        channels[channelIndex].slots[sIdx].roundRobinCursor = 0
        if channels[channelIndex].slots[sIdx].lastTriggeredLayer == layerIndex {
            channels[channelIndex].slots[sIdx].lastTriggeredLayer = nil
        }
        if loadedGraphSlot[channelIndex] == sIdx {
            updateEQNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
            updatePitchNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
        }
        scheduleAutosave()
    }

    func activeLayerIndices(for channelIndex: Int, slot: AuditionSlot) -> [Int] {
        guard channelIndex >= 0, channelIndex < channels.count else { return [] }
        let s = channels[channelIndex].slots[slot.rawValue]
        return (0..<Self.layerCount).filter {
            let l = s.layers[$0]
            return l.isEnabled && l.renderedBuffer != nil
        }
    }

    private func resolveLayersToTrigger(channelIndex: Int, slot: AuditionSlot, velocity: Float) -> [Int] {
        let sIdx = slot.rawValue
        let slotData = channels[channelIndex].slots[sIdx]

        if slotData.activeLayerIndex >= 0 && slotData.activeLayerIndex < Self.layerCount {
            let l = slotData.layers[slotData.activeLayerIndex]
            if l.isEnabled && l.renderedBuffer != nil {
                return [slotData.activeLayerIndex]
            }
            if slot != globalAuditionSlot, let primary = slotData.primaryLayerIndex,
               slotData.layers[primary].isEnabled, slotData.layers[primary].renderedBuffer != nil {
                return [primary]
            }
            return []
        }

        let active = activeLayerIndices(for: channelIndex, slot: slot)
        guard !active.isEmpty else { return [] }

        switch slotData.layerPlayMode {
        case .stack:
            return active

        case .cycle:
            let pickIndex = slotData.roundRobinCursor % active.count
            let chosenLayer = active[pickIndex]
            channels[channelIndex].slots[sIdx].roundRobinCursor = (pickIndex + 1) % active.count
            return [chosenLayer]

        case .random:
            if let chosen = active.randomElement() {
                return [chosen]
            }
            return []

        case .randomNoRepeat:
            let pool: [Int]
            if active.count > 1, let last = slotData.lastTriggeredLayer {
                let filtered = active.filter { $0 != last }
                pool = filtered.isEmpty ? active : filtered
            } else {
                pool = active
            }
            if let chosen = pool.randomElement() {
                return [chosen]
            }
            return []

        case .velocity:
            if slotData.autoSplitVelocity {
                let bucket = min(active.count - 1, max(0, Int(velocity * Float(active.count))))
                return [active[bucket]]
            } else {
                let midiVel = max(1, min(127, Int(round(velocity * 127.0))))
                return active.filter { idx in
                    let l = slotData.layers[idx]
                    return midiVel >= l.velocityMin && midiVel <= l.velocityMax
                }
            }
        }
    }

    // MARK: - Zero-Allocation Live Tap & FFT Spectrum (Channel Sum)

    private func installMeterTap(on channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < graphs.count else { return }

        tapQueue.async { [weak self] in
            guard let self = self else { return }
            if self.tappedChannelIndex == channelIndex { return }

            if let old = self.tappedChannelIndex, old < self.graphs.count {
                self.graphs[old].outMixer.removeTap(onBus: 0)
            }

            // Reset decay state immediately so switching lanes leaves no ghost meter
            self.smoothedMeter = 0.0
            for i in 0..<self.smoothedBars.count { self.smoothedBars[i] = 0.0 }
            let zeros = self.smoothedBars
            DispatchQueue.main.async { [weak self] in
                self?.meters.level = 0.0
                self?.meters.spectrumBars = zeros
            }

            let targetMixer = self.graphs[channelIndex].outMixer
            targetMixer.removeTap(onBus: 0)
            targetMixer.installTap(
                onBus: 0,
                bufferSize: AVAudioFrameCount(Self.fftSize),
                format: nil
            ) { [weak self] buffer, _ in
                self?.tapQueue.async {
                    self?.processTapBufferOnTapQueue(buffer)
                }
            }
            self.tappedChannelIndex = channelIndex
        }
    }

    private func reinstallCurrentMeterTap() {
        let target = selectedChannelId
        tapQueue.async { [weak self] in
            guard let self = self else { return }
            if let old = self.tappedChannelIndex, old < self.graphs.count {
                self.graphs[old].outMixer.removeTap(onBus: 0)
            }
            self.tappedChannelIndex = nil
            DispatchQueue.main.async { [weak self] in
                self?.installMeterTap(on: target)
            }
        }
    }

    private func processTapBufferOnTapQueue(_ buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData else { return }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return }

        let ch0 = channelData[0]
        let hasCh1 = buffer.format.channelCount > 1
        let ch1 = hasCh1 ? channelData[1] : ch0

        // Scan ENTIRE delivered tap buffer so fast hits inside ~100ms chunks never miss the meter
        var maxAbs: Float = 0.0
        var maxIdx: Int = 0
        var sumSq: Float = 0.0
        for i in 0..<frameCount {
            let s = 0.5 * (ch0[i] + ch1[i])
            let a = abs(s)
            if a > maxAbs {
                maxAbs = a
                maxIdx = i
            }
            sumSq += s * s
        }

        let rms = sqrt(sumSq / Float(frameCount))
        // Blend peak & RMS so crisp drum transients read punchy on the LED bar
        let levelMetric = max(rms * 1.4, maxAbs * 0.78)
        let db = 20.0 * log10(max(levelMetric, 1e-5))
        let normMeter = min(1.0, max(0.0, (db + 54.0) / 54.0))

        if normMeter > smoothedMeter {
            smoothedMeter = normMeter
        } else {
            smoothedMeter = smoothedMeter * 0.78 + normMeter * 0.22
        }

        let meterOut = smoothedMeter

        // Skip FFT completely when Waveform view is shown
        guard isSpectrumVisible, let setup = fftSetup else {
            DispatchQueue.main.async { [weak self] in
                self?.meters.level = meterOut
            }
            return
        }

        // Center 1024-sample FFT window around the loudest transient in the delivered buffer
        let winStart = max(0, min(frameCount - Self.fftSize, maxIdx - (Self.fftSize / 4)))
        let copyCount = min(Self.fftSize, frameCount - winStart)
        for i in 0..<copyCount {
            tapMono[i] = 0.5 * (ch0[winStart + i] + ch1[winStart + i])
        }
        if copyCount < Self.fftSize {
            for i in copyCount..<Self.fftSize { tapMono[i] = 0.0 }
        }

        let halfSize = Self.fftSize / 2
        vDSP_vmul(tapMono, 1, hannWindow, 1, &tapWindowed, 1, vDSP_Length(Self.fftSize))

        tapWindowed.withUnsafeBufferPointer { winPtr in
            guard let base = winPtr.baseAddress else { return }
            base.withMemoryRebound(to: DSPComplex.self, capacity: halfSize) { complexPtr in
                tapReal.withUnsafeMutableBufferPointer { realPtr in
                    tapImag.withUnsafeMutableBufferPointer { imagPtr in
                        guard let rBase = realPtr.baseAddress, let iBase = imagPtr.baseAddress else { return }
                        var split = DSPSplitComplex(realp: rBase, imagp: iBase)
                        vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(halfSize))
                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                        vDSP_zvmags(&split, 1, &tapMagnitudes, 1, vDSP_Length(halfSize))
                    }
                }
            }
        }

        let scale: Float = 4.0 / Float(Self.fftSize * Self.fftSize)
        let sr = Float(buffer.format.sampleRate > 0 ? buffer.format.sampleRate : Self.sampleRate)
        let nyquist = sr * 0.5
        let minHz: Float = 25.0
        let maxHz: Float = min(20000.0, nyquist)

        for bar in 0..<Self.spectrumBarCount {
            let t0 = Float(bar) / Float(Self.spectrumBarCount)
            let t1 = Float(bar + 1) / Float(Self.spectrumBarCount)
            let f0 = minHz * pow(maxHz / minHz, t0)
            let f1 = minHz * pow(maxHz / minHz, t1)

            let idx0 = max(1, min(halfSize - 1, Int(f0 / nyquist * Float(halfSize))))
            let idx1 = max(idx0 + 1, min(halfSize, Int(ceil(f1 / nyquist * Float(halfSize)))))

            var peakMag: Float = 0.0
            for idx in idx0..<idx1 {
                let p = tapMagnitudes[idx] * scale
                if p > peakMag { peakMag = p }
            }
            let barDb = 10.0 * log10(max(peakMag, 1e-9))
            let normBar = min(1.0, max(0.0, (barDb + 68.0) / 62.0))

            if normBar > smoothedBars[bar] {
                smoothedBars[bar] = normBar
            } else {
                smoothedBars[bar] = smoothedBars[bar] * 0.76 + normBar * 0.24
            }
        }

        let barsOut = smoothedBars
        DispatchQueue.main.async { [weak self] in
            self?.meters.level = meterOut
            self?.meters.spectrumBars = barsOut
        }
    }

    // MARK: - Triggering, Sample-Accurate Stacking & Choke Groups

    func triggerChannel(_ channelIndex: Int, velocity: Float? = nil, slotOverride: AuditionSlot? = nil) {
        guard channelIndex >= 0, channelIndex < graphs.count else { return }

        if !engine.isRunning {
            startEngineIfNeeded()
        }

        let slot = slotOverride ?? globalAuditionSlot
        let sIdx = slot.rawValue
        let ch = channels[channelIndex]
        let slotData = ch.slots[sIdx]
        let clampedVel = min(max(velocity ?? (Float(slotData.testVelocity) / 127.0), 0.0), 1.0)
        let midiVel = max(1, min(127, Int(round(clampedVel * 127.0))))

        if slotOverride == nil, let group = ch.chokeGroup {
            for other in channels where other.chokeGroup == group && other.id != channelIndex {
                stopChannel(other.id)
            }
        }

        if loadedGraphSlot[channelIndex] != sIdx {
            stopChannel(channelIndex)
            syncGraph(for: channelIndex, to: slot)
        }

        let targets = resolveLayersToTrigger(channelIndex: channelIndex, slot: slot, velocity: clampedVel)
        channels[channelIndex].slots[sIdx].lastVelocity = midiVel

        guard !targets.isEmpty else { return }

        let graph = graphs[channelIndex]
        if slotData.monoRetrigger {
            for chain in graph.layers { chain.player.stop() }
        } else {
            for lIdx in targets { graph.layers[lIdx].player.stop() }
        }

        // Musical squared velocity curve for natural ghost notes & dynamics
        let velGain = slotData.velocityToVolume ? max(0.04, pow(clampedVel, 1.8)) : 1.0

        // Lock stacked multi-layer hits to a shared future timestamp (~1.5ms ahead) to avoid phase drift
        let sharedStartTime: AVAudioTime? = (targets.count > 1) ? futureAudioTime(offsetMs: 1.5) : nil

        for lIdx in targets {
            let layer = channels[channelIndex].slots[sIdx].layers[lIdx]
            guard layer.isEnabled, let buf = layer.renderedBuffer else { continue }
            let player = graph.layers[lIdx].player
            player.volume = velGain
            let opts: AVAudioPlayerNodeBufferOptions = layer.loopEnabled ? [.interrupts, .loops] : [.interrupts]
            player.scheduleBuffer(buf, at: nil, options: opts, completionHandler: nil)
            player.play(at: sharedStartTime)
        }

        channels[channelIndex].slots[sIdx].lastTriggeredLayer = targets.last

        if slotOverride != nil {
            auditionFlashToken += 1
            let token = auditionFlashToken
            auditionFlash = AuditionSlotRef(channelIndex: channelIndex, slot: slot)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                guard let self = self, self.auditionFlashToken == token else { return }
                self.auditionFlash = nil
            }
        }

        let token = (flashTokens[channelIndex] ?? 0) + 1
        flashTokens[channelIndex] = token
        activePads.insert(channelIndex)
        activeLayerFlash[channelIndex] = Set(targets)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            guard let self = self, self.flashTokens[channelIndex] == token else { return }
            self.activePads.remove(channelIndex)
            self.activeLayerFlash[channelIndex] = nil
        }
    }

    func stopChannel(_ channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < graphs.count else { return }
        for chain in graphs[channelIndex].layers {
            chain.player.stop()
        }
    }

    func stopAll() {
        for i in 0..<graphs.count {
            stopChannel(i)
        }
    }

    // MARK: - Per-Layer DSP Parameters (Gain Trim Decoupled From EQ Bypass)

    func updateEQNode(for channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < graphs.count,
              layerIndex >= 0, layerIndex < Self.layerCount,
              loadedGraphSlot[channelIndex] == slot.rawValue else { return }

        let eq = graphs[channelIndex].layers[layerIndex].eq
        let layer = channels[channelIndex].slots[slot.rawValue].layers[layerIndex]

        guard layer.isEnabled else {
            eq.bypass = true
            return
        }

        let clampedGain = min(max(layer.gainTrimDb, -24.0), 12.0)
        eq.globalGain = clampedGain
        let gainActive = abs(clampedGain) >= 0.05

        let b0 = eq.bands[0]
        let b1 = eq.bands[1]
        let b2 = eq.bands[2]

        if layer.eqEnabled {
            b0.frequency = min(max(layer.lowShelfFreq, 20.0), 20000.0)
            if layer.lowShelfHardCut || layer.lowShelfGain <= -23.5 {
                b0.filterType = .highPass
                b0.bypass = false
            } else {
                b0.filterType = .lowShelf
                b0.gain = layer.lowShelfGain
                b0.bypass = abs(layer.lowShelfGain) < 0.1
            }

            b1.filterType = .parametric
            b1.frequency = min(max(layer.peakFreq, 20.0), 20000.0)
            b1.bandwidth = Self.octaveBandwidth(forQ: layer.peakQ)
            b1.gain = layer.peakGain
            b1.bypass = abs(layer.peakGain) < 0.1

            b2.frequency = min(max(layer.highShelfFreq, 20.0), 20000.0)
            if layer.highShelfHardCut || layer.highShelfGain <= -23.5 {
                b2.filterType = .lowPass
                b2.bypass = false
            } else {
                b2.filterType = .highShelf
                b2.gain = layer.highShelfGain
                b2.bypass = abs(layer.highShelfGain) < 0.1
            }
        } else {
            // Bypass only the 3 EQ bands while keeping L# GAIN TRIM intact
            b0.bypass = true
            b1.bypass = true
            b2.bypass = true
        }

        eq.bypass = b0.bypass && b1.bypass && b2.bypass && !gainActive
    }

    func updatePitchNode(for channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < graphs.count,
              layerIndex >= 0, layerIndex < Self.layerCount,
              loadedGraphSlot[channelIndex] == slot.rawValue else { return }

        let varispeed = graphs[channelIndex].layers[layerIndex].varispeed
        let layer = channels[channelIndex].slots[slot.rawValue].layers[layerIndex]

        guard layer.isEnabled && layer.pitchEnabled && abs(layer.pitchSemitones) >= 0.01 else {
            varispeed.rate = 1.0
            varispeed.bypass = true
            return
        }

        let ratio = pow(2.0, layer.pitchSemitones / 12.0)
        varispeed.rate = min(max(ratio, 0.25), 4.0)
        varispeed.bypass = false
    }

    func applyMixStates() {
        let anySolo = channels.contains(where: { $0.isSoloed })
        for i in 0..<min(channels.count, graphs.count) {
            let ch = channels[i]
            let audible = anySolo ? (ch.isSoloed && !ch.isMuted) : !ch.isMuted
            graphs[i].outMixer.outputVolume = audible ? Self.faderGain(for: ch.volume) : 0.0
            graphs[i].outMixer.pan = min(max(ch.pan, -1.0), 1.0)
        }
    }

    // MARK: - Background vDSP Trim, Reverse & One-Shot AR Rendering

    private static func computeWaveformBins(from buffer: AVAudioPCMBuffer?, binCount: Int) -> [Float] {
        guard let buffer = buffer,
              let data = buffer.floatChannelData?[0],
              buffer.frameLength > 0 else { return [] }

        let total = Int(buffer.frameLength)
        let samplesPerBin = max(1, total / binCount)
        var result: [Float] = []
        result.reserveCapacity(binCount)

        for i in 0..<binCount {
            let start = i * samplesPerBin
            let end = min(total, start + samplesPerBin)
            var peak: Float = 0.0
            if start < end {
                vDSP_maxmgv(data.advanced(by: start), 1, &peak, vDSP_Length(end - start))
            }
            result.append(min(1.0, peak))
        }
        return result
    }

    private static func renderBuffer(
        raw: AVAudioPCMBuffer,
        format: AVAudioFormat,
        trimStart: Double,
        trimEnd: Double,
        attackMs: Double,
        releaseMs: Double,
        reverseEnabled: Bool,
        pitchRatio: Double
    ) -> AVAudioPCMBuffer? {
        guard let srcData = raw.floatChannelData else { return nil }
        let totalFrames = Int(raw.frameLength)
        guard totalFrames > 2 else { return raw }

        let startFrame = min(max(Int(trimStart * Double(totalFrames)), 0), totalFrames - 2)
        let endFrame = min(max(Int(trimEnd * Double(totalFrames)), startFrame + 2), totalFrames)
        let outFrames = endFrame - startFrame

        guard let out = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(outFrames)
        ), let dstData = out.floatChannelData else {
            return nil
        }
        out.frameLength = AVAudioFrameCount(outFrames)

        let sr = format.sampleRate
        let srcChCount = Int(raw.format.channelCount)
        let dstL = dstData[0]
        let dstR = dstData[1]

        // 1. Copy (or reverse-copy) trimmed region into stereo buffer
        if reverseEnabled {
            for i in 0..<outFrames {
                let srcIdx = endFrame - 1 - i
                dstL[i] = srcData[0][srcIdx]
                dstR[i] = srcChCount > 1 ? srcData[1][srcIdx] : srcData[0][srcIdx]
            }
        } else {
            let byteCount = outFrames * MemoryLayout<Float>.stride
            memcpy(dstL, srcData[0].advanced(by: startFrame), byteCount)
            if srcChCount > 1 {
                memcpy(dstR, srcData[1].advanced(by: startFrame), byteCount)
            } else {
                memcpy(dstR, srcData[0].advanced(by: startFrame), byteCount)
            }
        }

        // 2. Attack ramp: 0ms at trimStart==0 preserves full drum punch; 0.4ms de-click only when cutting mid-wave
        let declickScale = max(1.0, pitchRatio)
        let minAttackFrames = (startFrame > 0 || reverseEnabled) ? Int(sr * 0.0004 * declickScale) : 0
        let attackFrames = min(outFrames, max(minAttackFrames, Int((attackMs / 1000.0) * sr)))

        if attackFrames > 1 {
            var env = [Float](repeating: 0.0, count: attackFrames)
            var startVal: Float = 0.0
            var stepVal: Float = 1.0 / Float(attackFrames)
            vDSP_vramp(&startVal, &stepVal, &env, 1, vDSP_Length(attackFrames))
            vDSP_vmul(dstL, 1, env, 1, dstL, 1, vDSP_Length(attackFrames))
            vDSP_vmul(dstR, 1, env, 1, dstR, 1, vDSP_Length(attackFrames))
        }

        // 3. One-Shot Release tail (capped to trimmed sample length so it rolls back directly from END)
        if releaseMs < (ChannelLayer.fullReleaseSentinelMs - 5.0) {
            let relStart = min(attackFrames, outFrames)
            let availableRelFrames = max(0, outFrames - relStart)
            let relFrames = min(max(16, availableRelFrames), max(16, Int((releaseMs / 1000.0) * sr)))
            let activeRel = min(relFrames, availableRelFrames)

            if activeRel > 1 {
                var env = [Float](repeating: 0.0, count: activeRel)
                let denom = Float(max(1, relFrames - 1))
                for i in 0..<activeRel {
                    let p = Float(i) / denom
                    env[i] = pow(max(0.0, 1.0 - p), 2.2)
                }
                vDSP_vmul(dstL.advanced(by: relStart), 1, env, 1, dstL.advanced(by: relStart), 1, vDSP_Length(activeRel))
                vDSP_vmul(dstR.advanced(by: relStart), 1, env, 1, dstR.advanced(by: relStart), 1, vDSP_Length(activeRel))
            }

            // Trim buffer cleanly at end of release tail instead of playing trailing silence
            let tailEnd = min(outFrames, relStart + activeRel)
            if tailEnd < outFrames {
                out.frameLength = AVAudioFrameCount(max(2, tailEnd))
            }
        }

        // 4. Tiny 0.5ms safety de-click at the final sample edge so trimmed ends never pop
        let finalFrames = Int(out.frameLength)
        let tailFade = min(finalFrames / 2, max(16, Int(sr * 0.0005 * declickScale)))
        if tailFade > 1 {
            let fadeStart = finalFrames - tailFade
            var env = [Float](repeating: 0.0, count: tailFade)
            var startVal: Float = 1.0
            var stepVal: Float = -1.0 / Float(tailFade - 1)
            vDSP_vramp(&startVal, &stepVal, &env, 1, vDSP_Length(tailFade))
            vDSP_vmul(dstL.advanced(by: fadeStart), 1, env, 1, dstL.advanced(by: fadeStart), 1, vDSP_Length(tailFade))
            vDSP_vmul(dstR.advanced(by: fadeStart), 1, env, 1, dstR.advanced(by: fadeStart), 1, vDSP_Length(tailFade))
        }

        return out
    }

    private func rebuildLayerBufferSync(channelIndex chIdx: Int, slot: AuditionSlot, layerIndex lIdx: Int) {
        let sIdx = slot.rawValue
        guard chIdx >= 0, chIdx < channels.count,
              lIdx >= 0, lIdx < Self.layerCount,
              let raw = channels[chIdx].slots[sIdx].layers[lIdx].rawBuffer else { return }

        if channels[chIdx].slots[sIdx].layers[lIdx].waveformBins.isEmpty {
            channels[chIdx].slots[sIdx].layers[lIdx].waveformBins =
                Self.computeWaveformBins(from: raw, binCount: Self.waveformBinCount)
        }

        let l = channels[chIdx].slots[sIdx].layers[lIdx]
        let pitchRatio = (l.pitchEnabled && abs(l.pitchSemitones) >= 0.01) ? pow(2.0, Double(l.pitchSemitones) / 12.0) : 1.0
        channels[chIdx].slots[sIdx].layers[lIdx].renderedBuffer = Self.renderBuffer(
            raw: raw,
            format: canonicalFormat,
            trimStart: l.trimStart,
            trimEnd: l.trimEnd,
            attackMs: l.attackMs,
            releaseMs: l.releaseMs,
            reverseEnabled: l.reverseEnabled,
            pitchRatio: pitchRatio
        )
    }

    func scheduleLayerBufferRebuild(channelIndex chIdx: Int, slot: AuditionSlot, layerIndex lIdx: Int) {
        let sIdx = slot.rawValue
        guard chIdx >= 0, chIdx < channels.count,
              lIdx >= 0, lIdx < Self.layerCount,
              let raw = channels[chIdx].slots[sIdx].layers[lIdx].rawBuffer else { return }

        let l = channels[chIdx].slots[sIdx].layers[lIdx]
        let trimStart = l.trimStart
        let trimEnd = l.trimEnd
        let attackMs = l.attackMs
        let releaseMs = l.releaseMs
        let reverseEnabled = l.reverseEnabled
        let pitchRatio = (l.pitchEnabled && abs(l.pitchSemitones) >= 0.01) ? pow(2.0, Double(l.pitchSemitones) / 12.0) : 1.0
        let format = canonicalFormat

        let key = RenderJobKey(channelIndex: chIdx, slotRaw: sIdx, layerIndex: lIdx)
        let gen = (renderGenerations[key] ?? 0) + 1
        renderGenerations[key] = gen

        renderQueue.async { [weak self] in
            guard let rendered = Self.renderBuffer(
                raw: raw,
                format: format,
                trimStart: trimStart,
                trimEnd: trimEnd,
                attackMs: attackMs,
                releaseMs: releaseMs,
                reverseEnabled: reverseEnabled,
                pitchRatio: pitchRatio
            ) else { return }

            DispatchQueue.main.async {
                guard let self = self,
                      self.renderGenerations[key] == gen,
                      chIdx < self.channels.count else { return }
                self.channels[chIdx].slots[sIdx].layers[lIdx].renderedBuffer = rendered
            }
        }
    }

    // MARK: - Sandbox Sample Copy & Format-Safe WAV Import

    private func readAndConvertAudioFile(at url: URL) -> AVAudioPCMBuffer? {
        do {
            let file = try AVAudioFile(forReading: url)
            let srcFormat = file.processingFormat
            let frameCount = AVAudioFrameCount(file.length)
            guard frameCount > 0,
                  let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: frameCount) else {
                lastError = "Empty or unreadable audio file."
                return nil
            }
            try file.read(into: srcBuffer)

            if srcFormat == canonicalFormat {
                return srcBuffer
            }

            guard let converter = AVAudioConverter(from: srcFormat, to: canonicalFormat) else {
                lastError = "Could not create audio converter."
                return nil
            }
            let ratio = canonicalFormat.sampleRate / max(1.0, srcFormat.sampleRate)
            let estCapacity = AVAudioFrameCount(ceil(Double(srcBuffer.frameLength) * ratio)) + 128
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: canonicalFormat, frameCapacity: estCapacity) else {
                lastError = "Could not allocate audio buffer."
                return nil
            }

            var supplied = false
            var convError: NSError?
            let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
                if supplied {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return srcBuffer
            }

            if status == .error || outBuffer.frameLength == 0 {
                lastError = "Convert error: \(convError?.localizedDescription ?? "Unknown")"
                return nil
            }
            return outBuffer
        } catch {
            lastError = "Load file error: \(error.localizedDescription)"
            return nil
        }
    }

    private func copySampleToSandbox(from url: URL) -> URL? {
        ensureStorageDirectories()
        let baseName = sanitizeFileName(url.deletingPathExtension().lastPathComponent)
        let ext = url.pathExtension.isEmpty ? "wav" : url.pathExtension
        let shortId = String(UUID().uuidString.prefix(8))
        let destName = "\(shortId)_\(baseName).\(ext)"
        let destURL = samplesDirectoryURL.appendingPathComponent(destName)

        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: url, to: destURL)
            return destURL
        } catch {
            lastError = "Sample copy error: \(error.localizedDescription)"
            return nil
        }
    }

    func loadWavFile(at url: URL, toChannel chIdx: Int, slot: AuditionSlot, layer lIdx: Int) {
        let sIdx = slot.rawValue
        guard chIdx >= 0, chIdx < channels.count, lIdx >= 0, lIdx < Self.layerCount else { return }

        guard let localURL = copySampleToSandbox(from: url),
              let converted = readAndConvertAudioFile(at: localURL) else {
            return
        }

        channels[chIdx].slots[sIdx].layers[lIdx].rawBuffer = converted
        channels[chIdx].slots[sIdx].layers[lIdx].waveformBins =
            Self.computeWaveformBins(from: converted, binCount: Self.waveformBinCount)
        channels[chIdx].slots[sIdx].layers[lIdx].relativeSampleFile = localURL.lastPathComponent
        channels[chIdx].slots[sIdx].layers[lIdx].syntheticStarterIndex = nil
        channels[chIdx].slots[sIdx].layers[lIdx].sampleName = url.lastPathComponent
        channels[chIdx].slots[sIdx].layers[lIdx].trimStart = 0.0
        channels[chIdx].slots[sIdx].layers[lIdx].trimEnd = 1.0
        channels[chIdx].slots[sIdx].layers[lIdx].isEnabled = true

        // Respect Envelope Lock: reset A/R to full punch only when unlocked
        if !channels[chIdx].envelopeLocked {
            channels[chIdx].slots[sIdx].layers[lIdx].attackMs = 0.0
            channels[chIdx].slots[sIdx].layers[lIdx].releaseMs = ChannelLayer.fullReleaseSentinelMs
        }

        rebuildLayerBufferSync(channelIndex: chIdx, slot: slot, layerIndex: lIdx)
        if loadedGraphSlot[chIdx] == sIdx {
            updateEQNode(for: chIdx, slot: slot, layerIndex: lIdx)
            updatePitchNode(for: chIdx, slot: slot, layerIndex: lIdx)
        }
        lastError = nil
        showStatus("Loaded \(url.lastPathComponent) → [\(slot.label)] L\(lIdx + 1)")
        scheduleAutosave()
    }

    // MARK: - 16 Distinct Stereo Starter Hits

    private func makeSyntheticSample(for index: Int, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let duration: Double
        switch index {
        case 0: duration = 0.28
        case 1: duration = 0.19
        case 2: duration = 0.34
        case 3: duration = 0.07
        case 4: duration = 0.08
        case 5: duration = 0.22
        case 6: duration = 0.26
        case 7: duration = 0.55
        case 8: duration = 0.65
        case 9: duration = 0.17
        case 10: duration = 0.15
        case 11: duration = 0.14
        case 12: duration = 0.09
        case 13: duration = 0.24
        case 14: duration = 0.60
        default: duration = 0.45
        }

        let frameCount = AVAudioFrameCount(sr * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let left = buffer.floatChannelData?[0],
              let right = buffer.floatChannelData?[1] else {
            return nil
        }
        buffer.frameLength = frameCount

        var phase = 0.0
        var phase2 = 0.0
        var seed: UInt64 = 987654321 + UInt64(index) * 7919

        func nextNoise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(Int64(bitPattern: seed) >> 33) / Double(Int32.max)
        }

        for frame in 0..<Int(frameCount) {
            let t = Double(frame) / sr
            var sample = 0.0

            switch index {
            case 0:
                let f = 48.0 + 115.0 * exp(-t * 30.0)
                phase += (2.0 * .pi * f) / sr
                sample = sin(phase) * exp(-t * 13.0) * 0.85
            case 1:
                phase += (2.0 * .pi * 195.0) / sr
                sample = (sin(phase) * exp(-t * 28.0) * 0.45 + nextNoise() * exp(-t * 16.0) * 0.55) * 0.78
            case 2:
                sample = nextNoise() * exp(-t * 8.5) * 0.45
            case 3:
                sample = nextNoise() * exp(-t * 58.0) * 0.48
            case 4:
                phase += (2.0 * .pi * 860.0) / sr
                sample = (sin(phase) * 0.7 + nextNoise() * 0.3) * exp(-t * 48.0) * 0.72
            case 5:
                phase += (2.0 * .pi * 540.0) / sr
                phase2 += (2.0 * .pi * 800.0) / sr
                sample = ((sin(phase) > 0 ? 0.5 : -0.5) + (sin(phase2) > 0 ? 0.5 : -0.5)) * exp(-t * 16.0) * 0.35
            case 6:
                let f = 110.0 + 75.0 * exp(-t * 18.0)
                phase += (2.0 * .pi * f) / sr
                sample = sin(phase) * exp(-t * 11.0) * 0.8
            case 7, 14, 15:
                let decay = index == 15 ? 6.5 : 4.2
                sample = nextNoise() * exp(-t * decay) * 0.42
            case 8:
                let f = 41.0 + 50.0 * exp(-t * 16.0)
                phase += (2.0 * .pi * f) / sr
                sample = tanh(sin(phase) * 1.45) * exp(-t * 3.8) * 0.85
            case 9:
                let burst = (t < 0.024) ? 0.6 : 1.0
                sample = nextNoise() * exp(-t * 21.0) * burst * 0.72
            case 10, 11:
                let baseF = index == 10 ? 290.0 : 410.0
                let f = baseF + 160.0 * exp(-t * 24.0)
                phase += (2.0 * .pi * f) / sr
                sample = sin(phase) * exp(-t * 19.0) * 0.72
            case 12:
                sample = nextNoise() * min(1.0, t / 0.015) * exp(-t * 36.0) * 0.45
            default:
                let f = 185.0 + 90.0 * exp(-t * 22.0)
                phase += (2.0 * .pi * f) / sr
                sample = sin(phase) * exp(-t * 13.0) * 0.78
            }

            let val = Float(sample)
            left[frame] = val
            right[frame] = val
        }
        return buffer
    }
}