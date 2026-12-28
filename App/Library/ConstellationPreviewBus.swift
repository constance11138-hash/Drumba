import Foundation
import AVFoundation
import os

// MARK: - Lock-Free Dedicated Preview Channel (Pitch + 12dB/oct Butterworth HPF & LPF)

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

/// Thread-safe DSP state shared with the AVAudioSourceNode render callback via non-blocking trylock
private final class PreviewDSPState: @unchecked Sendable {
    var lock = os_unfair_lock_s()

    var leftSamples: [Float] = []
    var rightSamples: [Float] = []
    var fileSampleRate: Double = 44_100.0
    var outputSampleRate: Double = 44_100.0

    var readPos: Double = 0.0
    var isPlaying: Bool = false
    var isFadingOut: Bool = false
    var fadeGain: Float = 1.0

    var pitchSemitones: Float = 0.0
    var hpfFreqHz: Float = 20.0
    var lpfFreqHz: Float = 20_000.0
    var previewVolume: Float = 0.90

    var hpf = PreviewBiquad()
    var lpf = PreviewBiquad()

    func updateFiltersLocked() {
        hpf.configureHPF(freqHz: hpfFreqHz, sampleRate: outputSampleRate)
        lpf.configureLPF(freqHz: lpfFreqHz, sampleRate: outputSampleRate)
    }

    func setBuffer(left: [Float], right: [Float], fileSR: Double, triggerImmediately: Bool) {
        os_unfair_lock_lock(&lock)
        leftSamples = left
        rightSamples = right
        fileSampleRate = max(8_000.0, fileSR)
        if triggerImmediately && !left.isEmpty {
            readPos = 0.0
            isPlaying = true
            isFadingOut = false
            fadeGain = 1.0
            hpf.resetState()
            lpf.resetState()
        }
        os_unfair_lock_unlock(&lock)
    }

    func retrigger() {
        os_unfair_lock_lock(&lock)
        if !leftSamples.isEmpty {
            readPos = 0.0
            isPlaying = true
            isFadingOut = false
            fadeGain = 1.0
            hpf.resetState()
            lpf.resetState()
        }
        os_unfair_lock_unlock(&lock)
    }

    func requestFadeStop() {
        os_unfair_lock_lock(&lock)
        if isPlaying {
            isFadingOut = true
        }
        os_unfair_lock_unlock(&lock)
    }

    func setParameters(pitch: Float, hpfHz: Float, lpfHz: Float) {
        os_unfair_lock_lock(&lock)
        pitchSemitones = pitch
        hpfFreqHz = hpfHz
        lpfFreqHz = lpfHz
        updateFiltersLocked()
        os_unfair_lock_unlock(&lock)
    }

    func setOutputSampleRate(_ sr: Double) {
        os_unfair_lock_lock(&lock)
        outputSampleRate = max(8_000.0, sr)
        updateFiltersLocked()
        os_unfair_lock_unlock(&lock)
    }

    func render(frameCount: Int, outL: UnsafeMutablePointer<Float>, outR: UnsafeMutablePointer<Float>?) {
        // Non-blocking lock keeps the real-time audio thread 100% glitch-free
        guard os_unfair_lock_trylock(&lock) else {
            memset(outL, 0, frameCount * MemoryLayout<Float>.size)
            if let outR { memset(outR, 0, frameCount * MemoryLayout<Float>.size) }
            return
        }
        defer { os_unfair_lock_unlock(&lock) }

        guard isPlaying, !leftSamples.isEmpty else {
            memset(outL, 0, frameCount * MemoryLayout<Float>.size)
            if let outR { memset(outR, 0, frameCount * MemoryLayout<Float>.size) }
            return
        }

        let count = leftSamples.count
        let lastIdx = count - 1
        let rate = pow(2.0, Double(pitchSemitones) / 12.0) * (fileSampleRate / outputSampleRate)
        let fadeStep = Float(1.0 / max(1.0, outputSampleRate * 0.003)) // 3ms click-free stop
        let vol = previewVolume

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

            let nextIdx = min(idx + 1, lastIdx)
            let frac = Float(readPos - Double(idx))
            var l = leftSamples[idx] + (leftSamples[nextIdx] - leftSamples[idx]) * frac
            var r = rightSamples[idx] + (rightSamples[nextIdx] - rightSamples[idx]) * frac

            hpf.process(left: &l, right: &r)
            lpf.process(left: &l, right: &r)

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
    @Published var applySettingsOnLoad: Bool = false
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
        settings.pitchSemitones = min(max(semitones, -12.0), 12.0)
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
    func audition(sample: SampleItem, fileURL: URL, forcePlay: Bool = false) {
        let shouldPlay = forcePlay || autoPreviewEnabled

        if currentPreviewSampleID == sample.id {
            if shouldPlay { state.retrigger() }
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

            dspState.setBuffer(left: left, right: right, fileSR: sr, triggerImmediately: shouldPlay)
        }
    }

    private func syncParams() {
        state.setParameters(
            pitch: settings.pitchSemitones,
            hpfHz: settings.hpfFreqHz,
            lpfHz: settings.lpfFreqHz
        )
    }
}