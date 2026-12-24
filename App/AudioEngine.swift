import Foundation
import AVFoundation

struct DrumChannel: Identifiable {
    let id: Int
    let name: String
    let colorHex: String
    let chokeGroup: Int?
}

final class AudioEngine: ObservableObject {
    private let engine = AVAudioEngine()
    private var playerNodes: [AVAudioPlayerNode] = []
    private var buffers: [AVAudioPCMBuffer?] = Array(repeating: nil, count: 8)

    @Published var isReady = false
    @Published var lastError: String?
    @Published var activePads: Set<Int> = []

    let channels: [DrumChannel] = [
        DrumChannel(id: 0, name: "KICK",    colorHex: "E63946", chokeGroup: nil),
        DrumChannel(id: 1, name: "SUB/808", colorHex: "F77F00", chokeGroup: 1),
        DrumChannel(id: 2, name: "SNARE",   colorHex: "FCBF49", chokeGroup: nil),
        DrumChannel(id: 3, name: "CLAP",    colorHex: "2A9D8F", chokeGroup: nil),
        DrumChannel(id: 4, name: "CH HAT",  colorHex: "457B9D", chokeGroup: 2),
        DrumChannel(id: 5, name: "OP HAT",  colorHex: "1D3557", chokeGroup: 2),
        DrumChannel(id: 6, name: "RIM",     colorHex: "8338EC", chokeGroup: nil),
        DrumChannel(id: 7, name: "PERC",    colorHex: "FF006E", chokeGroup: nil)
    ]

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

        for i in 0..<channels.count {
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            playerNodes.append(node)
            buffers[i] = makeStarterBuffer(for: i, format: format)
        }

        do {
            try engine.start()
            isReady = true
        } catch {
            lastError = "Engine start error: \(error.localizedDescription)"
        }
    }

    func triggerPad(_ channelIndex: Int) {
        guard channelIndex >= 0,
              channelIndex < playerNodes.count,
              let buffer = buffers[channelIndex] else { return }

        if !engine.isRunning {
            try? engine.start()
        }

        // Handle choke groups (e.g., Closed Hat stops Open Hat)
        if let group = channels[channelIndex].chokeGroup {
            for other in channels where other.chokeGroup == group && other.id != channelIndex {
                playerNodes[other.id].stop()
            }
        }

        let node = playerNodes[channelIndex]
        node.stop()
        node.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        node.play()

        // Brief visual highlight on the pad
        activePads.insert(channelIndex)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
            self?.activePads.remove(channelIndex)
        }
    }

    private func makeStarterBuffer(for index: Int, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let duration: Double

        switch index {
        case 0: duration = 0.25   // Kick
        case 1: duration = 0.55   // Sub/808
        case 2: duration = 0.18   // Snare
        case 3: duration = 0.16   // Clap
        case 4: duration = 0.06   // Closed Hat
        case 5: duration = 0.28   // Open Hat
        case 6: duration = 0.07   // Rim
        default: duration = 0.14  // Perc
        }

        let frameCount = AVAudioFrameCount(sr * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let out = buffer.floatChannelData?[0] else {
            return nil
        }
        buffer.frameLength = frameCount

        var phase = 0.0
        var seed: UInt64 = 123456789 + UInt64(index)

        func nextNoise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(Int64(bitPattern: seed) >> 33) / Double(Int32.max)
        }

        for frame in 0..<Int(frameCount) {
            let t = Double(frame) / sr
            let attack = min(1.0, t / 0.002)
            var sample = 0.0

            switch index {
            case 0: // Kick
                let freq = 48.0 + 110.0 * exp(-t * 30.0)
                phase += (2.0 * .pi * freq) / sr
                sample = sin(phase) * exp(-t * 14.0) * 0.85

            case 1: // Sub / 808
                let freq = 42.0 + 48.0 * exp(-t * 18.0)
                phase += (2.0 * .pi * freq) / sr
                sample = tanh(sin(phase) * 1.4) * exp(-t * 4.5) * 0.8

            case 2: // Snare
                phase += (2.0 * .pi * 190.0) / sr
                let body = sin(phase) * exp(-t * 28.0)
                let noise = nextNoise() * exp(-t * 16.0)
                sample = (body * 0.45 + noise * 0.55) * 0.75

            case 3: // Clap
                let burst = (t < 0.025) ? 0.65 : 1.0
                sample = nextNoise() * exp(-t * 22.0) * burst * 0.7

            case 4: // Closed Hat
                sample = nextNoise() * exp(-t * 55.0) * 0.5

            case 5: // Open Hat
                sample = nextNoise() * exp(-t * 10.0) * 0.48

            case 6: // Rim
                phase += (2.0 * .pi * 820.0) / sr
                sample = (sin(phase) * 0.7 + nextNoise() * 0.3) * exp(-t * 50.0) * 0.7

            default: // Perc
                let freq = 260.0 + 180.0 * exp(-t * 22.0)
                phase += (2.0 * .pi * freq) / sr
                sample = sin(phase) * exp(-t * 18.0) * 0.75
            }

            out[frame] = Float(sample * attack)
        }

        return buffer
    }
}