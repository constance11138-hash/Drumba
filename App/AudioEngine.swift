import Foundation
import AVFoundation
import AudioToolbox
import Accelerate
import Darwin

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
    static let channelCount = DrumbaConstants.channelCount
    static let layerCount = DrumbaConstants.layerCount
    static let unityFaderPosition: Float = DrumbaConstants.unityFaderPosition
    private static let sampleRate: Double = 44100.0
    private static let fftSize: Int = 1024
    private static let spectrumBarCount: Int = DrumbaConstants.spectrumBarCount
    private static let waveformBinCount: Int = DrumbaConstants.waveformBinCount

    private let storage: KitStorage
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

    @Published private(set) var isReady = false
    @Published private(set) var lastError: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var activePads: Set<Int> = []
    @Published private(set) var activeLayerFlash: [Int: Set<Int>] = [:]
    @Published private(set) var auditionFlash: AuditionSlotRef? = nil
    @Published private(set) var channels: [DrumChannel] = []
    @Published private(set) var selectedChannelId: Int = 0
    @Published private(set) var selectedBank: Int = 0 // 0 = Bank 1 (1-8), 1 = Bank 2 (9-16)
    @Published private(set) var globalAuditionSlot: AuditionSlot = .main
    @Published private(set) var centerViewMode: CenterViewMode = .waveform
    @Published private(set) var isPlaying = false
    @Published private(set) var bpm: Double = 133.0
    @Published private(set) var currentKitName: String = "SONG KIT"
    @Published private(set) var savedKitNames: [String] = []
    @Published private(set) var clipboard = LayerClipboard()

    private static let defaultNames = [
        "KICK", "SNARE", "HH OPEN", "HH CLOSED", "RIMSHOT", "COWBELL", "TOM", "CYMBAL",
        "SUB/808", "CLAP", "PERC 1", "PERC 2", "SHAKER", "CONGA", "CRASH", "RIDE"
    ]
    private static let defaultColors = [
        "E63946", "F77F00", "FCBF49", "2A9D8F", "457B9D", "1D3557", "8338EC", "FF006E",
        "E63946", "F77F00", "FCBF49", "2A9D8F", "457B9D", "1D3557", "8338EC", "FF006E"
    ]

    init(storage: KitStorage = KitStorage()) {
        self.storage = storage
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

        storage.ensureDirectories()
        setupChannels()
        setupEngine()
        registerEngineConfigObserver()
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

    // MARK: - Audio Taper & Conversion Helpers (Forwarding to DrumbaMath)

    static func faderGain(for normalized: Float) -> Float {
        DrumbaMath.faderGain(for: normalized)
    }

    static func faderDb(for normalized: Float) -> Float {
        DrumbaMath.faderDb(for: normalized)
    }

    static func faderDbLabel(for normalized: Float) -> String {
        DrumbaMath.faderDbLabel(for: normalized)
    }

    static func octaveBandwidth(forQ q: Float) -> Float {
        DrumbaMath.octaveBandwidth(forQ: q)
    }

    private func futureAudioTime(offsetMs: Double) -> AVAudioTime {
        guard hostTimebase.numer > 0 else {
            return AVAudioTime(hostTime: mach_absolute_time())
        }
        let nanos = UInt64(max(0.0, offsetMs) * 1_000_000.0)
        let ticks = (nanos &* UInt64(hostTimebase.denom)) / UInt64(hostTimebase.numer)
        return AVAudioTime(hostTime: mach_absolute_time() &+ ticks)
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

    func reportError(_ message: String) {
        lastError = message
    }

    // MARK: - Host Lifecycle Hooks (Called by StandaloneAudioHost)

    func suspendAudio() {
        stopAll()
        engine.pause()
    }

    func resumeAudio() {
        startEngineIfNeeded()
        reinstallCurrentMeterTap()
    }

    func recoverAudioAfterRouteChange() {
        stopAll()
        startEngineIfNeeded()
        syncAllGraphsToGlobalSlot()
        applyMixStates()
        reinstallCurrentMeterTap()
    }

    func togglePlayback() {
        isPlaying.toggle()
        if !isPlaying {
            stopAll()
        }
    }

    // MARK: - Default Channel & Audio Graph Setup

    private func makeDefaultChannelArray() -> [DrumChannel] {
        return (0..<Self.channelCount).map { i in
            var ch = DrumChannel(
                id: i,
                name: Self.defaultNames[i],
                colorHex: Self.defaultColors[i],
                chokeGroup: (i == 2 || i == 3) ? 2 : (i == 8 ? 1 : nil),
                outputBus: i
            )
            ch.slots[0].layers[0].sampleName = "\(Self.defaultNames[i].replacingOccurrences(of: "/", with: "_"))_Init.wav"
            ch.slots[0].layers[0].syntheticStarterIndex = i
            ch.slots[0].layers[0].isEnabled = true
            return ch
        }
    }

    private func setupChannels() {
        channels = makeDefaultChannelArray()
    }

    private func setupEngine() {
        let mainMixer = engine.mainMixerNode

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

    private func registerEngineConfigObserver() {
        let cfgObs = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            self?.recoverAudioAfterRouteChange()
        }
        observers = [cfgObs]
    }

    // MARK: - Centralized Parameter & State Setters (UI + Future AUParameterTree Funnel)

    func selectBank(_ bank: Int, autoSelectChannel: Bool = true) {
        let clamped = min(max(bank, 0), 1)
        selectedBank = clamped
        if autoSelectChannel {
            let base = clamped * 8
            if selectedChannelId < base || selectedChannelId >= base + 8 {
                selectChannel(base)
                return
            }
        }
        scheduleAutosave()
    }

    func setChannelVolume(_ value: Float, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].volume = min(max(value, 0.0), 1.0)
        applyMixStates()
        scheduleAutosave()
    }

    func setChannelPan(_ value: Float, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].pan = min(max(value, -1.0), 1.0)
        applyMixStates()
        scheduleAutosave()
    }

    func toggleChannelSolo(channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].isSoloed.toggle()
        applyMixStates()
        scheduleAutosave()
    }

    func toggleChannelMute(channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].isMuted.toggle()
        applyMixStates()
        scheduleAutosave()
    }

    func toggleChannelEnvelopeLock(channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].envelopeLocked.toggle()
        scheduleAutosave()
    }

    func setChannelChokeGroup(_ group: Int?, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].chokeGroup = group
        scheduleAutosave()
    }

    func setChannelOutputBus(_ bus: Int, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].outputBus = min(max(bus, 0), Self.channelCount - 1)
        scheduleAutosave()
    }

    func setAutoSplitVelocity(_ enabled: Bool, channelIndex: Int, slot: AuditionSlot) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].slots[slot.rawValue].autoSplitVelocity = enabled
        scheduleAutosave()
    }

    func toggleAutoSplitVelocity(channelIndex: Int, slot: AuditionSlot) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].slots[slot.rawValue].autoSplitVelocity.toggle()
        scheduleAutosave()
    }

    func setVelocityToVolume(_ enabled: Bool, channelIndex: Int, slot: AuditionSlot) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].slots[slot.rawValue].velocityToVolume = enabled
        scheduleAutosave()
    }

    func toggleVelocityToVolume(channelIndex: Int, slot: AuditionSlot) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].slots[slot.rawValue].velocityToVolume.toggle()
        scheduleAutosave()
    }

    func setTestVelocity(_ velocity: Int, channelIndex: Int, slot: AuditionSlot, triggerPreview: Bool = false) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        let clamped = min(max(velocity, 1), 127)
        channels[channelIndex].slots[slot.rawValue].testVelocity = clamped
        if triggerPreview {
            triggerChannel(channelIndex, velocity: Float(clamped) / 127.0)
        }
        scheduleAutosave()
    }

    func toggleMonoRetrigger(channelIndex: Int, slot: AuditionSlot) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].slots[slot.rawValue].monoRetrigger.toggle()
        scheduleAutosave()
    }

    func setLayerGainTrim(_ db: Float, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].gainTrimDb = min(max(db, -24.0), 12.0)
        updateEQNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerTrim(start: Double? = nil, end: Double? = nil, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        if let start = start {
            let curEnd = channels[channelIndex].slots[sIdx].layers[layerIndex].trimEnd
            channels[channelIndex].slots[sIdx].layers[layerIndex].trimStart = min(max(start, 0.0), curEnd - 0.03)
        }
        if let end = end {
            let curStart = channels[channelIndex].slots[sIdx].layers[layerIndex].trimStart
            channels[channelIndex].slots[sIdx].layers[layerIndex].trimEnd = max(min(end, 1.0), curStart + 0.03)
        }
        scheduleLayerBufferRebuild(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerAttack(_ ms: Double, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].attackMs = min(max(ms, 0.0), 500.0)
        scheduleLayerBufferRebuild(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerRelease(_ ms: Double, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let clamped = min(max(ms, 5.0), ChannelLayer.fullReleaseSentinelMs)
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].releaseMs = clamped
        scheduleLayerBufferRebuild(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerReleaseFull(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        setLayerRelease(ChannelLayer.fullReleaseSentinelMs, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
    }

    func setLayerOneShot(_ enabled: Bool, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        channels[channelIndex].slots[sIdx].layers[layerIndex].oneShotEnabled = enabled
        if enabled {
            channels[channelIndex].slots[sIdx].layers[layerIndex].loopEnabled = false
            stopChannel(channelIndex)
        }
        scheduleAutosave()
    }

    func setLayerLoop(_ enabled: Bool, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        channels[channelIndex].slots[sIdx].layers[layerIndex].loopEnabled = enabled
        channels[channelIndex].slots[sIdx].layers[layerIndex].oneShotEnabled = !enabled
        if !enabled {
            stopChannel(channelIndex)
        }
        scheduleAutosave()
    }

    func toggleLayerReverse(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].reverseEnabled.toggle()
        scheduleLayerBufferRebuild(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerPitch(_ semitones: Float, autoEnable: Bool = true, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        let clamped = min(max(semitones, -12.0), 12.0)
        channels[channelIndex].slots[sIdx].layers[layerIndex].pitchSemitones = clamped
        if autoEnable && abs(clamped) >= 0.01 && !channels[channelIndex].slots[sIdx].layers[layerIndex].pitchEnabled {
            channels[channelIndex].slots[sIdx].layers[layerIndex].pitchEnabled = true
        }
        updatePitchNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func toggleLayerSteppedPitch(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        channels[channelIndex].slots[sIdx].layers[layerIndex].steppedPitch.toggle()
        if channels[channelIndex].slots[sIdx].layers[layerIndex].steppedPitch {
            channels[channelIndex].slots[sIdx].layers[layerIndex].pitchSemitones =
                round(channels[channelIndex].slots[sIdx].layers[layerIndex].pitchSemitones)
            updatePitchNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
        }
        scheduleAutosave()
    }

    func setLayerVelocityRange(min minVal: Int? = nil, max maxVal: Int? = nil, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        if let minVal = minVal {
            let curMax = channels[channelIndex].slots[sIdx].layers[layerIndex].velocityMax
            channels[channelIndex].slots[sIdx].layers[layerIndex].velocityMin = Swift.min(Swift.max(1, minVal), curMax)
        }
        if let maxVal = maxVal {
            let curMin = channels[channelIndex].slots[sIdx].layers[layerIndex].velocityMin
            channels[channelIndex].slots[sIdx].layers[layerIndex].velocityMax = Swift.max(Swift.min(127, maxVal), curMin)
        }
        scheduleAutosave()
    }

    func setLayerLowEQ(freq: Float, gain: Float, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        let clampedFreq = min(max(freq, 30.0), 600.0)
        let clampedGain = min(max(gain, -24.0), 12.0)
        channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfFreq = clampedFreq
        channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfGain = clampedGain
        channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfHardCut = (clampedGain <= -23.5)
        if !channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled {
            channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = true
        }
        updateEQNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerPeakEQ(freq: Float? = nil, gain: Float? = nil, q: Float? = nil, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        if let freq = freq {
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakFreq = min(max(freq, 120.0), 12000.0)
        }
        if let gain = gain {
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakGain = min(max(gain, -24.0), 12.0)
        }
        if let q = q {
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakQ = min(max(q, 0.3), 4.0)
        }
        if !channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled {
            channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = true
        }
        updateEQNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerHighEQ(freq: Float, gain: Float, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        let clampedFreq = min(max(freq, 2000.0), 18000.0)
        let clampedGain = min(max(gain, -24.0), 12.0)
        channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfFreq = clampedFreq
        channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfGain = clampedGain
        channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfHardCut = (clampedGain <= -23.5)
        if !channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled {
            channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = true
        }
        updateEQNode(for: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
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

    // MARK: - Save / Load / Session Persistence (Delegated to KitStorage)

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

    func exportFullStateData() -> Data? {
        KitStorage.encode(buildKitState())
    }

    func importFullStateData(_ data: Data) {
        do {
            let state = try KitStorage.decode(data)
            applyKitState(state)
        } catch {
            lastError = "State import error: \(error.localizedDescription)"
        }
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
        storage.saveSessionSync(buildKitState())
    }

    private func writeSessionFileAsync() {
        storage.saveSessionAsync(buildKitState()) { [weak self] error in
            self?.lastError = "Session save error: \(error.localizedDescription)"
        }
    }

    func refreshSavedKitList() {
        savedKitNames = storage.listSavedKitNames()
    }

    func saveKit(named rawName: String) {
        let snapshot = buildKitState(name: rawName)
        storage.saveKit(snapshot, named: rawName) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let cleanName):
                self.currentKitName = cleanName
                self.refreshSavedKitList()
                self.lastError = nil
                self.showStatus("Saved '\(cleanName)'")
            case .failure(let error):
                self.lastError = "Kit save error: \(error.localizedDescription)"
            }
        }
    }

    func loadKit(named name: String) {
        do {
            let state = try storage.loadKit(named: name)
            applyKitState(state)
            writeSessionFileAsync()
            showStatus("Loaded '\(state.kitName)'")
        } catch {
            lastError = "Kit load error: \(error.localizedDescription)"
        }
    }

    func deleteKit(named name: String) {
        do {
            try storage.deleteKit(named: name)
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
        do {
            guard let state = try storage.loadSessionIfAvailable() else { return false }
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
                        let sampleURL = storage.sampleFileURL(for: rel)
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
        let levelMetric = max(rms * 1.4, maxAbs * 0.78)
        let db = 20.0 * log10(max(levelMetric, 1e-5))
        let normMeter = min(1.0, max(0.0, (db + 54.0) / 54.0))

        if normMeter > smoothedMeter {
            smoothedMeter = normMeter
        } else {
            smoothedMeter = smoothedMeter * 0.78 + normMeter * 0.22
        }

        let meterOut = smoothedMeter

        guard isSpectrumVisible, let setup = fftSetup else {
            DispatchQueue.main.async { [weak self] in
                self?.meters.level = meterOut
            }
            return
        }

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

        let velGain = slotData.velocityToVolume ? max(0.04, pow(clampedVel, 1.8)) : 1.0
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

            let tailEnd = min(outFrames, relStart + activeRel)
            if tailEnd < outFrames {
                out.frameLength = AVAudioFrameCount(max(2, tailEnd))
            }
        }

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

    func loadWavFile(at url: URL, toChannel chIdx: Int, slot: AuditionSlot, layer lIdx: Int) {
        let sIdx = slot.rawValue
        guard chIdx >= 0, chIdx < channels.count, lIdx >= 0, lIdx < Self.layerCount else { return }

        let localURL: URL
        do {
            localURL = try storage.copySampleToSandbox(from: url)
        } catch {
            lastError = "Sample copy error: \(error.localizedDescription)"
            return
        }

        guard let converted = readAndConvertAudioFile(at: localURL) else {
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