import Foundation
import AVFoundation

struct ChannelLayer {
    var sampleName: String = "Empty"
    var buffer: AVAudioPCMBuffer? = nil
    var trimStart: Double = 0.0
    var trimEnd: Double = 1.0
    var loopEnabled: Bool = false
    var reverseEnabled: Bool = false
    var pitchSemitones: Float = 0.0
    var steppedPitch: Bool = false
    var preserveTime: Bool = true

    // Pre EQ per layer
    var lowShelfFreq: Float = 80.0
    var lowShelfGain: Float = 0.0 // dB, goes down to -24 dB for hard cut
    var lowShelfHardCut: Bool = false
    var peakFreq: Float = 1200.0
    var peakGain: Float = 0.0
    var peakQ: Float = 1.2
    var highShelfFreq: Float = 8500.0
    var highShelfGain: Float = 0.0

    // Envelope per layer
    var attackMs: Double = 12.0
    var releaseMs: Double = 150.0
}

struct DrumChannel: Identifiable {
    let id: Int
    var name: String
    let colorHex: String
    let chokeGroup: Int?
    let outputBus: Int // 0 = Main, 1...16 = Individual Outputs
    var layers: [ChannelLayer] = Array(repeating: ChannelLayer(), count: 4)
    var activeLayerIndex: Int = 0 // 0 = Layer 1, 1-3 = Layers 2-4, -1 = ALL
}

enum CenterViewMode {
    case waveform
    case preEQ
}

final class AudioEngine: ObservableObject {
    static let channelCount = 16
    private let engine = AVAudioEngine()

    // 16 channels, each with a player node and 3-band EQ unit
    private var playerNodes: [AVAudioPlayerNode] = []
    private var eqNodes: [AVAudioUnitEQ] = []

    @Published var isReady = false
    @Published var lastError: String?
    @Published var activePads: Set<Int> = []
    @Published var channels: [DrumChannel] = []
    @Published var selectedChannelId: Int = 0
    @Published var centerViewMode: CenterViewMode = .waveform
    @Published var isPlaying = false
    @Published var bpm: Double = 133.0
    @Published var selectedBank: Int = 0 // 0 = 1-8, 1 = 9-16

    init() {
        setupChannels()
        setupAudioSession()
        setupEngine()
    }

    private func setupChannels() {
        let names = [
            "KICK", "SNARE", "HH OPEN", "HH CLOSED", "RIMSHOT", "COWBELL", "TOM", "CYMBAL",
            "SUB/808", "CLAP", "PERC 1", "PERC 2", "SHAKER", "CONGA", "CRASH", "RIDE"
        ]
        let colors = [
            "E63946", "F77F00", "FCBF49", "2A9D8F", "457B9D", "1D3557", "8338EC", "FF006E",
            "E63946", "F77F00", "FCBF49", "2A9D8F", "457B9D", "1D3557", "8338EC", "FF006E"
        ]

        channels = (0..<AudioEngine.channelCount).map { i in
            var ch = DrumChannel(
                id: i,
                name: names[i],
                colorHex: colors[i],
                chokeGroup: (i == 2 || i == 3) ? 2 : nil, // HH Open / Closed choke
                outputBus: i // 0 = Main, 1...15 = Individual Bus
            )
            ch.layers[0].sampleName = "Punchy_Vintage_Kick_04.wav"
            return ch
        }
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

        for i in 0..<AudioEngine.channelCount {
            let player = AVAudioPlayerNode()
            let eq = AVAudioUnitEQ(numberOfBands: 3)

            engine.attach(player)
            engine.attach(eq)

            engine.connect(player, to: eq, format: format)
            engine.connect(eq, to: engine.mainMixerNode, format: format)

            playerNodes.append(player)
            eqNodes.append(eq)

            // Initialize default synthesized starter samples into Layer 0
            channels[i].layers[0].buffer = makeSyntheticSample(for: i, format: format)
            updateEQNode(for: i)
        }

        do {
            try engine.start()
            isReady = true
        } catch {
            lastError = "Engine start error: \(error.localizedDescription)"
        }
    }

    func updateEQNode(for channelIndex: Int) {
        guard channelIndex < eqNodes.count else { return }
        let eq = eqNodes[channelIndex]
        let ch = channels[channelIndex]
        let layer = ch.layers[max(0, ch.activeLayerIndex)]

        // Band 0: Low Shelf / Hard Cut
        let b0 = eq.bands[0]
        b0.frequency = layer.lowShelfFreq
        if layer.lowShelfHardCut || layer.lowShelfGain <= -23.5 {
            b0.filterType = .highPass
            b0.bypass = false
        } else {
            b0.filterType = .lowShelf
            b0.gain = layer.lowShelfGain
            b0.bypass = abs(layer.lowShelfGain) < 0.1
        }

        // Band 1: Parametric Peak
        let b1 = eq.bands[1]
        b1.filterType = .parametric
        b1.frequency = layer.peakFreq
        b1.bandwidth = layer.peakQ // Apple uses octaves bandwidth
        b1.gain = layer.peakGain
        b1.bypass = abs(layer.peakGain) < 0.1

        // Band 2: High Shelf
        let b2 = eq.bands[2]
        b2.filterType = .highShelf
        b2.frequency = layer.highShelfFreq
        b2.gain = layer.highShelfGain
        b2.bypass = abs(layer.highShelfGain) < 0.1
    }

    func triggerChannel(_ channelIndex: Int) {
        guard channelIndex >= 0, channelIndex < playerNodes.count else { return }
        let ch = channels[channelIndex]

        if !engine.isRunning {
            try? engine.start()
        }

        // Choke handling
        if let group = ch.chokeGroup {
            for other in channels where other.chokeGroup == group && other.id != channelIndex {
                playerNodes[other.id].stop()
            }
        }

        let player = playerNodes[channelIndex]
        player.stop()

        // Trigger specific layer or ALL layers
        let activeIdx = ch.activeLayerIndex
        if activeIdx == -1 { // Trigger ALL layers together
            for lIdx in 0..<4 {
                if let buf = ch.layers[lIdx].buffer {
                    player.scheduleBuffer(buf, at: nil, options: .interrupts, completionHandler: nil)
                }
            }
        } else if let buf = ch.layers[activeIdx].buffer {
            player.scheduleBuffer(buf, at: nil, options: .interrupts, completionHandler: nil)
        }

        player.play()

        activePads.insert(channelIndex)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) { [weak self] in
            self?.activePads.remove(channelIndex)
        }
    }

    func loadWavFile(at url: URL, toChannel chIdx: Int, layer lIdx: Int) {
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buffer)
            channels[chIdx].layers[lIdx].buffer = buffer
            channels[chIdx].layers[lIdx].sampleName = url.lastPathComponent
        } catch {
            lastError = "Load file error: \(error.localizedDescription)"
        }
    }

    private func makeSyntheticSample(for index: Int, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let sr = format.sampleRate
        let duration = 0.25
        let frameCount = AVAudioFrameCount(sr * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let out = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frameCount

        var phase = 0.0
        for frame in 0..<Int(frameCount) {
            let t = Double(frame) / sr
            let attack = min(1.0, t / 0.002)
            let freq = 48.0 + 110.0 * exp(-t * 28.0)
            phase += (2.0 * .pi * freq) / sr
            out[frame] = Float(sin(phase) * attack * exp(-t * 14.0) * 0.8)
        }
        return buffer
    }
}