import Foundation
import AVFoundation
import os

// MARK: - Lock-Free Dedicated Preview Channel (Pitch + AHD Envelope + 12dB/oct Butterworth HPF & LPF)

private struct PreviewBiquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0
    var a1: Float = 0, a2: Float = 0
    var z1L: Float = 0, z2L: Float = 0
    var z1R: Float = 0, z2R: Float = 0
    var active: Bool = false

    mutating func resetState() {
        z1L = 0; z2L = 0; z1R = 0; z2R = 0
    }

    mutating func configureHPF(freqHz: Float, sampleRate: Double) {
        if freqHz <= 22.0 {
            active = false
            return
        }
        let f = min(max(Double(freqHz), 20.0), sampleRate * 0.45)
        let w0 = 2.0 * Double.pi * f / sampleRate
        let cosw = cos(w0)
        let sinw = sin(w0)
        let alpha = sinw / (2.0 * 0.7071067811865476)
        let a0 = 1.0 + alpha
        b0 = Float(((1.0 + cosw) * 0.5) / a0)
        b1 = Float((-(1.0 + cosw)) / a0)
        b2 = Float(((1.0 + cosw) * 0.5) / a0)
        a1 = Float((-2.0 * cosw) / a0)
        a2 = Float((1.0 - alpha) / a0)
        active = true
    }

    mutating func configureLPF(freqHz: Float, sampleRate: Double) {
        if freqHz >= 19_500.0 {
            active = false
            return
        }
        let f = min(max(Double(freqHz), 40.0), sampleRate * 0.45)
        let w0 = 2.0 * Double.pi * f / sampleRate
        let cosw = cos(w0)
        let sinw = sin(w0)
        let alpha = sinw / (2.0 * 0.7071067811865476)
        let a0 = 1.0 + alpha
        b0 = Float(((1.0 - cosw) * 0.5) / a0)
        b1 = Float((1.0 - cosw) / a0)
        b2 = Float(((1.0 - cosw) * 0.5) / a0)
        a1 = Float((-2.0 * cosw) / a0)
        a2 = Float((1.0 - alpha) / a0)
        active = true
    }

    @inline(__always)
    mutating func process(left: inout Float, right: inout Float) {
        guard active else { return }
        let outL = b0 * left + z1L
        z1L = b1 * left - a1 * outL + z2L
        z2L = b2 * left - a2 * outL
        left = outL

        let outR = b0 * right + z1R
        z1R = b1 * right - a1 * outR + z2R
        z2R = b2 * right - a2 * outR
        right = outR
    }
}

/// Thread-safe DSP state shared with the AVAudioSourceNode render callback via non-blocking lockIfAvailable()
private final class PreviewDSPState: @unchecked Sendable {
    let lock = OSAllocatedUnfairLock()

    var leftSamples: [Float] = []
    var rightSamples: [Float] = []
    var fileSampleRate: Double = 44_100.0
    var outputSampleRate: Double = 44_100.0

    var readPos: Double = 0.0
    var envElapsed: Double = 0.0
    var isPlaying: Bool = false
    var isFadingOut: Bool = false
    var fadeGain: Float = 1.0
    var bypassShaping: Bool = false

    var pitchSemitones: Float = 0.0
    var hpfFreqHz: Float = 20.0
    var lpfFreqHz: Float = 20_000.0
    var attackMs: Double = 0.0
    var holdMs: Double = 0.0
    var decayMs: Double = BrowserPreviewSettings.fullDecaySentinelMs
    var isFullDecay: Bool = true
    var previewVolume: Float = 0.90

    var hpf = PreviewBiquad()
    var lpf = PreviewBiquad()

    func updateFiltersLocked() {
        hpf.configureHPF(freqHz: hpfFreqHz, sampleRate: outputSampleRate)
        lpf.configureLPF(freqHz: lpfFreqHz, sampleRate: outputSampleRate)
    }

    func setBuffer(left: [Float], right: [Float], fileSR: Double, triggerImmediately: Bool, bypassShaping: Bool) {
        lock.lock()
        leftSamples = left
        rightSamples = right
        fileSampleRate = max(8_000.0, fileSR)
        self.bypassShaping = bypassShaping
        if triggerImmediately && !left.isEmpty {
            readPos = 0.0
            envElapsed = 0.0
            isPlaying = true
            isFadingOut = false
            fadeGain = 1.0
            hpf.resetState()
            lpf.resetState()
        }
        lock.unlock()
    }

