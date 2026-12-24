import Foundation
import AVFoundation

final class AudioEngine: ObservableObject {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var kickBuffer: AVAudioPCMBuffer?

    @Published var isReady = false
    @Published var lastError: String?

    init() {
        setupAudioSession()
        setupEngine()
    }

    private func setupAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            lastError = "Audio session error: \(error.localizedDescription)"
        }
    }

    private func setupEngine() {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        engine.attach(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: format)

        kickBuffer = makeTestKickBuffer(format: format)

        do {
            try engine.start()
            isReady = true
        } catch {
            lastError = "Engine start error: \(error.localizedDescription)"
        }
    }

    /// Generates a short synthesized kick drum (pitch sweep + fast attack/decay envelope)
    /// so we can test triggering with zero external sample files.
    private func makeTestKickBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let sampleRate = format.sampleRate
        let duration = 0.25
        let frameCount = AVAudioFrameCount(sampleRate * duration)

        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let channelData = buffer.floatChannelData?[0] else {
            return nil
        }

        buffer.frameLength = frameCount
        var phase: Double = 0.0

        for frame in 0..<Int(frameCount) {
            let t = Double(frame) / sampleRate
            // Pitch drops quickly from 150 Hz down to 48 Hz
            let freq = 48.0 + 102.0 * exp(-t * 28.0)
            phase += (2.0 * Double.pi * freq) / sampleRate

            // Short 2ms attack ramp + exponential decay to prevent zero-crossing clicks
            let attack = min(1.0, t / 0.002)
            let decay = exp(-t * 14.0)
            let sample = sin(phase) * attack * decay * 0.85

            channelData[frame] = Float(sample)
        }

        return buffer
    }

    func triggerKick() {
        guard let buffer = kickBuffer else { return }

        if !engine.isRunning {
            try? engine.start()
        }

        // Stop and reschedule cleanly on rapid retriggering
        playerNode.stop()
        playerNode.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        playerNode.play()
    }
}