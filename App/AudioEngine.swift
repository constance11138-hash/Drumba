import Foundation
import AVFoundation
import AudioToolbox
import Accelerate
import QuartzCore
import Darwin

// MARK: - One-Shot Save Scope & Render Errors

enum OneShotSaveScope: Hashable, Identifiable, CaseIterable {
    case all
    case layer(Int)

    static var allCases: [OneShotSaveScope] {
        [.all, .layer(0), .layer(1), .layer(2), .layer(3)]
    }

    var id: String {
        switch self {
        case .all: return "all"
        case .layer(let idx): return "L\(idx + 1)"
        }
    }

    var shortLabel: String {
        switch self {
        case .all: return "ALL"
        case .layer(let idx): return "L\(idx + 1)"
        }
    }
}

enum OneShotRenderError: LocalizedError {
    case invalidChannel
    case noAudioInSelection
    case dspCreationFailed
    case bufferAllocationFailed

    var errorDescription: String? {
        switch self {
        case .invalidChannel:
            return "Invalid channel selection."
        case .noAudioInSelection:
            return "No audio loaded in the selected layer(s)."
        case .dspCreationFailed:
            return "Could not initialize offline DSP renderer."
        case .bufferAllocationFailed:
            return "Could not allocate audio buffer for export."
        }
    }
}

// MARK: - CADisplayLink Proxy (Avoids Retain Cycles While Driving 60 FPS Meters)

private final class DisplayLinkProxy: NSObject {
    private weak var owner: AudioEngine?
    private var displayLink: CADisplayLink?

    init(owner: AudioEngine) {
        self.owner = owner
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(handleTick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    @objc private func handleTick() {
        owner?.pollMetersAndTelemetry()
    }

    func invalidate() {
        displayLink?.invalidate()
        displayLink = nil
    }
}

final class AudioEngine: ObservableObject {
    static let channelCount = DrumbaConstants.channelCount
    static let layerCount = DrumbaConstants.layerCount
    static let unityFaderPosition: Float = DrumbaConstants.unityFaderPosition
    private static let starterSampleRate: Double = 44100.0
    private static let fftSize: Int = 1024
    private static let spectrumBarCount: Int = DrumbaConstants.spectrumBarCount
    private static let waveformBinCount: Int = DrumbaConstants.waveformBinCount

    private struct WaveformBinData {
        let absPeaks: [Float]
        let mins: [Float]
        let maxs: [Float]
    }

    private let storage: KitStorage
    private let attachHardwareOutput: Bool
    private let dsp: OpaquePointer
    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var activeSampleRate: Double = 44100.0

    private let starterFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: starterSampleRate,
        channels: 2,
        interleaved: false
    )!

    private var retiredBuffers: [(epoch: UInt64, buffer: AVAudioPCMBuffer)] = []
    private var displayLinkProxy: DisplayLinkProxy?
    private var perfPollCounter: Int = 0
    private var flashTokens: [Int: Int] = [:]
    private var auditionFlashToken: Int = 0
    private var isRestoringState = false
    private var pendingFreezeSpectrumReset = false
    private var autosaveWorkItem: DispatchWorkItem?
    private var statusClearWorkItem: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []

    // Pre-allocated metering & FFT scratch buffers
    private var chMeterScratch: [Float]
    private let log2n = vDSP_Length(10)
    private var fftSetup: FFTSetup?
    private var hannWindow: [Float]
    private var tapMono: [Float]
    private var tapWindowed: [Float]
    private var tapReal: [Float]
    private var tapImag: [Float]
    private var tapMagnitudes: [Float]
    private var smoothedBars: [Float]

    let meters = MeterStore()
    let previewBus: ConstellationPreviewBus

    @Published private(set) var isReady = false
    @Published private(set) var lastError: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var activePads: Set<Int> = []
    @Published private(set) var activeLayerFlash: [Int: Set<Int>] = [:]
    @Published private(set) var auditionFlash: AuditionSlotRef? = nil
    @Published private(set) var channels: [DrumChannel] = []
    @Published private(set) var selectedChannelId: Int = 0
    @Published private(set) var selectedBank: Int = 0
    @Published private(set) var globalAuditionSlot: AuditionSlot = .main
    @Published private(set) var centerViewMode: CenterViewMode = .waveform
    @Published private(set) var freezeEQSpectrum: Bool = false
    @Published private(set) var isPlaying = false
    @Published private(set) var bpm: Double = 133.0
    @Published private(set) var currentKitName: String = "SONG KIT"
    @Published private(set) var savedKitNames: [String] = []
    @Published private(set) var savedKitSummaries: [SavedKitSummary] = []
    @Published private(set) var kitTagCatalog: KitTagCatalog = KitTagCatalog()
    @Published private(set) var clipboard = LayerClipboard()

    private static let defaultNames = [
        "KICK", "SNARE", "HH OPEN", "HH CLOSED", "RIMSHOT", "COWBELL", "TOM", "CYMBAL",
        "SUB/808", "CLAP", "PERC 1", "PERC 2", "SHAKER", "CONGA", "CRASH", "RIDE"
    ]
    private static let defaultColors = [
        "E63946", "F77F00", "FCBF49", "2A9D8F", "457B9D", "1D3557", "8338EC", "FF006E",
        "E63946", "F77F00", "FCBF49", "2A9D8F", "457B9D", "1D3557", "8338EC", "FF006E"
    ]

    init(storage: KitStorage = KitStorage(), attachHardwareOutput: Bool = true) {
        self.storage = storage
        self.attachHardwareOutput = attachHardwareOutput
        self.previewBus = MainActor.assumeIsolated { ConstellationPreviewBus() }
        guard let created = drumba_dsp_create() else {
            fatalError("Failed to initialize DrumbaDSP")
        }
        self.dsp = created

        chMeterScratch = [Float](repeating: 0.0, count: Self.channelCount)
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
        kitTagCatalog = storage.loadKitTagCatalog()
        setupChannels()

        if attachHardwareOutput {
            setupOrUpdateHardwareGraph(forceReconnect: true)
            registerEngineConfigObserver()
        } else {
            drumba_dsp_prepare(dsp, activeSampleRate, 1024)
            isReady = true
        }

        refreshSavedKitList()

        if !restoreLastSessionIfAvailable() {
            populateDefaultStarterBuffers()
        }

        drumba_dsp_set_meter_channel(dsp, Int32(selectedChannelId))
        displayLinkProxy = DisplayLinkProxy(owner: self)
    }

    deinit {
        displayLinkProxy?.invalidate()
        autosaveWorkItem?.cancel()
        statusClearWorkItem?.cancel()
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
        if attachHardwareOutput {
            engine.stop()
        }
        drumba_dsp_destroy(dsp)
        retiredBuffers.removeAll()
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }

    // MARK: - AUv3 / Direct Host Render Bridge & Rolling Backup Telemetry

    var dspHandle: OpaquePointer { dsp }
    var sessionRollingBackupCount: Int { storage.sessionBackupCount() }

    func prepareForHostRender(sampleRate: Double, maxFrames: Int32) {
        activeSampleRate = sampleRate
        drumba_dsp_prepare(dsp, sampleRate, maxFrames)
    }

    static func faderGain(for normalized: Float) -> Float { DrumbaMath.faderGain(for: normalized) }
    static func faderDb(for normalized: Float) -> Float { DrumbaMath.faderDb(for: normalized) }
    static func faderDbLabel(for normalized: Float) -> String { DrumbaMath.faderDbLabel(for: normalized) }
    static func octaveBandwidth(forQ q: Float) -> Float { DrumbaMath.octaveBandwidth(forQ: q) }

    private func showStatus(_ text: String) {
        statusClearWorkItem?.cancel()
        statusMessage = text
        let work = DispatchWorkItem { [weak self] in
            self?.statusMessage = nil
        }
        statusClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    func notifyStatus(_ text: String) {
        lastError = nil
        showStatus(text)
    }

    func reportError(_ message: String) {
        lastError = message
    }

    func suspendAudio() {
        stopAll()
        MainActor.assumeIsolated { self.previewBus.stop() }
        if attachHardwareOutput { engine.pause() }
    }

    func resumeAudio() {
        guard attachHardwareOutput else { return }
        startEngineIfNeeded()
    }

    func recoverAudioAfterRouteChange() {
        stopAll()
        guard attachHardwareOutput else { return }
        engine.stop()
        setupOrUpdateHardwareGraph(forceReconnect: true)
        applyMixStates()
    }

    func togglePlayback() {
        isPlaying.toggle()
        if !isPlaying { stopAll() }
    }

    // MARK: - Hardware Output Graph

    private func setupOrUpdateHardwareGraph(forceReconnect: Bool) {
        let hwSR = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let targetSR = (hwSR >= 8000.0 && hwSR <= 384000.0) ? hwSR : 44100.0

        if !forceReconnect, sourceNode != nil, abs(activeSampleRate - targetSR) < 1.0 {
            startEngineIfNeeded()
            return
        }

        if engine.isRunning { engine.stop() }
        if let existing = sourceNode {
            engine.detach(existing)
            sourceNode = nil
        }

        activeSampleRate = targetSR
        drumba_dsp_prepare(dsp, targetSR, 4096)

        guard let renderFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSR,
            channels: 2,
            interleaved: false
        ) else {
            lastError = "Could not create render format."
            return
        }

        let dspPtr = self.dsp
        let node = AVAudioSourceNode(format: renderFormat) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            if abl.count >= 2,
               let leftPtr = abl[0].mData?.assumingMemoryBound(to: Float.self),
               let rightPtr = abl[1].mData?.assumingMemoryBound(to: Float.self) {
                drumba_dsp_render_stereo(dspPtr, leftPtr, rightPtr, Int32(frameCount))
            } else {
                for buf in abl {
                    if let mData = buf.mData {
                        memset(mData, 0, Int(buf.mDataByteSize))
                    }
                }
            }
            return noErr
        }

        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: renderFormat)
        sourceNode = node

        MainActor.assumeIsolated {
            self.previewBus.attach(to: self.engine, format: renderFormat)
        }