    func retrigger(bypassShaping: Bool? = nil) {
        lock.lock()
        if let bypassShaping {
            self.bypassShaping = bypassShaping
        }
        if !leftSamples.isEmpty {
            readPos = 0.0
            envElapsed = 0.0
            isPlaying = true
            isFadingOut = false
            fadeGain = 1.0
            hpf.resetState()
            lpf.resetState()
        }
        lock.unlock()
    }

    func requestFadeStop() {
        lock.lock()
        if isPlaying {
            isFadingOut = true
        }
        lock.unlock()
    }

    func setParameters(
        pitch: Float,
        hpfHz: Float,
        lpfHz: Float,
        attackMs: Double,
        holdMs: Double,
        decayMs: Double,
        isFullDecay: Bool
    ) {
        lock.lock()
        self.pitchSemitones = pitch
        self.hpfFreqHz = hpfHz
        self.lpfFreqHz = lpfHz
        self.attackMs = attackMs
        self.holdMs = holdMs
        self.decayMs = decayMs
        self.isFullDecay = isFullDecay
        updateFiltersLocked()
        lock.unlock()
    }

    func setOutputSampleRate(_ sr: Double) {
        lock.lock()
        outputSampleRate = max(8_000.0, sr)
        updateFiltersLocked()
        lock.unlock()
    }

    func render(frameCount: Int, outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>?) {
        // Non-blocking lock keeps the real-time audio thread 100% glitch-free
        guard lock.lockIfAvailable() else {
            memset(outL, 0, frameCount * MemoryLayout<Float>.size)
            if let outR { memset(outR, 0, frameCount * MemoryLayout<Float>.size) }
            return
        }
        defer { lock.unlock() }

        guard isPlaying, !leftSamples.isEmpty else {
            memset(outL, 0, frameCount * MemoryLayout<Float>.size)
            if let outR { memset(outR, 0, frameCount * MemoryLayout<Float>.size) }
            return
        }

        let count = leftSamples.count
        let lastIdx = count - 1
        let bypass = bypassShaping
        let pitchMult = bypass ? 1.0 : pow(2.0, Double(pitchSemitones) / 12.0)
        let rate = max(0.05, pitchMult * (fileSampleRate / outputSampleRate))
        let fadeStep = Float(1.0 / max(1.0, outputSampleRate * 0.003)) // 3ms click-free stop
        let vol = previewVolume

        let attackSamples = bypass ? 0.0 : (max(0.0, min(attackMs, 500.0)) * 0.001 * outputSampleRate)
        let holdSamples = bypass ? 0.0 : (max(0.0, min(holdMs, DrumbaConstants.maxAllEnvelopeSpanMs)) * 0.001 * outputSampleRate)
        let decaySamples = max(1.0, max(5.0, min(decayMs, DrumbaConstants.fullDecaySentinelMs)) * 0.001 * outputSampleRate)
        let fullDecay = bypass || isFullDecay

        for i in 0..<frameCount {
            if !isPlaying {
                outL[i] = 0
                outR?[i] = 0
                continue
            }

            let idx = Int(readPos)
            if idx >= count {
                isPlaying = false
                outL[i] = 0
                outR?[i] = 0
                continue
            }

            // Real-time AHD envelope (identical curve to DrumbaDSP.c)
            var env: Float = 1.0
            let t = envElapsed
            if attackSamples > 1.0 && t < attackSamples {
                env = Float(t / attackSamples)
            } else if !fullDecay {
                let afterHold = t - (attackSamples + holdSamples)
                if afterHold > 0.0 {
                    if afterHold >= decaySamples {
                        isPlaying = false
                        outL[i] = 0
                        outR?[i] = 0
                        continue
                    }
                    let p = afterHold / decaySamples
                    env = Float(pow(1.0 - p, 2.2))
                }
            }
            envElapsed += 1.0

            let nextIdx = min(idx + 1, lastIdx)
            let frac = Float(readPos - Double(idx))
            var l = (leftSamples[idx] + (leftSamples[nextIdx] - leftSamples[idx]) * frac) * env
            var r = (rightSamples[idx] + (rightSamples[nextIdx] - rightSamples[idx]) * frac) * env

            if !bypass {
                hpf.process(left: &l, right: &r)
                lpf.process(left: &l, right: &r)
            }

            if isFadingOut {
                fadeGain -= fadeStep
                if fadeGain <= 0.0 {
                    fadeGain = 0.0
                    isPlaying = false
                    isFadingOut = false
                }
            }

            let g = vol * fadeGain
            outL[i] = l * g
            outR?[i] = r * g

            readPos += rate
        }
    }
}