        applyMixStates()
        startEngineIfNeeded()
    }

    private func startEngineIfNeeded() {
        guard attachHardwareOutput else {
            isReady = true
            return
        }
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

    // MARK: - Default Channel Setup & DSP Sync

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

    private func populateDefaultStarterBuffers() {
        for i in 0..<Self.channelCount {
            let oldBuf = channels[i].slots[0].layers[0].rawBuffer
            let starter = makeSyntheticSample(for: i, format: starterFormat)
            let wave = Self.computeWaveformData(from: starter, binCount: Self.waveformBinCount)
            channels[i].slots[0].layers[0].rawBuffer = starter
            channels[i].slots[0].layers[0].waveformBins = wave.absPeaks
            channels[i].slots[0].layers[0].waveformMinBins = wave.mins
            channels[i].slots[0].layers[0].waveformMaxBins = wave.maxs
            pushLayerSampleToDSP(channelIndex: i, slot: .main, layerIndex: 0)
            pushLayerParamsToDSP(channelIndex: i, slot: .main, layerIndex: 0)
            retireBuffer(oldBuf)
        }
        applyMixStates()
    }

    private func retireBuffer(_ buffer: AVAudioPCMBuffer?) {
        guard let buffer = buffer else { return }
        if attachHardwareOutput && !engine.isRunning { return }
        let epoch = drumba_dsp_render_epoch(dsp)
        retiredBuffers.append((epoch: epoch, buffer: buffer))
    }

    private func flushRetiredBuffers() {
        guard !retiredBuffers.isEmpty else { return }
        if attachHardwareOutput && !engine.isRunning {
            retiredBuffers.removeAll()
            return
        }
        let currentEpoch = drumba_dsp_render_epoch(dsp)
        retiredBuffers.removeAll { currentEpoch >= ($0.epoch &+ 2) }
    }

    private static func clampLoopBounds(_ layer: inout ChannelLayer) {
        let start = min(max(layer.trimStart, 0.0), 0.97)
        let end = max(min(layer.trimEnd, 1.0), start + 0.03)
        layer.trimStart = start
        layer.trimEnd = end

        let span = max(0.001, end - start)
        let minLoop = min(span, layer.minLoopSpanNorm)

        var lStart = min(max(layer.loopStart, start), end)
        var lEnd = min(max(layer.loopEnd, start), end)

        if lEnd - lStart < minLoop {
            if lStart + minLoop <= end {
                lEnd = lStart + minLoop
            } else {
                lEnd = end
                lStart = max(start, end - minLoop)
            }
        }

        layer.loopStart = lStart
        layer.loopEnd = lEnd
    }

    private static func makeLayerParams(from layer: ChannelLayer, effectiveEnabled: Bool) -> DrumbaLayerParams {
        var p = DrumbaLayerParams()
        p.isEnabled = effectiveEnabled && layer.isEnabled
        p.eqEnabled = layer.eqEnabled
        p.pitchEnabled = layer.pitchEnabled
        p.loopEnabled = layer.loopEnabled
        p.reverseEnabled = layer.reverseEnabled
        p.invertPolarity = layer.invertPolarity
        p.oneShotEnabled = layer.loopEnabled ? false : layer.oneShotEnabled
        p.trimStart = Float(layer.trimStart)
        p.trimEnd = Float(layer.trimEnd)
        p.loopStart = Float(layer.loopStart)
        p.loopEnd = Float(layer.loopEnd)
        p.gainTrimDb = layer.gainTrimDb
        p.pan = min(max(layer.pan, -1.0), 1.0)
        p.pitchSemitones = layer.pitchSemitones
        p.offsetMs = Float(min(max(layer.offsetMs, 0.0), DrumbaConstants.maxOffsetMs))
        p.lowShelfFreq = layer.lowShelfFreq
        p.lowShelfGain = layer.lowShelfGain
        p.lowShelfQ = min(max(layer.lowShelfQ, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
        p.lowShelfHardCut = layer.lowShelfHardCut
        p.peakFreq = layer.peakFreq
        p.peakGain = layer.peakGain
        p.peakQ = layer.peakQ
        p.highShelfFreq = layer.highShelfFreq
        p.highShelfGain = layer.highShelfGain
        p.highShelfQ = min(max(layer.highShelfQ, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
        p.highShelfHardCut = layer.highShelfHardCut
        p.attackMs = Float(layer.attackMs)
        p.holdMs = Float(layer.holdMs)
        p.decayMs = Float(layer.decayMs)
        p.isFullDecay = layer.isFullDecay
        return p
    }

    private static func makeSampleRef(from buffer: AVAudioPCMBuffer?) -> DrumbaSampleRef {
        var ref = DrumbaSampleRef()
        guard let buffer = buffer,
              let data = buffer.floatChannelData,
              buffer.frameLength > 0 else {
            return ref
        }
        ref.left = UnsafePointer(data[0])
        ref.right = (buffer.format.channelCount > 1) ? UnsafePointer(data[1]) : nil
        ref.frameCount = Int32(buffer.frameLength)
        ref.sampleRate = buffer.format.sampleRate > 1.0 ? buffer.format.sampleRate : 44100.0
        return ref
    }

    private func pushLayerParamsToDSP(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        let slotLayers = channels[channelIndex].slots[sIdx].layers
        let anyLayerSolo = slotLayers.contains(where: { $0.isSoloed && $0.isEnabled })
        let layer = slotLayers[layerIndex]
        let effectiveEnabled = anyLayerSolo ? layer.isSoloed : true
        let params = Self.makeLayerParams(from: layer, effectiveEnabled: effectiveEnabled)
        drumba_dsp_set_layer_params(dsp, Int32(channelIndex), Int32(sIdx), Int32(layerIndex), params)
    }

    private func pushSlotLayerParamsToDSP(channelIndex: Int, slot: AuditionSlot) {
        for l in 0..<Self.layerCount {
            pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: l)
        }
    }

    private func pushLayerSampleToDSP(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let buf = channels[channelIndex].slots[slot.rawValue].layers[layerIndex].rawBuffer
        let ref = Self.makeSampleRef(from: buf)
        drumba_dsp_set_layer_sample(dsp, Int32(channelIndex), Int32(slot.rawValue), Int32(layerIndex), ref)
    }

    private func pushSlotToDSP(channelIndex: Int, slot: AuditionSlot) {
        for l in 0..<Self.layerCount {
            pushLayerSampleToDSP(channelIndex: channelIndex, slot: slot, layerIndex: l)
            pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: l)
        }
    }

    private func pushAllStateToDSP() {
        applyMixStates()
        for ch in 0..<channels.count {
            for slot in AuditionSlot.allCases {
                pushSlotToDSP(channelIndex: ch, slot: slot)
            }
        }
    }

    // MARK: - Offline Bit-Accurate One-Shot Render (ALL or Individual L1–L4)

    func hasAudio(for scope: OneShotSaveScope, channelIndex: Int, slot: AuditionSlot) -> Bool {
        guard channelIndex >= 0, channelIndex < channels.count else { return false }
        let layers = channels[channelIndex].slots[slot.rawValue].layers
        switch scope {
        case .all:
            return !activeLayerIndices(for: channelIndex, slot: slot).isEmpty
        case .layer(let idx):
            guard idx >= 0, idx < layers.count else { return false }
            return layers[idx].hasAudio
        }
    }

    func renderOneShotWAV(
        channelIndex: Int,
        slot: AuditionSlot,
        scope: OneShotSaveScope,
        to destinationURL: URL
    ) throws {
        guard channelIndex >= 0, channelIndex < channels.count else {
            throw OneShotRenderError.invalidChannel
        }

        let ch = channels[channelIndex]
        let slotData = ch.slots[slot.rawValue]
        let targetIndices: [Int]
        switch scope {
        case .all:
            targetIndices = activeLayerIndices(for: channelIndex, slot: slot)
        case .layer(let idx):
            guard idx >= 0, idx < Self.layerCount, slotData.layers[idx].hasAudio else {
                throw OneShotRenderError.noAudioInSelection
            }
            targetIndices = [idx]
        }

        guard !targetIndices.isEmpty else {
            throw OneShotRenderError.noAudioInSelection
        }

        guard let offlineDSP = drumba_dsp_create() else {
            throw OneShotRenderError.dspCreationFailed
        }
        defer { drumba_dsp_destroy(offlineDSP) }

        let renderSR: Double = (activeSampleRate >= 8000.0 && activeSampleRate <= 192000.0) ? activeSampleRate : 44100.0
        let blockSize: Int32 = 512
        drumba_dsp_prepare(offlineDSP, renderSR, blockSize)

        var chParams = DrumbaChannelParams()
        chParams.gain = 1.0 // Unity mixer gain so muted/lowered faders still export clean one-shots
        if scope == .all {
            chParams.allGainDb = ch.allGainDb
            chParams.pan = min(max(ch.pan, -1.0), 1.0)
            chParams.allInvertPolarity = ch.allInvertPolarity
            chParams.allAttackMs = Float(ch.allAttackMs)
            chParams.allHoldMs = Float(ch.allHoldMs)
            chParams.allDecayMs = Float(ch.allDecayMs)
            chParams.allIsFullDecay = ch.allIsFullDecay
            chParams.allEqEnabled = ch.allEqEnabled
            chParams.allLowShelfFreq = ch.allLowShelfFreq
            chParams.allLowShelfGain = ch.allLowShelfGain
            chParams.allLowShelfQ = ch.allLowShelfQ
            chParams.allLowShelfHardCut = ch.allLowShelfHardCut
            chParams.allPeakFreq = ch.allPeakFreq
            chParams.allPeakGain = ch.allPeakGain
            chParams.allPeakQ = ch.allPeakQ
            chParams.allHighShelfFreq = ch.allHighShelfFreq
            chParams.allHighShelfGain = ch.allHighShelfGain
            chParams.allHighShelfQ = ch.allHighShelfQ
            chParams.allHighShelfHardCut = ch.allHighShelfHardCut
        } else {
            chParams.allGainDb = 0.0
            chParams.pan = 0.0
            chParams.allInvertPolarity = false
            chParams.allIsFullDecay = true
            chParams.allEqEnabled = false
        }
        drumba_dsp_set_channel_params(offlineDSP, 0, chParams)

        var retainedBuffers: [AVAudioPCMBuffer] = []
        var maxDurationSec: Double = 0.0
        var anyEqActive = (scope == .all && ch.allEqEnabled)
        var layerMask: UInt32 = 0

        for lIdx in targetIndices {
            let layer = slotData.layers[lIdx]
            guard let buf = layer.rawBuffer, buf.frameLength > 0 else { continue }
            retainedBuffers.append(buf)
            layerMask |= (1 << UInt32(lIdx))

            var lp = Self.makeLayerParams(from: layer, effectiveEnabled: true)
            lp.isEnabled = true
            lp.loopEnabled = false      // Always capture one finite shot cleanly
            lp.oneShotEnabled = true
            if case .layer = scope {
                lp.offsetMs = 0.0       // Strip leading stack offset when saving an individual layer
            }
            if lp.eqEnabled { anyEqActive = true }

            drumba_dsp_set_layer_sample(offlineDSP, 0, 0, Int32(lIdx), Self.makeSampleRef(from: buf))
            drumba_dsp_set_layer_params(offlineDSP, 0, 0, Int32(lIdx), lp)

            let srcSR = buf.format.sampleRate > 1.0 ? buf.format.sampleRate : 44100.0
            let trimSpan = max(0.01, layer.trimEnd - layer.trimStart)
            let pitchRatio = layer.pitchEnabled ? pow(2.0, Double(layer.pitchSemitones) / 12.0) : 1.0
            let trimmedSec = (Double(buf.frameLength) * trimSpan / srcSR) / max(0.05, pitchRatio)
            let offsetSec = (scope == .all) ? max(0.0, layer.offsetMs) * 0.001 : 0.0

            let layerEffectiveSec: Double
            if !layer.isFullDecay {
                let envSec = (max(0.0, layer.attackMs) + max(0.0, layer.holdMs) + max(5.0, layer.decayMs)) * 0.001
                layerEffectiveSec = offsetSec + min(trimmedSec, envSec)
            } else {
                layerEffectiveSec = offsetSec + trimmedSec
            }

            if layerEffectiveSec > maxDurationSec {
                maxDurationSec = layerEffectiveSec
            }
        }

        guard layerMask != 0 else {
            throw OneShotRenderError.noAudioInSelection
        }

        if scope == .all && !ch.allIsFullDecay {
            let allEnvSec = (max(0.0, ch.allAttackMs) + max(0.0, ch.allHoldMs) + max(5.0, ch.allDecayMs)) * 0.001
            maxDurationSec = min(maxDurationSec, allEnvSec)
        }

        let tailMarginSec: Double = anyEqActive ? 0.08 : 0.02
        let clampedSec = min(max(maxDurationSec + tailMarginSec, 0.03), 30.0)
        let totalFrames = Int(ceil(clampedSec * renderSR))

        var outL = [Float](repeating: 0.0, count: totalFrames)
        var outR = [Float](repeating: 0.0, count: totalFrames)

        drumba_dsp_trigger_layers(offlineDSP, 0, 0, layerMask, 1.0, 0, false, false)

        var rendered = 0
        outL.withUnsafeMutableBufferPointer { lBuf in
            outR.withUnsafeMutableBufferPointer { rBuf in
                guard let lBase = lBuf.baseAddress, let rBase = rBuf.baseAddress else { return }
                while rendered < totalFrames {
                    let count = min(Int(blockSize), totalFrames - rendered)
                    drumba_dsp_render_stereo(
                        offlineDSP,
                        lBase.advanced(by: rendered),
                        rBase.advanced(by: rendered),
                        Int32(count)
                    )
                    rendered += count
                }
            }
        }

        _ = retainedBuffers.count // Keep buffers alive through render completion

        // Trim trailing dead silence below -80 dBFS with a 4ms safety tail
        let silenceThresh: Float = 0.0001
        var lastAudible = totalFrames - 1
        while lastAudible > 256 {
            if fabsf(outL[lastAudible]) > silenceThresh || fabsf(outR[lastAudible]) > silenceThresh {
                break
            }
            lastAudible -= 1
        }
        let safetyTail = Int(0.004 * renderSR)
        let finalFrames = min(totalFrames, max(256, lastAudible + safetyTail))

        guard let floatFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: renderSR,
            channels: 2,
            interleaved: false
        ), let pcmBuffer = AVAudioPCMBuffer(pcmFormat: floatFormat, frameCapacity: AVAudioFrameCount(finalFrames)),
           let dstData = pcmBuffer.floatChannelData else {
            throw OneShotRenderError.bufferAllocationFailed
        }

        pcmBuffer.frameLength = AVAudioFrameCount(finalFrames)
        memcpy(dstData[0], outL, finalFrames * MemoryLayout<Float>.size)
        memcpy(dstData[1], outR, finalFrames * MemoryLayout<Float>.size)

        // Apply gentle 2ms micro fade-out at the very end to prevent truncation clicks
        let fadeLen = min(finalFrames, max(16, Int(0.002 * renderSR)))
        for i in 0..<fadeLen {
            let idx = finalFrames - fadeLen + i
            let g = Float(fadeLen - 1 - i) / Float(max(1, fadeLen - 1))
            dstData[0][idx] *= g
            dstData[1][idx] *= g
        }

        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }

        let wavSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: renderSR,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        let outFile = try AVAudioFile(
            forWriting: destinationURL,
            settings: wavSettings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        try outFile.write(from: pcmBuffer)
    }

    // MARK: - Selection, Banks, Multi-Touch Hold Modifiers & Setters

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

    func renameChannel(_ newName: String, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, channels[channelIndex].name != trimmed else { return }
        channels[channelIndex].name = trimmed
        saveSessionImmediateAsync()
        notifyStatus("Renamed CH \(channelIndex + 1) → \(trimmed)")
    }

    func setChannelVolume(_ value: Float, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].volume = min(max(value, 0.0), 1.0)
        applyMixStates()
        scheduleAutosave()
    }

    func setChannelAllGainDb(_ db: Float, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        let clamped = min(max(db, -24.0), 12.0)
        channels[channelIndex].allGainDb = abs(clamped) < 0.05 ? 0.0 : clamped
        applyMixStates()
        scheduleAutosave()
    }

    func setChannelPan(_ value: Float, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        let clamped = min(max(value, -1.0), 1.0)
        channels[channelIndex].pan = abs(clamped) < 0.02 ? 0.0 : clamped
        applyMixStates()
        scheduleAutosave()
    }

    func setLayerPan(_ value: Float, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let clamped = min(max(value, -1.0), 1.0)
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].pan = abs(clamped) < 0.02 ? 0.0 : clamped
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func toggleChannelAllPolarity(channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].allInvertPolarity.toggle()
        applyMixStates()
        scheduleAutosave()
    }

    func toggleLayerPolarity(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].invertPolarity.toggle()
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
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

    func toggleLayerSolo(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        channels[channelIndex].slots[sIdx].layers[layerIndex].isSoloed.toggle()
        pushSlotLayerParamsToDSP(channelIndex: channelIndex, slot: slot)
        scheduleAutosave()
    }

    func toggleLayerMute(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        toggleLayerEnabled(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
    }

    func hasAnySoloedLayer(channelIndex: Int, slot: AuditionSlot) -> Bool {
        guard channelIndex >= 0, channelIndex < channels.count else { return false }
        return channels[channelIndex].slots[slot.rawValue].layers.contains(where: { $0.isSoloed })
    }

    func hasAnyMutedLayer(channelIndex: Int, slot: AuditionSlot) -> Bool {
        guard channelIndex >= 0, channelIndex < channels.count else { return false }
        return channels[channelIndex].slots[slot.rawValue].layers.contains(where: { $0.hasAudio && !$0.isEnabled })
    }

    func toggleChannelEnvelopeLock(channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].envelopeLocked.toggle()
        scheduleAutosave()
    }

    func setChannelChokeGroup(_ group: Int?, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].chokeGroup = group
        applyMixStates()
        scheduleAutosave()
    }

    func setChannelOutputBus(_ bus: Int, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].outputBus = min(max(bus, 0), Self.channelCount - 1)
        applyMixStates()
        scheduleAutosave()
    }

    // MARK: - Non-Destructive ALL AHD Envelope Controls

    func setChannelAllAttack(_ ms: Double, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].allAttackMs = min(max(ms, 0.0), 5000.0)
        applyMixStates()
        scheduleAutosave()
    }

    func setChannelAllHold(_ ms: Double, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].allHoldMs = min(max(ms, 0.0), DrumbaConstants.maxAllEnvelopeSpanMs)
        applyMixStates()
        scheduleAutosave()
    }

    func setChannelAllDecay(_ ms: Double, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].allDecayMs = min(max(ms, 5.0), DrumChannel.fullAllDecaySentinelMs)
        applyMixStates()
        scheduleAutosave()
    }

    func setChannelAllDecayFull(channelIndex: Int) {
        setChannelAllDecay(DrumChannel.fullAllDecaySentinelMs, channelIndex: channelIndex)
    }

    // MARK: - Independent ALL 3-Band Pre-EQ (5th EQ per Channel)

    func setChannelAllEQEnabled(_ enabled: Bool, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].allEqEnabled = enabled
        applyMixStates()
        scheduleAutosave()
    }

    func setChannelAllLowEQ(freq: Float, gain: Float, q: Float? = nil, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].allLowShelfFreq = min(max(freq, 20.0), 18000.0)
        channels[channelIndex].allLowShelfGain = min(max(gain, -24.0), 12.0)
        if let q = q {
            channels[channelIndex].allLowShelfQ = min(max(q, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
        }
        channels[channelIndex].allLowShelfHardCut = (channels[channelIndex].allLowShelfGain <= -23.5)
        channels[channelIndex].allLastTouchedEQBand = .lowShelf
        channels[channelIndex].allEqEnabled = true
        applyMixStates()
        scheduleAutosave()
    }

    func setChannelAllPeakEQ(freq: Float? = nil, gain: Float? = nil, q: Float? = nil, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        if let freq = freq { channels[channelIndex].allPeakFreq = min(max(freq, 20.0), 18000.0) }
        if let gain = gain { channels[channelIndex].allPeakGain = min(max(gain, -24.0), 12.0) }
        if let q = q { channels[channelIndex].allPeakQ = min(max(q, 0.3), 4.0) }
        channels[channelIndex].allLastTouchedEQBand = .peak
        channels[channelIndex].allEqEnabled = true
        applyMixStates()
        scheduleAutosave()
    }

    func setChannelAllHighEQ(freq: Float, gain: Float, q: Float? = nil, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].allHighShelfFreq = min(max(freq, 40.0), 20000.0)
        channels[channelIndex].allHighShelfGain = min(max(gain, -24.0), 12.0)
        if let q = q {
            channels[channelIndex].allHighShelfQ = min(max(q, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
        }
        channels[channelIndex].allHighShelfHardCut = (channels[channelIndex].allHighShelfGain <= -23.5)
        channels[channelIndex].allLastTouchedEQBand = .highShelf
        channels[channelIndex].allEqEnabled = true
        applyMixStates()
        scheduleAutosave()
    }

    func setChannelAllLastTouchedEQBand(_ band: EQBandTarget, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].allLastTouchedEQBand = band
    }

    func setChannelAllLowHardCut(_ enabled: Bool, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].allLowShelfHardCut = enabled
        channels[channelIndex].allLastTouchedEQBand = .lowShelf
        channels[channelIndex].allEqEnabled = true
        applyMixStates()
        scheduleAutosave()
    }

    func setChannelAllHighHardCut(_ enabled: Bool, channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].allHighShelfHardCut = enabled
        channels[channelIndex].allLastTouchedEQBand = .highShelf
        channels[channelIndex].allEqEnabled = true
        applyMixStates()
        scheduleAutosave()
    }

    // MARK: - Velocity & Layer Controls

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
        if triggerPreview { triggerChannel(channelIndex, velocity: Float(clamped) / 127.0) }
        scheduleAutosave()
    }

    func toggleMonoRetrigger(channelIndex: Int, slot: AuditionSlot) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        channels[channelIndex].slots[slot.rawValue].monoRetrigger.toggle()
        applyMixStates()
        scheduleAutosave()
    }

    func setLayerGainTrim(_ db: Float, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].gainTrimDb = min(max(db, -24.0), 12.0)
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerTrim(start: Double? = nil, end: Double? = nil, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        let oldStart = channels[channelIndex].slots[sIdx].layers[layerIndex].trimStart
        let oldEnd = channels[channelIndex].slots[sIdx].layers[layerIndex].trimEnd
        let isLoopOn = channels[channelIndex].slots[sIdx].layers[layerIndex].loopEnabled

        if let start = start {
            let curEnd = channels[channelIndex].slots[sIdx].layers[layerIndex].trimEnd
            let newStart = min(max(start, 0.0), curEnd - 0.03)
            channels[channelIndex].slots[sIdx].layers[layerIndex].trimStart = newStart
            if !isLoopOn && abs(channels[channelIndex].slots[sIdx].layers[layerIndex].loopStart - oldStart) < 0.0005 {
                channels[channelIndex].slots[sIdx].layers[layerIndex].loopStart = newStart
            }
        }
        if let end = end {
            let curStart = channels[channelIndex].slots[sIdx].layers[layerIndex].trimStart
            let newEnd = max(min(end, 1.0), curStart + 0.03)
            channels[channelIndex].slots[sIdx].layers[layerIndex].trimEnd = newEnd
            if !isLoopOn && abs(channels[channelIndex].slots[sIdx].layers[layerIndex].loopEnd - oldEnd) < 0.0005 {
                channels[channelIndex].slots[sIdx].layers[layerIndex].loopEnd = newEnd
            }
        }
        Self.clampLoopBounds(&channels[channelIndex].slots[sIdx].layers[layerIndex])
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerLoopRegion(start: Double? = nil, end: Double? = nil, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        var layer = channels[channelIndex].slots[sIdx].layers[layerIndex]
        let span = max(0.001, layer.trimEnd - layer.trimStart)
        let minLoop = min(span, layer.minLoopSpanNorm)

        if let start = start {
            let maxAllowedStart = max(layer.trimStart, layer.loopEnd - minLoop)
            layer.loopStart = min(max(start, layer.trimStart), maxAllowedStart)
        }
        if let end = end {
            let minAllowedEnd = min(layer.trimEnd, layer.loopStart + minLoop)
            layer.loopEnd = max(min(end, layer.trimEnd), minAllowedEnd)
        }
        Self.clampLoopBounds(&layer)
        channels[channelIndex].slots[sIdx].layers[layerIndex] = layer
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerAttack(_ ms: Double, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].attackMs = min(max(ms, 0.0), 500.0)
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerHold(_ ms: Double, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let clamped = min(max(ms, 0.0), DrumbaConstants.maxAllEnvelopeSpanMs)
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].holdMs = clamped
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerDecay(_ ms: Double, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let clamped = min(max(ms, 5.0), ChannelLayer.fullDecaySentinelMs)
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].decayMs = clamped
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerDecayFull(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        setLayerDecay(ChannelLayer.fullDecaySentinelMs, channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
    }

    func setLayerOffset(_ ms: Double, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let clamped = min(max(ms, 0.0), DrumbaConstants.maxOffsetMs)
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].offsetMs = clamped < 0.5 ? 0.0 : clamped
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerOneShot(_ enabled: Bool, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        let wasLooping = channels[channelIndex].slots[sIdx].layers[layerIndex].loopEnabled
        channels[channelIndex].slots[sIdx].layers[layerIndex].oneShotEnabled = enabled
        channels[channelIndex].slots[sIdx].layers[layerIndex].preLoopOneShotEnabled = enabled
        if enabled && wasLooping {
            drumba_dsp_release_channel(dsp, Int32(channelIndex), 0)
            channels[channelIndex].slots[sIdx].layers[layerIndex].loopEnabled = false
        }
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerLoop(_ enabled: Bool, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        var layer = channels[channelIndex].slots[sIdx].layers[layerIndex]
        if enabled {
            if !layer.loopEnabled {
                layer.preLoopOneShotEnabled = layer.oneShotEnabled
            }
            layer.loopEnabled = true
            layer.oneShotEnabled = false
            Self.clampLoopBounds(&layer)
            channels[channelIndex].slots[sIdx].layers[layerIndex] = layer
        } else {
            if layer.loopEnabled {
                drumba_dsp_release_channel(dsp, Int32(channelIndex), 0)
            }
            layer.loopEnabled = false
            layer.oneShotEnabled = layer.preLoopOneShotEnabled
            channels[channelIndex].slots[sIdx].layers[layerIndex] = layer
        }
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func toggleLayerReverse(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].reverseEnabled.toggle()
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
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
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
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
            pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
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

    func setLayerLowEQ(freq: Float, gain: Float, q: Float? = nil, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        let clampedFreq = min(max(freq, 20.0), 18000.0)
        let clampedGain = min(max(gain, -24.0), 12.0)
        channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfFreq = clampedFreq
        channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfGain = clampedGain
        if let q = q {
            channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfQ =
                min(max(q, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
        }
        channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfHardCut = (clampedGain <= -23.5)
        channels[channelIndex].slots[sIdx].layers[layerIndex].lastTouchedEQBand = .lowShelf
        if !channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled {
            channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = true
        }
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerPeakEQ(freq: Float? = nil, gain: Float? = nil, q: Float? = nil, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        if let freq = freq { channels[channelIndex].slots[sIdx].layers[layerIndex].peakFreq = min(max(freq, 20.0), 18000.0) }
        if let gain = gain { channels[channelIndex].slots[sIdx].layers[layerIndex].peakGain = min(max(gain, -24.0), 12.0) }
        if let q = q { channels[channelIndex].slots[sIdx].layers[layerIndex].peakQ = min(max(q, 0.3), 4.0) }
        channels[channelIndex].slots[sIdx].layers[layerIndex].lastTouchedEQBand = .peak
        if !channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled {
            channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = true
        }
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerHighEQ(freq: Float, gain: Float, q: Float? = nil, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        let clampedFreq = min(max(freq, 40.0), 20000.0)
        let clampedGain = min(max(gain, -24.0), 12.0)
        channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfFreq = clampedFreq
        channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfGain = clampedGain
        if let q = q {
            channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfQ =
                min(max(q, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
        }
        channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfHardCut = (clampedGain <= -23.5)
        channels[channelIndex].slots[sIdx].layers[layerIndex].lastTouchedEQBand = .highShelf
        if !channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled {
            channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = true
        }
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setLayerLastTouchedEQBand(_ band: EQBandTarget, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].lastTouchedEQBand = band
    }

    // MARK: - View Mode, Spectrum Freeze & Audition Kit Switching

    func setCenterViewMode(_ mode: CenterViewMode) {
        centerViewMode = mode
        if mode != .preEQ {
            pendingFreezeSpectrumReset = false
            for i in 0..<smoothedBars.count { smoothedBars[i] = 0.0 }
            meters.spectrumBars = smoothedBars
        }
    }

    func setFreezeEQSpectrum(_ enabled: Bool) {
        freezeEQSpectrum = enabled
        if !enabled {
            pendingFreezeSpectrumReset = false
        }
    }

    func toggleFreezeEQSpectrum() {
        setFreezeEQSpectrum(!freezeEQSpectrum)
    }

    func setGlobalAuditionSlot(_ slot: AuditionSlot) {
        guard globalAuditionSlot != slot else { return }
        stopAll()
        globalAuditionSlot = slot
        applyMixStates()
        showStatus("Kit Slot: \(slot.label)")
        scheduleAutosave()
    }

    func syncAllGraphsToGlobalSlot() {
        applyMixStates()
    }

    // MARK: - Audition Manager

    private func relocateSlot(from src: AuditionSlotRef, to dst: AuditionSlotRef, statusText: String) {
        guard src != dst,
              src.channelIndex >= 0, src.channelIndex < channels.count,
              dst.channelIndex >= 0, dst.channelIndex < channels.count else { return }
        stopChannel(src.channelIndex)
        stopChannel(dst.channelIndex)
        let oldDstBuffers = channels[dst.channelIndex].slots[dst.slot.rawValue].layers.compactMap { $0.rawBuffer }
        var moved = channels[src.channelIndex].slots[src.slot.rawValue]
        moved.roundRobinCursor = 0
        moved.lastTriggeredLayer = nil
        channels[dst.channelIndex].slots[dst.slot.rawValue] = moved
        channels[src.channelIndex].slots[src.slot.rawValue] = .empty()
        pushSlotToDSP(channelIndex: src.channelIndex, slot: src.slot)
        pushSlotToDSP(channelIndex: dst.channelIndex, slot: dst.slot)
        for buf in oldDstBuffers { retireBuffer(buf) }
        showStatus(statusText)
        saveSessionImmediateAsync()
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
        slotA.roundRobinCursor = 0; slotA.lastTriggeredLayer = nil
        slotB.roundRobinCursor = 0; slotB.lastTriggeredLayer = nil
        channels[a.channelIndex].slots[a.slot.rawValue] = slotB
        channels[b.channelIndex].slots[b.slot.rawValue] = slotA
        pushSlotToDSP(channelIndex: a.channelIndex, slot: a.slot)
        pushSlotToDSP(channelIndex: b.channelIndex, slot: b.slot)
        showStatus("Swapped \(shortRefLabel(a)) ⇄ \(shortRefLabel(b))")
        saveSessionImmediateAsync()
    }

    func clearSlot(_ ref: AuditionSlotRef) {
        guard ref.channelIndex >= 0, ref.channelIndex < channels.count else { return }
        stopChannel(ref.channelIndex)
        let oldBuffers = channels[ref.channelIndex].slots[ref.slot.rawValue].layers.compactMap { $0.rawBuffer }
        channels[ref.channelIndex].slots[ref.slot.rawValue] = .empty()
        pushSlotToDSP(channelIndex: ref.channelIndex, slot: ref.slot)
        for buf in oldBuffers { retireBuffer(buf) }
        showStatus("Cleared \(shortRefLabel(ref))")
        saveSessionImmediateAsync()
    }

    func shortRefLabel(_ ref: AuditionSlotRef) -> String {
        guard ref.channelIndex >= 0, ref.channelIndex < channels.count else { return "?" }
        return "CH\(ref.channelIndex + 1) \(channels[ref.channelIndex].name) [\(ref.slot.label)]"
    }

    // MARK: - Copy / Paste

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
            waveformBins: layer.waveformBins,
            waveformMinBins: layer.waveformMinBins,
            waveformMaxBins: layer.waveformMaxBins,
            trimStart: layer.trimStart,
            trimEnd: layer.trimEnd,
            loopStart: layer.loopStart,
            loopEnd: layer.loopEnd,
            reverseEnabled: layer.reverseEnabled,
            loopEnabled: layer.loopEnabled,
            oneShotEnabled: layer.oneShotEnabled,
            preLoopOneShotEnabled: layer.preLoopOneShotEnabled
        )
        let settingsData = LayerSettingsData(
            eqEnabled: layer.eqEnabled,
            invertPolarity: layer.invertPolarity,
            gainTrimDb: layer.gainTrimDb,
            pan: layer.pan,
            lowShelfFreq: layer.lowShelfFreq,
            lowShelfGain: layer.lowShelfGain,
            lowShelfQ: layer.lowShelfQ,
            lowShelfHardCut: layer.lowShelfHardCut,
            peakFreq: layer.peakFreq,
            peakGain: layer.peakGain,
            peakQ: layer.peakQ,
            highShelfFreq: layer.highShelfFreq,
            highShelfGain: layer.highShelfGain,
            highShelfQ: layer.highShelfQ,
            highShelfHardCut: layer.highShelfHardCut,
            pitchEnabled: layer.pitchEnabled,
            pitchSemitones: layer.pitchSemitones,
            steppedPitch: layer.steppedPitch,
            offsetMs: layer.offsetMs,
            attackMs: layer.attackMs,
            holdMs: layer.holdMs,
            decayMs: layer.decayMs,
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
        var soundChanged = false
        let sIdx = slot.rawValue
        let oldBuf = channels[channelIndex].slots[sIdx].layers[layerIndex].rawBuffer

        if (scope == .sound || scope == .soundAndSettings), let s = clipboard.sound {
            channels[channelIndex].slots[sIdx].layers[layerIndex].sampleName = s.sampleName
            channels[channelIndex].slots[sIdx].layers[layerIndex].relativeSampleFile = s.relativeSampleFile
            channels[channelIndex].slots[sIdx].layers[layerIndex].syntheticStarterIndex = s.syntheticStarterIndex
            channels[channelIndex].slots[sIdx].layers[layerIndex].rawBuffer = s.rawBuffer
            channels[channelIndex].slots[sIdx].layers[layerIndex].waveformBins = s.waveformBins
            channels[channelIndex].slots[sIdx].layers[layerIndex].waveformMinBins = s.waveformMinBins
            channels[channelIndex].slots[sIdx].layers[layerIndex].waveformMaxBins = s.waveformMaxBins
            channels[channelIndex].slots[sIdx].layers[layerIndex].trimStart = s.trimStart
            channels[channelIndex].slots[sIdx].layers[layerIndex].trimEnd = s.trimEnd
            channels[channelIndex].slots[sIdx].layers[layerIndex].loopStart = s.loopStart
            channels[channelIndex].slots[sIdx].layers[layerIndex].loopEnd = s.loopEnd
            channels[channelIndex].slots[sIdx].layers[layerIndex].reverseEnabled = s.reverseEnabled
            channels[channelIndex].slots[sIdx].layers[layerIndex].loopEnabled = s.loopEnabled
            channels[channelIndex].slots[sIdx].layers[layerIndex].oneShotEnabled = s.loopEnabled ? false : s.oneShotEnabled
            channels[channelIndex].slots[sIdx].layers[layerIndex].preLoopOneShotEnabled = s.preLoopOneShotEnabled
            channels[channelIndex].slots[sIdx].layers[layerIndex].isEnabled = (s.rawBuffer != nil)
            Self.clampLoopBounds(&channels[channelIndex].slots[sIdx].layers[layerIndex])
            applied = true
            soundChanged = true
        }

        if (scope == .settings || scope == .soundAndSettings), let cfg = clipboard.settings {
            channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = cfg.eqEnabled
            channels[channelIndex].slots[sIdx].layers[layerIndex].invertPolarity = cfg.invertPolarity
            channels[channelIndex].slots[sIdx].layers[layerIndex].gainTrimDb = cfg.gainTrimDb
            channels[channelIndex].slots[sIdx].layers[layerIndex].pan = cfg.pan
            channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfFreq = cfg.lowShelfFreq
            channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfGain = cfg.lowShelfGain
            channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfQ = cfg.lowShelfQ
            channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfHardCut = cfg.lowShelfHardCut
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakFreq = cfg.peakFreq
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakGain = cfg.peakGain
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakQ = cfg.peakQ
            channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfFreq = cfg.highShelfFreq
            channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfGain = cfg.highShelfGain
            channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfQ = cfg.highShelfQ
            channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfHardCut = cfg.highShelfHardCut
            channels[channelIndex].slots[sIdx].layers[layerIndex].pitchEnabled = cfg.pitchEnabled
            channels[channelIndex].slots[sIdx].layers[layerIndex].pitchSemitones = cfg.pitchSemitones
            channels[channelIndex].slots[sIdx].layers[layerIndex].steppedPitch = cfg.steppedPitch
            channels[channelIndex].slots[sIdx].layers[layerIndex].offsetMs = cfg.offsetMs
            if !channels[channelIndex].envelopeLocked || scope == .settings {
                channels[channelIndex].slots[sIdx].layers[layerIndex].attackMs = cfg.attackMs
                channels[channelIndex].slots[sIdx].layers[layerIndex].holdMs = cfg.holdMs
                channels[channelIndex].slots[sIdx].layers[layerIndex].decayMs = cfg.decayMs
            }
            channels[channelIndex].slots[sIdx].layers[layerIndex].velocityMin = cfg.velocityMin
            channels[channelIndex].slots[sIdx].layers[layerIndex].velocityMax = cfg.velocityMax
            applied = true
        }

        guard applied else { return }

        if soundChanged {
            if channels[channelIndex].slots[sIdx].layers[layerIndex].rawBuffer == nil {
                channels[channelIndex].slots[sIdx].layers[layerIndex].waveformBins = []
                channels[channelIndex].slots[sIdx].layers[layerIndex].waveformMinBins = []
                channels[channelIndex].slots[sIdx].layers[layerIndex].waveformMaxBins = []
            }
            pushLayerSampleToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
            retireBuffer(oldBuf)
        }
        pushSlotLayerParamsToDSP(channelIndex: channelIndex, slot: slot)

        let target = "CH\(channelIndex + 1) \(slot.label) L\(layerIndex + 1)"
        switch scope {
        case .sound: showStatus("Pasted Sound → \(target)")
        case .settings: showStatus("Pasted Settings → \(target)")
        case .soundAndSettings: showStatus("Pasted Sound + Settings → \(target)")
        }
        saveSessionImmediateAsync()
    }

    func clearClipboard() {
        clipboard = LayerClipboard()
        showStatus("Clipboard Cleared")
    }

    // MARK: - Save / Load / Session Persistence (Crash-Proof 3-Deep Atomic Rolling Store)

    func buildKitState(name: String? = nil) -> KitState {
        KitState(
            schemaVersion: 7,
            kitName: name ?? currentKitName,
            savedAt: Date(),
            bpm: bpm,
            selectedChannelId: selectedChannelId,
            selectedBank: selectedBank,
            globalAuditionSlot: globalAuditionSlot,
            channels: channels.map { ChannelState(from: $0) }
        )
    }

    func exportFullStateData() -> Data? { KitStorage.encode(buildKitState()) }

    func importFullStateData(_ data: Data) {
        do {
            applyKitState(try KitStorage.decode(data))
        } catch {
            lastError = "State import error: \(error.localizedDescription)"
        }
    }

    /// Debounced save for continuous slider/knob drags
    func scheduleAutosave() {
        guard !isRestoringState else { return }
        autosaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.writeSessionFileAsync() }
        autosaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    /// Immediate atomic rolling write for structural edits (sample loads, swaps, clears, pastes)
    func saveSessionImmediateAsync() {
        guard !isRestoringState else { return }
        autosaveWorkItem?.cancel()
        writeSessionFileAsync()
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
        savedKitSummaries = storage.loadAllSavedKitSummaries(tagCatalog: kitTagCatalog)
    }

    func saveKit(named rawName: String, withTags tags: [String]? = nil) {
        let snapshot = buildKitState(name: rawName)
        storage.saveKit(snapshot, named: rawName) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let cleanName):
                self.currentKitName = cleanName
                if let tags {
                    self.setKitTags(tags, forKitNamed: cleanName)
                }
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
            kitTagCatalog.tagsByKitName.removeValue(forKey: name)
            storage.saveKitTagCatalog(kitTagCatalog)
            refreshSavedKitList()
            showStatus("Deleted '\(name)'")
        } catch {
            lastError = "Delete error: \(error.localizedDescription)"
        }
    }

    // MARK: - Native Drum Kit Custom Tags (Filtered in Drum Kits Files & Tags)

    @discardableResult
    func createKitTag(_ rawName: String) -> String? {
        let clean = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if let existing = kitTagCatalog.catalogTags.first(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            return existing
        }
        kitTagCatalog.catalogTags.append(clean)
        kitTagCatalog.catalogTags.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        storage.saveKitTagCatalog(kitTagCatalog)
        return clean
    }

    func setKitTags(_ rawTags: [String], forKitNamed kitName: String) {
        var resolved: [String] = []
        for raw in rawTags {
            if let clean = createKitTag(raw), !resolved.contains(clean) {
                resolved.append(clean)
            }
        }
        if resolved.isEmpty {
            kitTagCatalog.tagsByKitName.removeValue(forKey: kitName)
        } else {
            kitTagCatalog.tagsByKitName[kitName] = resolved
        }
        storage.saveKitTagCatalog(kitTagCatalog)
    }

    func renameKitTag(_ oldName: String, to rawNewName: String) {
        let clean = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != oldName else { return }
        let target = kitTagCatalog.catalogTags.first(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) ?? clean

        kitTagCatalog.catalogTags.removeAll { $0 == oldName }
        if !kitTagCatalog.catalogTags.contains(target) {
            kitTagCatalog.catalogTags.append(target)
            kitTagCatalog.catalogTags.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }

        for (kit, tags) in kitTagCatalog.tagsByKitName {
            if tags.contains(oldName) {
                var next = tags.filter { $0 != oldName }
                if !next.contains(target) { next.append(target) }
                kitTagCatalog.tagsByKitName[kit] = next
            }
        }
        storage.saveKitTagCatalog(kitTagCatalog)
        refreshSavedKitList()
        showStatus("Renamed kit tag to \"\(target)\"")
    }

    func deleteKitTag(_ tag: String) {
        kitTagCatalog.catalogTags.removeAll { $0 == tag }
        for (kit, tags) in kitTagCatalog.tagsByKitName {
            let next = tags.filter { $0 != tag }
            if next.isEmpty {
                kitTagCatalog.tagsByKitName.removeValue(forKey: kit)
            } else {
                kitTagCatalog.tagsByKitName[kit] = next
            }
        }
        storage.saveKitTagCatalog(kitTagCatalog)
        refreshSavedKitList()
        showStatus("Deleted kit tag \"\(tag)\"")
    }

    func toggleKitTag(_ tag: String, onKitNamed kitName: String) {
        var tags = kitTagCatalog.tagsByKitName[kitName] ?? []
        if let idx = tags.firstIndex(of: tag) {
            tags.remove(at: idx)
        } else {
            let resolved = createKitTag(tag) ?? tag
            if !tags.contains(resolved) { tags.append(resolved) }
        }
        if tags.isEmpty {
            kitTagCatalog.tagsByKitName.removeValue(forKey: kitName)
        } else {
            kitTagCatalog.tagsByKitName[kitName] = tags
        }
        storage.saveKitTagCatalog(kitTagCatalog)
        refreshSavedKitList()
    }

    func kitCount(forTag tag: String) -> Int {
        savedKitSummaries.reduce(into: 0) { count, kit in
            if kit.userTags.contains(tag) { count += 1 }
        }
    }

    // MARK: - Drum Kit Inspect (Non-Destructive Channel Audition & Single-Channel Swap)

    func loadKitForInspect(named name: String) -> KitState? {
        try? storage.loadKit(named: name)
    }

    /// Auditions a channel from an inspected Drum Kit via the preview bus without mutating your active kit
    func auditionSavedKitChannel(kitState: KitState, sourceChannelIndex: Int, layerIndex: Int? = nil) {
        guard let savedCh = kitState.channels.first(where: { $0.id == sourceChannelIndex }),
              let mainSlot = savedCh.auditionSlots.first else { return }

        let targetLayer: LayerState? = {
            if let lIdx = layerIndex, lIdx >= 0, lIdx < mainSlot.layers.count {
                return mainSlot.layers[lIdx]
            }
            return mainSlot.layers.first(where: {
                $0.isEnabled && ($0.relativeSampleFile != nil || $0.syntheticStarterIndex != nil || $0.isSyntheticStarter)
            })
        }()

        guard let layer = targetLayer else { return }

        let auditionURL: URL? = {
            if let rel = layer.relativeSampleFile {
                let url = storage.sampleFileURL(for: rel)
                return FileManager.default.fileExists(atPath: url.path) ? url : nil
            }
            if let starterIdx = layer.syntheticStarterIndex ?? (layer.isSyntheticStarter ? sourceChannelIndex : nil) {
                return ensureCachedStarterPreviewURL(for: starterIdx)
            }
            return nil
        }()

        guard let fileURL = auditionURL else { return }

        let previewStub = SampleItem(
            id: UUID(),
            folderID: UUID(),
            relativePath: layer.sampleName,
            fileName: layer.sampleName,
            subfolderPath: kitState.kitName,
            fileSize: 0,
            modifiedAt: kitState.savedAt,
            sampleRate: 44_100,
            channelCount: 2,
            durationSec: 0.35,
            waveformBins: [],
            galaxy: .kicks,
            normalizedX: 0,
            normalizedY: 0,
            normalizedZ: 0,
            traditionalWildScore: 0.5,
            brightness: 0.5,
            autoTags: [],
            userTags: []
        )

        MainActor.assumeIsolated {
            self.previewBus.audition(sample: previewStub, fileURL: fileURL, forcePlay: true, bypassShaping: true)
        }
    }

    private func ensureCachedStarterPreviewURL(for starterIndex: Int) -> URL? {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("DrumbaStarterPreviews", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        let url = tmpDir.appendingPathComponent("starter_\(starterIndex).wav")
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        guard let buf = makeSyntheticSample(for: starterIndex, format: starterFormat) else { return nil }
        do {
            let outFile = try AVAudioFile(forWriting: url, settings: starterFormat.settings)
            try outFile.write(from: buf)
            return url
        } catch {
            return nil
        }
    }

    /// Swaps all layers & slot settings from an inspected kit channel straight into any active channel/slot (MAIN / A / B / C)
    func swapChannelFromSavedKit(
        kitState: KitState,
        sourceChannelIndex: Int,
        toTargetChannel targetChIdx: Int,
        targetSlot: AuditionSlot
    ) {
        guard targetChIdx >= 0, targetChIdx < channels.count,
              let savedCh = kitState.channels.first(where: { $0.id == sourceChannelIndex }),
              let savedSlot = savedCh.auditionSlots.first else {
            reportError("Could not read channel from '\(kitState.kitName)'.")
            return
        }

        stopChannel(targetChIdx)
        let sIdx = targetSlot.rawValue
        let oldBuffers = channels[targetChIdx].slots[sIdx].layers.compactMap { $0.rawBuffer }

        var newSlotData = AuditionSlotData.empty()
        newSlotData.activeLayerIndex = min(max(savedSlot.activeLayerIndex, -1), Self.layerCount - 1)
        newSlotData.editLayerIndex = min(max(savedSlot.editLayerIndex, 0), Self.layerCount - 1)
        newSlotData.layerPlayMode = savedSlot.layerPlayMode
        newSlotData.autoSplitVelocity = savedSlot.autoSplitVelocity
        newSlotData.velocityToVolume = savedSlot.velocityToVolume
        newSlotData.testVelocity = min(max(savedSlot.testVelocity, 1), 127)
        newSlotData.monoRetrigger = savedSlot.monoRetrigger

        for lIdx in 0..<Self.layerCount {
            guard lIdx < savedSlot.layers.count else { continue }
            let s = savedSlot.layers[lIdx]
            var layer = ChannelLayer()
            layer.sampleName = s.sampleName
            layer.relativeSampleFile = s.relativeSampleFile
            layer.syntheticStarterIndex = s.syntheticStarterIndex ?? (s.isSyntheticStarter ? sourceChannelIndex : nil)
            layer.isEnabled = s.isEnabled
            layer.isSoloed = s.isSoloed
            layer.eqEnabled = s.eqEnabled
            layer.pitchEnabled = s.pitchEnabled
            layer.trimStart = min(max(s.trimStart, 0.0), 0.97)
            layer.trimEnd = min(max(s.trimEnd, layer.trimStart + 0.03), 1.0)
            layer.loopStart = s.loopStart
            layer.loopEnd = s.loopEnd
            layer.loopEnabled = s.loopEnabled
            layer.reverseEnabled = s.reverseEnabled
            layer.invertPolarity = s.invertPolarity
            layer.gainTrimDb = min(max(s.gainTrimDb, -24.0), 12.0)
            layer.pan = min(max(s.pan, -1.0), 1.0)
            layer.pitchSemitones = min(max(s.pitchSemitones, -12.0), 12.0)
            layer.steppedPitch = s.steppedPitch
            layer.oneShotEnabled = s.loopEnabled ? false : s.oneShotEnabled
            layer.preLoopOneShotEnabled = s.preLoopOneShotEnabled
            layer.offsetMs = min(max(s.offsetMs, 0.0), DrumbaConstants.maxOffsetMs)
            layer.velocityMin = min(max(s.velocityMin, 1), 127)
            layer.velocityMax = min(max(s.velocityMax, layer.velocityMin), 127)
            layer.lowShelfFreq = min(max(s.lowShelfFreq, 20.0), 18000.0)
            layer.lowShelfGain = min(max(s.lowShelfGain, -24.0), 12.0)
            layer.lowShelfQ = min(max(s.lowShelfQ, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
            layer.lowShelfHardCut = s.lowShelfHardCut
            layer.peakFreq = min(max(s.peakFreq, 20.0), 18000.0)
            layer.peakGain = min(max(s.peakGain, -24.0), 12.0)
            layer.peakQ = min(max(s.peakQ, 0.3), 4.0)
            layer.highShelfFreq = min(max(s.highShelfFreq, 40.0), 20000.0)
            layer.highShelfGain = min(max(s.highShelfGain, -24.0), 12.0)
            layer.highShelfQ = min(max(s.highShelfQ, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
            layer.highShelfHardCut = s.highShelfHardCut
            layer.lastTouchedEQBand = s.lastTouchedEQBand
            layer.attackMs = min(max(s.attackMs, 0.0), 500.0)
            layer.holdMs = min(max(s.holdMs, 0.0), DrumbaConstants.maxAllEnvelopeSpanMs)
            if (kitState.schemaVersion < 3 && s.decayMs >= 1995.0)
                || (kitState.schemaVersion < 7 && s.decayMs >= 59_995.0) {
                layer.decayMs = ChannelLayer.fullDecaySentinelMs
            } else {
                layer.decayMs = min(max(s.decayMs, 5.0), ChannelLayer.fullDecaySentinelMs)
            }

            if let rel = s.relativeSampleFile {
                let sampleURL = storage.sampleFileURL(for: rel)
                if let buf = readAudioFile(at: sampleURL) {
                    let wave = Self.computeWaveformData(from: buf, binCount: Self.waveformBinCount)
                    layer.rawBuffer = buf
                    layer.waveformBins = wave.absPeaks
                    layer.waveformMinBins = wave.mins
                    layer.waveformMaxBins = wave.maxs
                } else {
                    layer.isEnabled = false
                }
            } else if let starterIdx = layer.syntheticStarterIndex {
                if let buf = makeSyntheticSample(for: starterIdx, format: starterFormat) {
                    let wave = Self.computeWaveformData(from: buf, binCount: Self.waveformBinCount)
                    layer.rawBuffer = buf
                    layer.waveformBins = wave.absPeaks
                    layer.waveformMinBins = wave.mins
                    layer.waveformMaxBins = wave.maxs
                }
            }

            if layer.rawBuffer == nil { layer.isEnabled = false }
            Self.clampLoopBounds(&layer)
            newSlotData.layers[lIdx] = layer
        }

        channels[targetChIdx].slots[sIdx] = newSlotData

        if targetSlot == .main {
            channels[targetChIdx].allGainDb = min(max(savedCh.allGainDb, -24.0), 12.0)
            channels[targetChIdx].pan = min(max(savedCh.pan, -1.0), 1.0)
            channels[targetChIdx].allInvertPolarity = savedCh.allInvertPolarity
            channels[targetChIdx].allAttackMs = min(max(savedCh.allAttackMs, 0.0), 5000.0)
            channels[targetChIdx].allHoldMs = min(max(savedCh.allHoldMs, 0.0), DrumbaConstants.maxAllEnvelopeSpanMs)
            channels[targetChIdx].allDecayMs = (kitState.schemaVersion < 7 && savedCh.allDecayMs >= 29_995.0)
                ? DrumChannel.fullAllDecaySentinelMs
                : min(max(savedCh.allDecayMs, 5.0), DrumChannel.fullAllDecaySentinelMs)
            channels[targetChIdx].allEqEnabled = savedCh.allEqEnabled
            channels[targetChIdx].allLowShelfFreq = min(max(savedCh.allLowShelfFreq, 20.0), 18000.0)
            channels[targetChIdx].allLowShelfGain = min(max(savedCh.allLowShelfGain, -24.0), 12.0)
            channels[targetChIdx].allLowShelfQ = min(max(savedCh.allLowShelfQ, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
            channels[targetChIdx].allLowShelfHardCut = savedCh.allLowShelfHardCut
            channels[targetChIdx].allPeakFreq = min(max(savedCh.allPeakFreq, 20.0), 18000.0)
            channels[targetChIdx].allPeakGain = min(max(savedCh.allPeakGain, -24.0), 12.0)
            channels[targetChIdx].allPeakQ = min(max(savedCh.allPeakQ, 0.3), 4.0)
            channels[targetChIdx].allHighShelfFreq = min(max(savedCh.allHighShelfFreq, 40.0), 20000.0)
            channels[targetChIdx].allHighShelfGain = min(max(savedCh.allHighShelfGain, -24.0), 12.0)
            channels[targetChIdx].allHighShelfQ = min(max(savedCh.allHighShelfQ, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
            channels[targetChIdx].allHighShelfHardCut = savedCh.allHighShelfHardCut
        }

        applyMixStates()
        pushSlotToDSP(channelIndex: targetChIdx, slot: targetSlot)
        for buf in oldBuffers { retireBuffer(buf) }

        MainActor.assumeIsolated { self.previewBus.stop() }
        triggerAllLayersInSlot(channelIndex: targetChIdx, slot: targetSlot)
        showStatus("Swapped \(savedCh.name) → CH\(targetChIdx + 1) [\(targetSlot.label)]")
        saveSessionImmediateAsync()
    }

    func resetToInitKit() {
        stopAll()
        isRestoringState = true
        defer { isRestoringState = false }
        let oldBuffers = collectAllRawBuffers()
        channels = makeDefaultChannelArray()
        currentKitName = "SONG KIT"
        bpm = 133.0
        selectedBank = 0
        selectedChannelId = 0
        globalAuditionSlot = .main
        populateDefaultStarterBuffers()
        pushAllStateToDSP()
        for buf in oldBuffers { retireBuffer(buf) }
        drumba_dsp_set_meter_channel(dsp, 0)
        resetMeterDisplays()
        writeSessionFileAsync()
        lastError = nil
        showStatus("Reset to Init Kit")
    }

    @discardableResult
    private func restoreLastSessionIfAvailable() -> Bool {
        let sentinelKey = "drumba.crash_sentinel.session_restore_active"
        let defaults = UserDefaults.standard

        if defaults.bool(forKey: sentinelKey) {
            defaults.set(false, forKey: sentinelKey)
            DrumbaCrashReporter.shared.recordSentinelEvent(
                category: "Session Restore Safe Mode",
                details: "Detected an unclean exit while restoring the previous kit session. Booted safely into Init Kit to prevent soft-lock."
            )
            lastError = "Safe boot: Previous session crashed on load."
            return false
        }

        defaults.set(true, forKey: sentinelKey)
        defer { defaults.set(false, forKey: sentinelKey) }

        do {
            guard let state = try storage.loadSessionIfAvailable() else { return false }
            applyKitState(state)
            return true
        } catch {
            DrumbaCrashReporter.shared.recordSentinelEvent(
                category: "Session Restore Decode Error",
                details: error.localizedDescription
            )
            lastError = "Session restore error: \(error.localizedDescription)"
            return false
        }
    }

    private func collectAllRawBuffers() -> [AVAudioPCMBuffer] {
        var result: [AVAudioPCMBuffer] = []
        for ch in channels {
            for slot in ch.slots {
                for layer in slot.layers {
                    if let buf = layer.rawBuffer { result.append(buf) }
                }
            }
        }
        return result
    }

    func applyKitState(_ state: KitState) {
        stopAll()
        isRestoringState = true
        defer { isRestoringState = false }

        let oldBuffers = collectAllRawBuffers()
        var missingFiles: [String] = []
        var rebuilt = makeDefaultChannelArray()

        for savedCh in state.channels {
            let chIdx = savedCh.id
            guard chIdx >= 0, chIdx < Self.channelCount else { continue }

            rebuilt[chIdx].name = savedCh.name
            rebuilt[chIdx].chokeGroup = savedCh.chokeGroup
            rebuilt[chIdx].outputBus = min(max(savedCh.outputBus, 0), Self.channelCount - 1)
            rebuilt[chIdx].volume = min(max(savedCh.volume, 0.0), 1.0)
            rebuilt[chIdx].allGainDb = min(max(savedCh.allGainDb, -24.0), 12.0)
            rebuilt[chIdx].pan = min(max(savedCh.pan, -1.0), 1.0)
            rebuilt[chIdx].isMuted = savedCh.isMuted
            rebuilt[chIdx].isSoloed = savedCh.isSoloed
            rebuilt[chIdx].envelopeLocked = savedCh.envelopeLocked
            rebuilt[chIdx].allInvertPolarity = savedCh.allInvertPolarity
            rebuilt[chIdx].allAttackMs = min(max(savedCh.allAttackMs, 0.0), 5000.0)
            rebuilt[chIdx].allHoldMs = min(max(savedCh.allHoldMs, 0.0), DrumbaConstants.maxAllEnvelopeSpanMs)

            if state.schemaVersion < 7 && savedCh.allDecayMs >= 29_995.0 {
                rebuilt[chIdx].allDecayMs = DrumChannel.fullAllDecaySentinelMs
            } else {
                rebuilt[chIdx].allDecayMs = min(max(savedCh.allDecayMs, 5.0), DrumChannel.fullAllDecaySentinelMs)
            }

            rebuilt[chIdx].allEqEnabled = savedCh.allEqEnabled
            rebuilt[chIdx].allLowShelfFreq = min(max(savedCh.allLowShelfFreq, 20.0), 18000.0)
            rebuilt[chIdx].allLowShelfGain = min(max(savedCh.allLowShelfGain, -24.0), 12.0)
            rebuilt[chIdx].allLowShelfQ = min(max(savedCh.allLowShelfQ, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
            rebuilt[chIdx].allLowShelfHardCut = savedCh.allLowShelfHardCut
            rebuilt[chIdx].allPeakFreq = min(max(savedCh.allPeakFreq, 20.0), 18000.0)
            rebuilt[chIdx].allPeakGain = min(max(savedCh.allPeakGain, -24.0), 12.0)
            rebuilt[chIdx].allPeakQ = min(max(savedCh.allPeakQ, 0.3), 4.0)
            rebuilt[chIdx].allHighShelfFreq = min(max(savedCh.allHighShelfFreq, 40.0), 20000.0)
            rebuilt[chIdx].allHighShelfGain = min(max(savedCh.allHighShelfGain, -24.0), 12.0)
            rebuilt[chIdx].allHighShelfQ = min(max(savedCh.allHighShelfQ, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
            rebuilt[chIdx].allHighShelfHardCut = savedCh.allHighShelfHardCut
            rebuilt[chIdx].allLastTouchedEQBand = savedCh.allLastTouchedEQBand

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
                    layer.isSoloed = s.isSoloed
                    layer.eqEnabled = s.eqEnabled
                    layer.pitchEnabled = s.pitchEnabled
                    layer.trimStart = min(max(s.trimStart, 0.0), 0.97)
                    layer.trimEnd = min(max(s.trimEnd, layer.trimStart + 0.03), 1.0)
                    layer.loopStart = s.loopStart
                    layer.loopEnd = s.loopEnd
                    layer.loopEnabled = s.loopEnabled
                    layer.reverseEnabled = s.reverseEnabled
                    layer.invertPolarity = s.invertPolarity
                    layer.gainTrimDb = min(max(s.gainTrimDb, -24.0), 12.0)
                    layer.pan = min(max(s.pan, -1.0), 1.0)
                    layer.pitchSemitones = min(max(s.pitchSemitones, -12.0), 12.0)
                    layer.steppedPitch = s.steppedPitch
                    layer.oneShotEnabled = s.loopEnabled ? false : s.oneShotEnabled
                    layer.preLoopOneShotEnabled = s.preLoopOneShotEnabled
                    layer.offsetMs = min(max(s.offsetMs, 0.0), DrumbaConstants.maxOffsetMs)
                    layer.velocityMin = min(max(s.velocityMin, 1), 127)
                    layer.velocityMax = min(max(s.velocityMax, layer.velocityMin), 127)
                    layer.lowShelfFreq = min(max(s.lowShelfFreq, 20.0), 18000.0)
                    layer.lowShelfGain = min(max(s.lowShelfGain, -24.0), 12.0)
                    layer.lowShelfQ = min(max(s.lowShelfQ, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
                    layer.lowShelfHardCut = s.lowShelfHardCut
                    layer.peakFreq = min(max(s.peakFreq, 20.0), 18000.0)
                    layer.peakGain = min(max(s.peakGain, -24.0), 12.0)
                    layer.peakQ = min(max(s.peakQ, 0.3), 4.0)
                    layer.highShelfFreq = min(max(s.highShelfFreq, 40.0), 20000.0)
                    layer.highShelfGain = min(max(s.highShelfGain, -24.0), 12.0)
                    layer.highShelfQ = min(max(s.highShelfQ, DrumbaConstants.minShelfQ), DrumbaConstants.maxShelfQ)
                    layer.highShelfHardCut = s.highShelfHardCut
                    layer.lastTouchedEQBand = s.lastTouchedEQBand
                    layer.attackMs = min(max(s.attackMs, 0.0), 500.0)
                    layer.holdMs = min(max(s.holdMs, 0.0), DrumbaConstants.maxAllEnvelopeSpanMs)

                    if (state.schemaVersion < 3 && s.decayMs >= 1995.0)
                        || (state.schemaVersion < 7 && s.decayMs >= 59_995.0) {
                        layer.decayMs = ChannelLayer.fullDecaySentinelMs
                    } else {
                        layer.decayMs = min(max(s.decayMs, 5.0), ChannelLayer.fullDecaySentinelMs)
                    }

                    if let rel = s.relativeSampleFile {
                        let sampleURL = storage.sampleFileURL(for: rel)
                        if let buf = readAudioFile(at: sampleURL) {
                            let wave = Self.computeWaveformData(from: buf, binCount: Self.waveformBinCount)
                            layer.rawBuffer = buf
                            layer.waveformBins = wave.absPeaks
                            layer.waveformMinBins = wave.mins
                            layer.waveformMaxBins = wave.maxs
                        } else {
                            missingFiles.append(s.sampleName)
                            layer.isEnabled = false
                            layer.eqEnabled = false
                            layer.pitchEnabled = false
                        }
                    } else if let starterIdx = layer.syntheticStarterIndex {
                        if let buf = makeSyntheticSample(for: starterIdx, format: starterFormat) {
                            let wave = Self.computeWaveformData(from: buf, binCount: Self.waveformBinCount)
                            layer.rawBuffer = buf
                            layer.waveformBins = wave.absPeaks
                            layer.waveformMinBins = wave.mins
                            layer.waveformMaxBins = wave.maxs
                        }
                    }

                    if layer.rawBuffer == nil { layer.isEnabled = false }
                    Self.clampLoopBounds(&layer)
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

        pushAllStateToDSP()
        for buf in oldBuffers { retireBuffer(buf) }

        drumba_dsp_set_meter_channel(dsp, Int32(selectedChannelId))
        resetMeterDisplays()

        if !missingFiles.isEmpty {
            lastError = "Missing sample(s): \(missingFiles.prefix(2).joined(separator: ", "))"
        } else {
            lastError = nil
        }
    }

    // MARK: - Selection, Bypass & Layer Resolution

    func selectChannel(_ idx: Int) {
        guard idx >= 0, idx < channels.count else { return }
        selectedChannelId = idx
        drumba_dsp_set_meter_channel(dsp, Int32(idx))
        resetSelectedStripMeterDisplays()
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

    func setEditLayerIndex(_ layerIndex: Int, for channelIndex: Int, slot: AuditionSlot? = nil) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = (slot ?? globalAuditionSlot).rawValue
        channels[channelIndex].slots[sIdx].editLayerIndex = layerIndex
        scheduleAutosave()
    }

    func toggleLayerEnabled(channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        let sIdx = slot.rawValue
        channels[channelIndex].slots[sIdx].layers[layerIndex].isEnabled.toggle()
        if !channels[channelIndex].slots[sIdx].layers[layerIndex].isEnabled {
            drumba_dsp_stop_layer(dsp, Int32(channelIndex), Int32(layerIndex))
        }
        pushSlotLayerParamsToDSP(channelIndex: channelIndex, slot: slot)
        scheduleAutosave()
    }

    func setEQEnabled(_ enabled: Bool, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].eqEnabled = enabled
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        scheduleAutosave()
    }

    func setPitchEnabled(_ enabled: Bool, channelIndex: Int, slot: AuditionSlot, layerIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        channels[channelIndex].slots[slot.rawValue].layers[layerIndex].pitchEnabled = enabled
        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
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
        let oldBuf = channels[channelIndex].slots[sIdx].layers[layerIndex].rawBuffer

        let defaultZones: [(Int, Int)] = [(1, 32), (33, 64), (65, 96), (97, 127)]
        var empty = ChannelLayer()
        empty.velocityMin = defaultZones[layerIndex].0
        empty.velocityMax = defaultZones[layerIndex].1
        channels[channelIndex].slots[sIdx].layers[layerIndex] = empty
        channels[channelIndex].slots[sIdx].roundRobinCursor = 0
        if channels[channelIndex].slots[sIdx].lastTriggeredLayer == layerIndex {
            channels[channelIndex].slots[sIdx].lastTriggeredLayer = nil
        }

        pushLayerSampleToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        pushSlotLayerParamsToDSP(channelIndex: channelIndex, slot: slot)
        retireBuffer(oldBuf)
        showStatus("Cleared CH\(channelIndex + 1) [\(slot.label)] L\(layerIndex + 1)")
        saveSessionImmediateAsync()
    }

    func activeLayerIndices(for channelIndex: Int, slot: AuditionSlot) -> [Int] {
        guard channelIndex >= 0, channelIndex < channels.count else { return [] }
        let layers = channels[channelIndex].slots[slot.rawValue].layers
        let anySolo = layers.contains(where: { $0.isSoloed && $0.isEnabled && $0.hasAudio })
        return (0..<Self.layerCount).filter {
            let l = layers[$0]
            let soloPass = anySolo ? l.isSoloed : true
            return l.isEnabled && l.hasAudio && soloPass
        }
    }

    private func resolveLayersToTrigger(channelIndex: Int, slot: AuditionSlot, velocity: Float) -> [Int] {
        let sIdx = slot.rawValue
        let slotData = channels[channelIndex].slots[sIdx]
        let anySolo = slotData.layers.contains(where: { $0.isSoloed && $0.isEnabled && $0.hasAudio })

        if slotData.activeLayerIndex >= 0 && slotData.activeLayerIndex < Self.layerCount {
            let l = slotData.layers[slotData.activeLayerIndex]
            let soloPass = anySolo ? l.isSoloed : true
            if l.isEnabled && l.hasAudio && soloPass {
                return [slotData.activeLayerIndex]
            }
            if slot != globalAuditionSlot, let primary = slotData.primaryLayerIndex,
               slotData.layers[primary].isEnabled, slotData.layers[primary].hasAudio {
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
            return active.randomElement().map { [$0] } ?? []
        case .randomNoRepeat:
            let pool: [Int]
            if active.count > 1, let last = slotData.lastTriggeredLayer {
                let filtered = active.filter { $0 != last }
                pool = filtered.isEmpty ? active : filtered
            } else {
                pool = active
            }
            return pool.randomElement().map { [$0] } ?? []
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

    // MARK: - 60 FPS Lock-Free Metering, FFT Spectrum & Telemetry

    private func resetSelectedStripMeterDisplays() {
        pendingFreezeSpectrumReset = false
        for i in 0..<smoothedBars.count { smoothedBars[i] = 0.0 }
        meters.level = 0.0
        meters.levelL = 0.0
        meters.levelR = 0.0
        meters.spectrumBars = smoothedBars
    }

    private func resetMeterDisplays() {
        resetSelectedStripMeterDisplays()
        meters.masterLevel = 0.0
        meters.masterLevelL = 0.0
        meters.masterLevelR = 0.0
        for i in 0..<chMeterScratch.count { chMeterScratch[i] = 0.0 }
        meters.channelLevels = chMeterScratch
    }

    fileprivate func pollMetersAndTelemetry() {
        flushRetiredBuffers()

        var rawL: Float = 0.0
        var rawR: Float = 0.0
        drumba_dsp_read_meter_stereo(dsp, &rawL, &rawR)
        let cleanL: Float = rawL < 0.001 ? 0.0 : rawL
        let cleanR: Float = rawR < 0.001 ? 0.0 : rawR
        let peakLR = max(cleanL, cleanR)
        if abs(meters.levelL - cleanL) > 0.002 || (cleanL == 0.0 && meters.levelL != 0.0) { meters.levelL = cleanL }
        if abs(meters.levelR - cleanR) > 0.002 || (cleanR == 0.0 && meters.levelR != 0.0) { meters.levelR = cleanR }
        if abs(meters.level - peakLR) > 0.002 || (peakLR == 0.0 && meters.level != 0.0) { meters.level = peakLR }

        var rawML: Float = 0.0
        var rawMR: Float = 0.0
        drumba_dsp_read_master_meter_stereo(dsp, &rawML, &rawMR)
        let cleanML: Float = rawML < 0.001 ? 0.0 : rawML
        let cleanMR: Float = rawMR < 0.001 ? 0.0 : rawMR
        let peakMLR = max(cleanML, cleanMR)
        if abs(meters.masterLevelL - cleanML) > 0.002 || (cleanML == 0.0 && meters.masterLevelL != 0.0) { meters.masterLevelL = cleanML }
        if abs(meters.masterLevelR - cleanMR) > 0.002 || (cleanMR == 0.0 && meters.masterLevelR != 0.0) { meters.masterLevelR = cleanMR }
        if abs(meters.masterLevel - peakMLR) > 0.002 || (peakMLR == 0.0 && meters.masterLevel != 0.0) { meters.masterLevel = peakMLR }

        drumba_dsp_read_channel_meters(dsp, &chMeterScratch, Int32(Self.channelCount))
        var anyChChanged = false
        for i in 0..<Self.channelCount {
            let val: Float = chMeterScratch[i] < 0.001 ? 0.0 : chMeterScratch[i]
            chMeterScratch[i] = val
            let prev = meters.channelLevels[i]
            if abs(prev - val) > 0.003 || (val == 0.0 && prev != 0.0) {
                anyChChanged = true
            }
        }
        if anyChChanged { meters.channelLevels = chMeterScratch }

        perfPollCounter += 1
        if perfPollCounter >= 10 {
            perfPollCounter = 0
            meters.dspLoad = drumba_dsp_read_dsp_load(dsp)
            meters.cpuUsage = Self.currentProcessCPUUsage()
        }

        guard centerViewMode == .preEQ, let setup = fftSetup else { return }
        let readCount = Int(drumba_dsp_read_meter_ring(dsp, &tapMono, Int32(Self.fftSize)))
        guard readCount == Self.fftSize else { return }

        var ringPeak: Float = 0.0
        vDSP_maxmgv(tapMono, 1, &ringPeak, vDSP_Length(Self.fftSize))
        let anyBarLit = smoothedBars.contains(where: { $0 > 0.002 })

        if ringPeak < 1e-6 {
            if freezeEQSpectrum || !anyBarLit { return }
            for bar in 0..<Self.spectrumBarCount {
                let decayed = smoothedBars[bar] * 0.84
                smoothedBars[bar] = decayed < 0.002 ? 0.0 : decayed
            }
            meters.spectrumBars = smoothedBars
            return
        }

        if freezeEQSpectrum && pendingFreezeSpectrumReset {
            for bar in 0..<Self.spectrumBarCount { smoothedBars[bar] = 0.0 }
            pendingFreezeSpectrumReset = false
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
        let sr = Float(drumba_dsp_sample_rate(dsp))
        let nyquist = max(1000.0, sr * 0.5)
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
            } else if !freezeEQSpectrum {
                let decayed = smoothedBars[bar] * 0.84 + normBar * 0.16
                smoothedBars[bar] = decayed < 0.002 ? 0.0 : decayed
            }
        }

        meters.spectrumBars = smoothedBars
    }

    private static func currentProcessCPUUsage() -> Float {
        var threadList: thread_act_array_t?
        var threadCount: mach_msg_type_number_t = 0
        let kr = task_threads(mach_task_self_, &threadList, &threadCount)
        guard kr == KERN_SUCCESS, let threads = threadList else { return 0.0 }
        defer {
            let size = vm_size_t(Int(threadCount) * MemoryLayout<thread_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threads), size)
        }
        var totalUsage: Float = 0.0
        for i in 0..<Int(threadCount) {
            var info = thread_basic_info()
            var infoCount = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
            let infoKr = withUnsafeMutablePointer(to: &info) { ptr in
                ptr.withMemoryRebound(to: integer_t.self, capacity: Int(infoCount)) { intPtr in
                    thread_info(threads[i], thread_flavor_t(THREAD_BASIC_INFO), intPtr, &infoCount)
                }
            }
            if infoKr == KERN_SUCCESS && (info.flags & TH_FLAGS_IDLE) == 0 {
                totalUsage += Float(info.cpu_usage) / Float(TH_USAGE_SCALE)
            }
        }
        return totalUsage
    }

    // MARK: - Triggering, Gate Release, Offset & Choke Groups

    func triggerChannel(
        _ channelIndex: Int,
        velocity: Float? = nil,
        slotOverride: AuditionSlot? = nil,
        sampleOffset: Int32 = 0
    ) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        if attachHardwareOutput && !engine.isRunning { startEngineIfNeeded() }

        let slot = slotOverride ?? globalAuditionSlot
        let sIdx = slot.rawValue
        let ch = channels[channelIndex]
        let slotData = ch.slots[sIdx]
        let clampedVel = min(max(velocity ?? (Float(slotData.testVelocity) / 127.0), 0.0), 1.0)
        let midiVel = max(1, min(127, Int(round(clampedVel * 127.0))))

        let targets = resolveLayersToTrigger(channelIndex: channelIndex, slot: slot, velocity: clampedVel)
        channels[channelIndex].slots[sIdx].lastVelocity = midiVel
        guard !targets.isEmpty else { return }

        if channelIndex == selectedChannelId && freezeEQSpectrum {
            pendingFreezeSpectrumReset = true
        }

        var layerMask: UInt32 = 0
        for lIdx in targets { layerMask |= (1 << UInt32(lIdx)) }
        let velGain = slotData.velocityToVolume ? max(0.04, pow(clampedVel, 1.8)) : 1.0

        drumba_dsp_trigger_layers(
            dsp,
            Int32(channelIndex),
            Int32(sIdx),
            layerMask,
            velGain,
            sampleOffset,
            slotOverride == nil,
            slotData.monoRetrigger
        )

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
        activeLayerFlash[channelIndex] = nil

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            guard let self = self, self.flashTokens[channelIndex] == token else { return }
            self.activePads.remove(channelIndex)
        }

        for lIdx in targets {
            let delaySec = max(0.0, slotData.layers[lIdx].offsetMs) / 1000.0
            let fireFlash = { [weak self] in
                guard let self = self, self.flashTokens[channelIndex] == token else { return }
                var set = self.activeLayerFlash[channelIndex] ?? []
                set.insert(lIdx)
                self.activeLayerFlash[channelIndex] = set

                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                    guard let self = self, self.flashTokens[channelIndex] == token else { return }
                    var cur = self.activeLayerFlash[channelIndex] ?? []
                    cur.remove(lIdx)
                    self.activeLayerFlash[channelIndex] = cur.isEmpty ? nil : cur
                }
            }
            if delaySec < 0.002 {
                fireFlash()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + delaySec, execute: fireFlash)
            }
        }
    }

    func triggerSpecificLayer(_ layerIndex: Int, channelIndex: Int, slot: AuditionSlot) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }
        if attachHardwareOutput && !engine.isRunning { startEngineIfNeeded() }
        let layer = channels[channelIndex].slots[slot.rawValue].layers[layerIndex]
        guard layer.hasAudio else { return }
        if channelIndex == selectedChannelId && freezeEQSpectrum {
            pendingFreezeSpectrumReset = true
        }
        drumba_dsp_trigger_layers(
            dsp,
            Int32(channelIndex),
            Int32(slot.rawValue),
            (1 << UInt32(layerIndex)),
            1.0,
            0,
            false,
            false
        )
    }

    func triggerAllLayersInSlot(channelIndex: Int, slot: AuditionSlot) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        if attachHardwareOutput && !engine.isRunning { startEngineIfNeeded() }
        let active = activeLayerIndices(for: channelIndex, slot: slot)
        guard !active.isEmpty else { return }
        if channelIndex == selectedChannelId && freezeEQSpectrum {
            pendingFreezeSpectrumReset = true
        }
        var mask: UInt32 = 0
        for lIdx in active { mask |= (1 << UInt32(lIdx)) }
        drumba_dsp_trigger_layers(
            dsp,
            Int32(channelIndex),
            Int32(slot.rawValue),
            mask,
            1.0,
            0,
            false,
            channels[channelIndex].slots[slot.rawValue].monoRetrigger
        )
    }

    func releaseChannel(_ channelIndex: Int, sampleOffset: Int32 = 0) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        drumba_dsp_release_channel(dsp, Int32(channelIndex), sampleOffset)
    }

    func stopChannel(_ channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < channels.count else { return }
        flashTokens[channelIndex] = (flashTokens[channelIndex] ?? 0) + 1
        activePads.remove(channelIndex)
        activeLayerFlash[channelIndex] = nil
        drumba_dsp_stop_channel(dsp, Int32(channelIndex))
    }

    func stopAll() {
        for i in 0..<channels.count { flashTokens[i] = (flashTokens[i] ?? 0) + 1 }
        activePads.removeAll()
        activeLayerFlash.removeAll()
        drumba_dsp_stop_all(dsp)
    }

    // MARK: - Channel Mix State Sync

    func applyMixStates() {
        let anySolo = channels.contains(where: { $0.isSoloed })
        for i in 0..<channels.count {
            let ch = channels[i]
            let audible = anySolo ? (ch.isSoloed && !ch.isMuted) : !ch.isMuted
            var params = DrumbaChannelParams()
            params.gain = audible ? Self.faderGain(for: ch.volume) : 0.0
            params.allGainDb = ch.allGainDb
            params.pan = min(max(ch.pan, -1.0), 1.0)
            params.chokeGroup = Int32(ch.chokeGroup ?? 0)
            params.outputBus = Int32(ch.outputBus)
            params.monoRetrigger = ch.slots[globalAuditionSlot.rawValue].monoRetrigger
            params.allInvertPolarity = ch.allInvertPolarity

            params.allAttackMs = Float(ch.allAttackMs)
            params.allHoldMs = Float(ch.allHoldMs)
            params.allDecayMs = Float(ch.allDecayMs)
            params.allIsFullDecay = ch.allIsFullDecay

            params.allEqEnabled = ch.allEqEnabled
            params.allLowShelfFreq = ch.allLowShelfFreq
            params.allLowShelfGain = ch.allLowShelfGain
            params.allLowShelfQ = ch.allLowShelfQ
            params.allLowShelfHardCut = ch.allLowShelfHardCut
            params.allPeakFreq = ch.allPeakFreq
            params.allPeakGain = ch.allPeakGain
            params.allPeakQ = ch.allPeakQ
            params.allHighShelfFreq = ch.allHighShelfFreq
            params.allHighShelfGain = ch.allHighShelfGain
            params.allHighShelfQ = ch.allHighShelfQ
            params.allHighShelfHardCut = ch.allHighShelfHardCut

            drumba_dsp_set_channel_params(dsp, Int32(i), params)
        }
    }

    // MARK: - Signed Waveform Preview Extraction & Native-Rate WAV Loading

    private static func computeWaveformData(from buffer: AVAudioPCMBuffer?, binCount: Int) -> WaveformBinData {
        guard let buffer = buffer,
              let data = buffer.floatChannelData?[0],
              buffer.frameLength > 0,
              binCount > 0 else {
            return WaveformBinData(absPeaks: [], mins: [], maxs: [])
        }
        let total = Int(buffer.frameLength)
        var absPeaks: [Float] = []
        var mins: [Float] = []
        var maxs: [Float] = []
        absPeaks.reserveCapacity(binCount)
        mins.reserveCapacity(binCount)
        maxs.reserveCapacity(binCount)

        for i in 0..<binCount {
            let start = min(total - 1, (i * total) / binCount)
            let end = min(total, max(start + 1, ((i + 1) * total) / binCount))
            var lo: Float = 0.0
            var hi: Float = 0.0
            let len = vDSP_Length(end - start)
            let ptr = data.advanced(by: start)
            vDSP_minv(ptr, 1, &lo, len)
            vDSP_maxv(ptr, 1, &hi, len)
            let clampedLo = min(max(lo, -1.0), 1.0)
            let clampedHi = min(max(hi, -1.0), 1.0)
            let peak = max(fabsf(clampedLo), fabsf(clampedHi))
            absPeaks.append(min(1.0, peak))
            mins.append(clampedLo)
            maxs.append(clampedHi)
        }
        return WaveformBinData(absPeaks: absPeaks, mins: mins, maxs: maxs)
    }

    private func readAudioFile(at url: URL) -> AVAudioPCMBuffer? {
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
            if srcFormat.commonFormat == .pcmFormatFloat32 && !srcFormat.isInterleaved && srcFormat.channelCount >= 1 {
                return srcBuffer
            }
            let targetChannels: AVAudioChannelCount = srcFormat.channelCount > 1 ? 2 : 1
            guard let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: srcFormat.sampleRate > 1.0 ? srcFormat.sampleRate : 44100.0,
                channels: targetChannels,
                interleaved: false
            ), let converter = AVAudioConverter(from: srcFormat, to: targetFormat),
               let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: srcBuffer.frameLength + 128) else {
                lastError = "Could not create audio converter."
                return nil
            }
            var supplied = false
            var convError: NSError?
            let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
                if supplied { outStatus.pointee = .endOfStream; return nil }
                supplied = true; outStatus.pointee = .haveData; return srcBuffer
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
        do { localURL = try storage.copySampleToSandbox(from: url) }
        catch { lastError = "Sample copy error: \(error.localizedDescription)"; return }
        guard let loaded = readAudioFile(at: localURL) else { return }

        let oldBuf = channels[chIdx].slots[sIdx].layers[lIdx].rawBuffer
        let wave = Self.computeWaveformData(from: loaded, binCount: Self.waveformBinCount)
        channels[chIdx].slots[sIdx].layers[lIdx].rawBuffer = loaded
        channels[chIdx].slots[sIdx].layers[lIdx].waveformBins = wave.absPeaks
        channels[chIdx].slots[sIdx].layers[lIdx].waveformMinBins = wave.mins
        channels[chIdx].slots[sIdx].layers[lIdx].waveformMaxBins = wave.maxs
        channels[chIdx].slots[sIdx].layers[lIdx].relativeSampleFile = localURL.lastPathComponent
        channels[chIdx].slots[sIdx].layers[lIdx].syntheticStarterIndex = nil
        channels[chIdx].slots[sIdx].layers[lIdx].sampleName = url.lastPathComponent
        channels[chIdx].slots[sIdx].layers[lIdx].trimStart = 0.0
        channels[chIdx].slots[sIdx].layers[lIdx].trimEnd = 1.0
        channels[chIdx].slots[sIdx].layers[lIdx].loopStart = 0.0
        channels[chIdx].slots[sIdx].layers[lIdx].loopEnd = 1.0
        channels[chIdx].slots[sIdx].layers[lIdx].invertPolarity = false
        channels[chIdx].slots[sIdx].layers[lIdx].isEnabled = true

        if !channels[chIdx].envelopeLocked {
            channels[chIdx].slots[sIdx].layers[lIdx].attackMs = 0.0
            channels[chIdx].slots[sIdx].layers[lIdx].holdMs = 0.0
            channels[chIdx].slots[sIdx].layers[lIdx].decayMs = ChannelLayer.fullDecaySentinelMs
        }

        pushLayerSampleToDSP(channelIndex: chIdx, slot: slot, layerIndex: lIdx)
        pushSlotLayerParamsToDSP(channelIndex: chIdx, slot: slot)
        retireBuffer(oldBuf)

        lastError = nil
        showStatus("Loaded \(url.lastPathComponent) → [\(slot.label)] L\(lIdx + 1)")
        saveSessionImmediateAsync()
    }

    func loadSampleFromBrowser(
        fileURL: URL,
        toChannel channelIndex: Int,
        slot: AuditionSlot,
        layerIndex: Int,
        applyPreviewSettings: Bool = true,
        previewSettings: BrowserPreviewSettings
    ) {
        guard channelIndex >= 0, channelIndex < channels.count,
              layerIndex >= 0, layerIndex < Self.layerCount else { return }

        loadWavFile(at: fileURL, toChannel: channelIndex, slot: slot, layer: layerIndex)
        guard lastError == nil else { return }

        let sIdx = slot.rawValue

        if applyPreviewSettings {
            if previewSettings.isPitchActive {
                channels[channelIndex].slots[sIdx].layers[layerIndex].pitchSemitones =
                    min(max(previewSettings.pitchSemitones, -12.0), 12.0)
                channels[channelIndex].slots[sIdx].layers[layerIndex].pitchEnabled = true
            } else {
                channels[channelIndex].slots[sIdx].layers[layerIndex].pitchSemitones = 0.0
                channels[channelIndex].slots[sIdx].layers[layerIndex].pitchEnabled = false
            }

            let useEQ = previewSettings.isHpfActive || previewSettings.isLpfActive
            channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = useEQ

            if previewSettings.isHpfActive {
                channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfFreq =
                    min(max(previewSettings.hpfFreqHz, 20.0), 18000.0)
                channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfGain = -24.0
                channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfHardCut = true
            } else {
                channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfFreq = 80.0
                channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfGain = 0.0
                channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfHardCut = false
            }

            channels[channelIndex].slots[sIdx].layers[layerIndex].peakFreq = 1200.0
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakGain = 0.0
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakQ = 1.2

            if previewSettings.isLpfActive {
                channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfFreq =
                    min(max(previewSettings.lpfFreqHz, 40.0), 20000.0)
                channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfGain = -24.0
                channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfHardCut = true
            } else {
                channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfFreq = 8500.0
                channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfGain = 0.0
                channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfHardCut = false
            }

            if previewSettings.isAhdActive {
                channels[channelIndex].slots[sIdx].layers[layerIndex].attackMs =
                    min(max(previewSettings.attackMs, 0.0), 500.0)
                channels[channelIndex].slots[sIdx].layers[layerIndex].holdMs =
                    min(max(previewSettings.holdMs, 0.0), DrumbaConstants.maxAllEnvelopeSpanMs)
                channels[channelIndex].slots[sIdx].layers[layerIndex].decayMs = previewSettings.isFullDecay
                    ? ChannelLayer.fullDecaySentinelMs
                    : min(max(previewSettings.decayMs, 5.0), ChannelLayer.fullDecaySentinelMs)
            }
        } else {
            channels[channelIndex].slots[sIdx].layers[layerIndex].pitchSemitones = 0.0
            channels[channelIndex].slots[sIdx].layers[layerIndex].pitchEnabled = false
            channels[channelIndex].slots[sIdx].layers[layerIndex].eqEnabled = false
            channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfFreq = 80.0
            channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfGain = 0.0
            channels[channelIndex].slots[sIdx].layers[layerIndex].lowShelfHardCut = false
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakFreq = 1200.0
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakGain = 0.0
            channels[channelIndex].slots[sIdx].layers[layerIndex].peakQ = 1.2
            channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfFreq = 8500.0
            channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfGain = 0.0
            channels[channelIndex].slots[sIdx].layers[layerIndex].highShelfHardCut = false
        }

        pushLayerParamsToDSP(channelIndex: channelIndex, slot: slot, layerIndex: layerIndex)
        saveSessionImmediateAsync()
    }

    private func makeSyntheticSample(for index: Int, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let duration: Double
        switch index {
        case 0: duration = 0.28; case 1: duration = 0.19; case 2: duration = 0.34; case 3: duration = 0.07
        case 4: duration = 0.08; case 5: duration = 0.22; case 6: duration = 0.26; case 7: duration = 0.55
        case 8: duration = 0.65; case 9: duration = 0.17; case 10: duration = 0.15; case 11: duration = 0.14
        case 12: duration = 0.09; case 13: duration = 0.24; case 14: duration = 0.60; default: duration = 0.45
        }
        let frameCount = AVAudioFrameCount(sr * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let left = buffer.floatChannelData?[0], let right = buffer.floatChannelData?[1] else { return nil }
        buffer.frameLength = frameCount
        var phase = 0.0, phase2 = 0.0
        var seed: UInt64 = 987654321 + UInt64(index) * 7919
        func nextNoise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(Int64(bitPattern: seed) >> 33) / Double(Int32.max)
        }
        for frame in 0..<Int(frameCount) {
            let t = Double(frame) / sr
            var sample = 0.0
            switch index {
            case 0: let f = 48.0 + 115.0 * exp(-t * 30.0); phase += (2.0 * .pi * f) / sr; sample = sin(phase) * exp(-t * 13.0) * 0.85
            case 1: phase += (2.0 * .pi * 195.0) / sr; sample = (sin(phase) * exp(-t * 28.0) * 0.45 + nextNoise() * exp(-t * 16.0) * 0.55) * 0.78
            case 2: sample = nextNoise() * exp(-t * 8.5) * 0.45
            case 3: sample = nextNoise() * exp(-t * 58.0) * 0.48
            case 4: phase += (2.0 * .pi * 860.0) / sr; sample = (sin(phase) * 0.7 + nextNoise() * 0.3) * exp(-t * 48.0) * 0.72
            case 5: phase += (2.0 * .pi * 540.0) / sr; phase2 += (2.0 * .pi * 800.0) / sr; sample = ((sin(phase) > 0 ? 0.5 : -0.5) + (sin(phase2) > 0 ? 0.5 : -0.5)) * exp(-t * 16.0) * 0.35
            case 6: let f = 110.0 + 75.0 * exp(-t * 18.0); phase += (2.0 * .pi * f) / sr; sample = sin(phase) * exp(-t * 11.0) * 0.8
            case 7, 14, 15: let decay = index == 15 ? 6.5 : 4.2; sample = nextNoise() * exp(-t * decay) * 0.42
            case 8: let f = 41.0 + 50.0 * exp(-t * 16.0); phase += (2.0 * .pi * f) / sr; sample = tanh(sin(phase) * 1.45) * exp(-t * 3.8) * 0.85
            case 9: let burst = (t < 0.024) ? 0.6 : 1.0; sample = nextNoise() * exp(-t * 21.0) * burst * 0.72
            case 10, 11: let baseF = index == 10 ? 290.0 : 410.0; let f = baseF + 160.0 * exp(-t * 24.0); phase += (2.0 * .pi * f) / sr; sample = sin(phase) * exp(-t * 19.0) * 0.72
            case 12: sample = nextNoise() * min(1.0, t / 0.015) * exp(-t * 36.0) * 0.45
            default: let f = 185.0 + 90.0 * exp(-t * 22.0); phase += (2.0 * .pi * f) / sr; sample = sin(phase) * exp(-t * 13.0) * 0.78
            }
            let val = Float(sample)
            left[frame] = val; right[frame] = val
        }
        return buffer
    }
}