@MainActor
final class ConstellationPreviewBus: ObservableObject {
    @Published var settings = BrowserPreviewSettings()
    @Published var applySettingsOnLoad: Bool = true
    @Published var autoPreviewEnabled: Bool = true
    @Published private(set) var currentPreviewSampleID: UUID? = nil

    private let state = PreviewDSPState()
    private var sourceNode: AVAudioSourceNode? = nil
    private var loadTask: Task<Void, Never>? = nil

    func attach(to audioEngine: AVAudioEngine, format: AVAudioFormat) {
        guard sourceNode == nil else { return }
        state.setOutputSampleRate(format.sampleRate)

        let dspState = self.state
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let buf0 = abl.first?.mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            let buf1: UnsafeMutablePointer<Float>? = abl.count > 1
                ? abl[1].mData?.assumingMemoryBound(to: Float.self)
                : nil
            dspState.render(frameCount: Int(frameCount), outL: buf0, outR: buf1)
            return noErr
        }

        audioEngine.attach(node)
        audioEngine.connect(node, to: audioEngine.mainMixerNode, format: format)
        sourceNode = node
    }

    func setPitch(_ semitones: Float) {
        let clamped = min(max(semitones, -12.0), 12.0)
        settings.pitchSemitones = abs(clamped) < 0.04 ? 0.0 : clamped
        syncParams()
    }

    func setHPF(_ freqHz: Float) {
        settings.hpfFreqHz = min(max(freqHz, 20.0), 18_000.0)
        syncParams()
    }

    func setLPF(_ freqHz: Float) {
        settings.lpfFreqHz = min(max(freqHz, 40.0), 20_000.0)
        syncParams()
    }

    func setAttack(_ ms: Double) {
        let clamped = min(max(ms, 0.0), 500.0)
        settings.attackMs = clamped < 0.5 ? 0.0 : clamped
        syncParams()
    }

    func setHold(_ ms: Double) {
        let clamped = min(max(ms, 0.0), DrumbaConstants.maxAllEnvelopeSpanMs)
        settings.holdMs = clamped < 0.5 ? 0.0 : clamped
        syncParams()
    }

    func setDecay(_ ms: Double) {
        settings.decayMs = min(max(ms, 5.0), BrowserPreviewSettings.fullDecaySentinelMs)
        syncParams()
    }

    func setDecayFull() {
        settings.decayMs = BrowserPreviewSettings.fullDecaySentinelMs
        syncParams()
    }

    func resetFlat() {
        settings = BrowserPreviewSettings()
        syncParams()
    }

    func stop() {
        loadTask?.cancel()
        state.requestFadeStop()
    }

    func retriggerCurrent() {
        state.retrigger()
    }

    /// Streams audio directly from the linked folder URL (zero file copying) and auditions immediately
    func audition(sample: SampleItem, fileURL: URL, forcePlay: Bool = false, bypassShaping: Bool = false) {
        let shouldPlay = forcePlay || autoPreviewEnabled

        if currentPreviewSampleID == sample.id {
            if shouldPlay { state.retrigger(bypassShaping: bypassShaping) }
            return
        }

        currentPreviewSampleID = sample.id
        loadTask?.cancel()

        let dspState = self.state
        loadTask = Task.detached(priority: .userInitiated) {
            guard let file = try? AVAudioFile(forReading: fileURL) else { return }
            if Task.isCancelled { return }

            let fmt = file.processingFormat
            let sr = fmt.sampleRate
            let maxFrames = min(Int(file.length), Int(sr * 10.0))
            guard maxFrames > 0,
                  let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(maxFrames)) else {
                return
            }

            do {
                try file.read(into: buf, frameCount: AVAudioFrameCount(maxFrames))
            } catch {
                return
            }
            if Task.isCancelled { return }

            let count = Int(buf.frameLength)
            guard count > 0, let chData = buf.floatChannelData else { return }

            let left = Array(UnsafeBufferPointer(start: chData[0], count: count))
            let right: [Float] = fmt.channelCount > 1
                ? Array(UnsafeBufferPointer(start: chData[1], count: count))
                : left

            dspState.setBuffer(
                left: left,
                right: right,
                fileSR: sr,
                triggerImmediately: shouldPlay,
                bypassShaping: bypassShaping
            )
        }
    }

    private func syncParams() {
        state.setParameters(
            pitch: settings.pitchSemitones,
            hpfHz: settings.hpfFreqHz,
            lpfHz: settings.lpfFreqHz,
            attackMs: settings.attackMs,
            holdMs: settings.holdMs,
            decayMs: settings.decayMs,
            isFullDecay: settings.isFullDecay
        )
    }
}