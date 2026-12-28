import Foundation
import AVFoundation
import Accelerate
import CoreML

// MARK: - Pluggable CoreML Classifier Protocol (Ready for PANNs MobileNetV2 Stacking)

struct OneShotMLHint: Sendable {
    var galaxy: SampleGalaxy?
    var roleTag: AcousticTag?
    var confidence: Float
    /// Optional 2D embedding offset in -1...1 for finer intra-cluster separation
    var embeddingOffset: (Float, Float)?
}

protocol OneShotMLClassifying: Sendable {
    var isAvailable: Bool { get }
    func classify(monoSamples: [Float], sampleRate: Double) -> OneShotMLHint?
}

/// Auto-activates when PANNsMobileNetV2.mlpackage is dropped into App/ML/.
/// When absent, returns nil cleanly so vDSP runs standalone with zero overhead.
final class PANNsCoreMLClassifier: OneShotMLClassifying, @unchecked Sendable {
    private let model: MLModel?
    private let lock = NSLock()

    var isAvailable: Bool { model != nil }

    init() {
        if let url = Bundle.main.url(forResource: "PANNsMobileNetV2", withExtension: "mlmodelc") {
            let config = MLModelConfiguration()
            config.computeUnits = .all
            self.model = try? MLModel(contentsOf: url, configuration: config)
        } else {
            self.model = nil
        }
    }

    func classify(monoSamples: [Float], sampleRate: Double) -> OneShotMLHint? {
        guard let model = model, !monoSamples.isEmpty else { return nil }

        // Resample / pad to 1.0s @ 32 kHz (32,000 samples) for PANNs MobileNetV2
        let targetSR = 32_000.0
        let targetLen = 32_000
        let resampled = Self.resampleLinear(monoSamples, from: sampleRate, to: targetSR, maxOutputCount: targetLen)

        guard let inputArray = try? MLMultiArray(shape: [1, NSNumber(value: targetLen)], dataType: .float32) else {
            return nil
        }
        let ptr = inputArray.dataPointer.bindMemory(to: Float.self, capacity: targetLen)
        let copyCount = min(resampled.count, targetLen)
        for i in 0..<copyCount { ptr[i] = resampled[i] }
        if copyCount < targetLen {
            for i in copyCount..<targetLen { ptr[i] = 0.0 }
        }

        lock.lock()
        defer { lock.unlock() }

        guard let provider = try? MLDictionaryFeatureProvider(dictionary: ["waveform": inputArray]),
              let output = try? model.prediction(from: provider),
              let probs = output.featureValue(for: "clipwise_output")?.multiArrayValue,
              probs.count >= 527 else {
            return nil
        }

        let p = probs.dataPointer.bindMemory(to: Float.self, capacity: probs.count)

        // AudioSet drum class indices (PANNs 527-class ontology)
        let kickScore = max(p[165], p[164])                         // Bass drum / Kick
        let snareScore = max(p[162], p[163])                        // Snare / Rimshot
        let hatScore = max(p[166], p[167])                          // Hi-hat / Cymbal
        let clapScore = max(p[63], p[64])                           // Clapping / Applause transient
        let percScore = max(p[161], max(p[168], max(p[169], p[171]))) // Drum / Tambourine / Cowbell / Wood block

        let scores: [(SampleGalaxy, AcousticTag, Float)] = [
            (.kicks, .kick, kickScore),
            (.snares, .snare, snareScore),
            (.snares, .clap, clapScore * 0.92),
            (.hiHats, .hiHat, hatScore),
            (.percussion, .percussion, percScore)
        ]

        guard let best = scores.max(by: { $0.2 < $1.2 }), best.2 >= 0.22 else {
            return nil
        }

        // Optional 1024-D embedding projection if exported alongside clipwise_output
        var embOffset: (Float, Float)? = nil
        if let emb = output.featureValue(for: "embedding")?.multiArrayValue, emb.count >= 64 {
            let e = emb.dataPointer.bindMemory(to: Float.self, capacity: emb.count)
            var sumA: Float = 0
            var sumB: Float = 0
            let half = emb.count / 2
            for i in 0..<half { sumA += e[i] }
            for i in half..<emb.count { sumB += e[i] }
            let x = tanh((sumA / Float(half)) * 2.5)
            let y = tanh((sumB / Float(emb.count - half)) * 2.5)
            embOffset = (x, y)
        }

        return OneShotMLHint(
            galaxy: best.0,
            roleTag: best.1,
            confidence: min(best.2, 1.0),
            embeddingOffset: embOffset
        )
    }

    private static func resampleLinear(_ input: [Float], from srcSR: Double, to dstSR: Double, maxOutputCount: Int) -> [Float] {
        guard !input.isEmpty, srcSR > 0, dstSR > 0 else { return [] }
        let ratio = srcSR / dstSR
        let outCount = min(maxOutputCount, max(1, Int(Double(input.count) / ratio)))
        var out = [Float](repeating: 0, count: outCount)
        let lastIdx = input.count - 1
        for i in 0..<outCount {
            let pos = Double(i) * ratio
            let idx = min(Int(pos), lastIdx)
            let next = min(idx + 1, lastIdx)
            let frac = Float(pos - Double(idx))
            out[i] = input[idx] + (input[next] - input[idx]) * frac
        }
        return out
    }
}

// MARK: - Fast vDSP Acoustic Feature & Galaxy Analyzer (0 MB Bloat, ~1-2 ms / Sample)

final class OneShotAnalyzer: @unchecked Sendable {
    static let supportedExtensions: Set<String> = ["wav", "aif", "aiff", "caf", "mp3", "m4a", "flac"]
    static let waveformBinCount = 64

    private let mlClassifier: OneShotMLClassifying

    init(mlClassifier: OneShotMLClassifying = PANNsCoreMLClassifier()) {
        self.mlClassifier = mlClassifier
    }

    var isCoreMLActive: Bool { mlClassifier.isAvailable }

    func analyze(
        fileURL: URL,
        folderID: UUID,
        relativePath: String,
        fileSize: Int64,
        modifiedAt: Date,
        inheritedUserTags: [String]
    ) -> SampleItem? {
        guard let audioFile = try? AVAudioFile(forReading: fileURL) else { return nil }

        let format = audioFile.processingFormat
        let sampleRate = max(8_000.0, format.sampleRate)
        let totalFrames = Int(audioFile.length)
        guard totalFrames > 32 else { return nil }

        let durationSec = Double(totalFrames) / sampleRate
        // Cap analysis read at 3.0s so oversized files never spike RAM
        let maxAnalysisFrames = min(totalFrames, Int(sampleRate * 3.0))
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: format,
            frameCapacity: AVAudioFrameCount(maxAnalysisFrames)
        ) else { return nil }

        do {
            try audioFile.read(into: buffer, frameCount: AVAudioFrameCount(maxAnalysisFrames))
        } catch {
            return nil
        }

        let frameCount = Int(buffer.frameLength)
        guard frameCount > 32, let channelData = buffer.floatChannelData else { return nil }

        let channelCount = Int(format.channelCount)
        let leftPtr = channelData[0]
        let rightPtr = channelCount > 1 ? channelData[1] : channelData[0]

        // 1. Mix to mono + compute peak, RMS, clipping density & stereo correlation
        var mono = [Float](repeating: 0, count: frameCount)
        var peakAbs: Float = 0
        var peakIndex: Int = 0
        var sumSq: Double = 0
        var sumL2: Double = 0
        var sumR2: Double = 0
        var sumLR: Double = 0

        for i in 0..<frameCount {
            let l = leftPtr[i]
            let r = rightPtr[i]
            let m = channelCount > 1 ? 0.5 * (l + r) : l
            mono[i] = m
            let a = abs(m)
            if a > peakAbs {
                peakAbs = a
                peakIndex = i
            }
            sumSq += Double(m * m)
            if channelCount > 1 {
                sumL2 += Double(l * l)
                sumR2 += Double(r * r)
                sumLR += Double(l * r)
            }
        }

        guard peakAbs > 1e-5 else { return nil }

        let rms = sqrt(sumSq / Double(frameCount))
        let crestDb = Float(20.0 * log10(max(Double(peakAbs) / max(rms, 1e-6), 1.0)))

        // Stereo correlation (1.0 = identical mono, <0.90 = genuine stereo width)
        let stereoCorrelation: Float = {
            if channelCount <= 1 { return 1.0 }
            let denom = sqrt(max(sumL2 * sumR2, 1e-12))
            return Float(min(max(sumLR / denom, -1.0), 1.0))
        }()

        // Clipping / saturation density near peak ceiling
        let clipThreshold = peakAbs * 0.96
        var clippedCount = 0
        for i in 0..<frameCount where abs(mono[i]) >= clipThreshold {
            clippedCount += 1
        }
        let clipRatio = Float(clippedCount) / Float(max(1, min(frameCount, Int(sampleRate * 0.15))))

        // 2. Effective Audible Duration (down to -36 dB from peak)
        let silenceThresh = peakAbs * 0.01585 // -36 dB
        var lastAudible = peakIndex
        for i in stride(from: frameCount - 1, through: peakIndex, by: -1) {
            if abs(mono[i]) >= silenceThresh {
                lastAudible = i
                break
            }
        }
        let effectiveDurSec = max(0.01, Double(max(1, lastAudible - peakIndex)) / sampleRate)

        // 3. Attack Rise Time (10% -> 90% of peak) & Early Transient Ratio (first 25 ms)
        var idx10 = 0
        var idx90 = peakIndex
        for i in 0...peakIndex {
            if abs(mono[i]) >= peakAbs * 0.10 {
                idx10 = i
                break
            }
        }
        for i in idx10...peakIndex {
            if abs(mono[i]) >= peakAbs * 0.90 {
                idx90 = i
                break
            }
        }
        let attackMs = Float(Double(max(0, idx90 - idx10)) / sampleRate * 1000.0)

        let earlyEnd = min(frameCount, peakIndex + Int(sampleRate * 0.025))
        let lateStart = min(frameCount, peakIndex + Int(sampleRate * 0.055))
        var earlyEnergy: Double = 0
        var lateEnergy: Double = 0
        var tailSideEnergy: Double = 0
        var tailMidEnergy: Double = 0

        for i in peakIndex..<earlyEnd {
            let v = Double(mono[i])
            earlyEnergy += v * v
        }
        if lateStart < frameCount {
            for i in lateStart..<frameCount {
                let l = Double(leftPtr[i])
                let r = Double(rightPtr[i])
                let m = 0.5 * (l + r)
                let s = 0.5 * (l - r)
                lateEnergy += m * m
                tailMidEnergy += m * m
                tailSideEnergy += s * s
            }
        }
        let earlyRatio = Float(earlyEnergy / max(sumSq, 1e-12))
        let tailEnergyRatio = Float(lateEnergy / max(sumSq, 1e-12))
        let tailSideRatio = channelCount > 1
            ? Float(tailSideEnergy / max(tailMidEnergy + tailSideEnergy, 1e-12))
            : 0.0

        // 4. Clap Micro-Transient Detector (staggered spikes in first 45 ms)
        let clapPeaks = countMicroTransients(
            mono: mono,
            start: max(0, idx10),
            end: min(frameCount, idx10 + Int(sampleRate * 0.048)),
            peakAbs: peakAbs,
            sampleRate: sampleRate
        )

        // 5. Zero-Crossing Rate (first 120 ms)
        let zcrEnd = min(frameCount, peakIndex + Int(sampleRate * 0.12))
        var zcrCrossings = 0
        if zcrEnd > peakIndex + 2 {
            for i in (peakIndex + 1)..<zcrEnd {
                if (mono[i] >= 0 && mono[i - 1] < 0) || (mono[i] < 0 && mono[i - 1] >= 0) {
                    zcrCrossings += 1
                }
            }
        }
        let zcrHz = Float(Double(zcrCrossings) * sampleRate / Double(max(1, 2 * (zcrEnd - peakIndex))))

        // 6. vDSP FFT Spectral Features (Main Attack/Body Window + Early/Late Centroid Drop)
        let spec = computeSpectralProfile(mono: mono, startIndex: max(0, peakIndex - 64), sampleRate: sampleRate)
        let earlySpec = computeSpectralProfile(
            mono: mono,
            startIndex: max(0, peakIndex - 32),
            windowSize: 1024,
            sampleRate: sampleRate
        )
        let bodyStart = min(max(0, frameCount - 1024), peakIndex + Int(sampleRate * 0.025))
        let bodySpec = computeSpectralProfile(
            mono: mono,
            startIndex: bodyStart,
            windowSize: 1024,
            sampleRate: sampleRate
        )
        let hasPitchDrop = (earlySpec.centroidHz > bodySpec.centroidHz * 1.35) && (bodySpec.subRatio > 0.35)

        // 7. Mini Waveform (64 bins)
        let bins = buildWaveformBins(mono: mono, count: Self.waveformBinCount)

        // 8. Optional CoreML Stack (PANNs MobileNetV2 if bundled)
        let mlHint = mlClassifier.classify(monoSamples: mono, sampleRate: sampleRate)

        // 9. Classify Drum Galaxy & Primary Role Tag (vDSP + CoreML fusion)
        let (galaxy, roleTag) = classifyFamily(
            spec: spec,
            effectiveDurSec: effectiveDurSec,
            durationSec: durationSec,
            zcrHz: zcrHz,
            clapPeaks: clapPeaks,
            hasPitchDrop: hasPitchDrop,
            attackMs: attackMs,
            mlHint: mlHint
        )

        // 10. Auto-Detected Acoustic Character Tags
        var tags: [AcousticTag] = [roleTag]

        // Hi-Fi vs Lo-Fi (based on extended top-end bandwidth & roll-off)
        if spec.rollOff95Hz < 8_200 || (spec.airRatio < 0.008 && spec.highRatio < 0.035 && galaxy != .kicks) {
            tags.append(.loFi)
        } else if spec.rollOff95Hz >= 12_800 && (spec.airRatio >= 0.025 || spec.highRatio >= 0.10) && clipRatio < 0.04 {
            tags.append(.hiFi)
        }

        // Tonal tilt: Warm vs Crisp / Airy
        if spec.centroidHz < 1_500 && spec.highRatio < 0.08 {
            tags.append(.warm)
        }
        if spec.highRatio >= 0.14 || spec.centroidHz >= 4_200 {
            tags.append(.crisp)
        }
        if spec.airRatio >= 0.055 {
            tags.append(.airy)
        }

        // Low-end weight
        if spec.subRatio >= 0.42 {
            tags.append(.subby)
        }
        if spec.subRatio >= 0.30 && effectiveDurSec >= 0.24 {
            tags.append(.boomy)
        }

        // Dynamics & Transient Shape
        if attackMs <= 5.5 && earlyRatio >= 0.32 && crestDb >= 9.5 {
            tags.append(.punchy)
        }
        if effectiveDurSec <= 0.16 && tailEnergyRatio < 0.18 {
            tags.append(.tight)
        }
        if attackMs >= 14.0 || (crestDb < 8.5 && clipRatio < 0.02) {
            tags.append(.soft)
        }
        if clipRatio >= 0.035 || (crestDb < 7.8 && spec.flatness > 0.28) {
            tags.append(.distorted)
        }

        // Dry vs Reverb / Room
        let isReverby = (tailEnergyRatio >= 0.22 && effectiveDurSec >= 0.28 && (tailSideRatio >= 0.12 || tailEnergyRatio >= 0.38))
        if isReverby {
            tags.append(.reverb)
        } else if tailEnergyRatio < 0.16 || effectiveDurSec < 0.18 {
            tags.append(.dry)
        }

        // Duration & Stereo
        if effectiveDurSec < 0.14 {
            tags.append(.short)
        } else if effectiveDurSec > 0.55 {
            tags.append(.long)
        }
        tags.append(stereoCorrelation >= 0.96 ? .mono : .stereo)

        // Deduplicate preserving order
        var seen = Set<AcousticTag>()
        let uniqueTags = tags.filter { seen.insert($0).inserted }

        // 11. Traditional <-> Wild Score (0.0 = classic dry core, 1.0 = wild/processed outer fringe)
        let wildDistortion = min(clipRatio * 10.0, 1.0) * 0.34
        let wildReverb = min(tailEnergyRatio * 1.4, 1.0) * 0.24
        let wildStereo = min(max(0.0, (0.96 - stereoCorrelation) * 1.6), 1.0) * 0.16
        let wildLength = (durationSec > 1.2 || attackMs > 18.0) ? Float(0.20) : Float(0.0)
        let wildFlatness = (galaxy == .fxOthers ? Float(0.25) : Float(0.0)) + min(spec.flatness * 0.5, 0.18)
        let traditionalWildScore = min(max(wildDistortion + wildReverb + wildStereo + wildLength + wildFlatness, 0.0), 1.0)

        // 12. Deterministic 2D Constellation Coordinates inside Galaxy Sector
        let brightnessNorm = min(max(Float(log10(max(spec.centroidHz, 60.0) / 60.0) / log10(14_000.0 / 60.0)), 0.0), 1.0)
        let durNorm = min(max(Float(effectiveDurSec / 1.0), 0.0), 1.0)
        let coords = computeGalaxyCoordinates(
            galaxy: galaxy,
            traditionalWildScore: traditionalWildScore,
            brightness: brightnessNorm,
            durationNorm: durNorm,
            seedString: relativePath,
            mlOffset: mlHint?.embeddingOffset
        )

        let fileName = (relativePath as NSString).lastPathComponent
        let subfolder = (relativePath as NSString).deletingLastPathComponent

        return SampleItem(
            id: UUID(),
            folderID: folderID,
            relativePath: relativePath,
            fileName: fileName,
            subfolderPath: subfolder,
            fileSize: fileSize,
            modifiedAt: modifiedAt,
            sampleRate: Int(round(sampleRate)),
            channelCount: channelCount,
            durationSec: durationSec,
            waveformBins: bins,
            galaxy: galaxy,
            normalizedX: coords.x,
            normalizedY: coords.y,
            traditionalWildScore: traditionalWildScore,
            brightness: brightnessNorm,
            autoTags: uniqueTags,
            userTags: inheritedUserTags
        )
    }

    // MARK: - Spectral Profile via Accelerate vDSP FFT

    private struct SpectralProfile {
        var subRatio: Float        // 20 - 140 Hz
        var lowMidRatio: Float     // 140 - 450 Hz
        var midRatio: Float        // 450 - 2200 Hz
        var upperMidRatio: Float   // 2200 - 6000 Hz
        var highRatio: Float       // 6000 - 12000 Hz
        var airRatio: Float        // 12000 - 20000 Hz
        var centroidHz: Float
        var rollOff85Hz: Float
        var rollOff95Hz: Float
        var flatness: Float
    }

    private func computeSpectralProfile(
        mono: [Float],
        startIndex: Int,
        windowSize: Int = 4096,
        sampleRate: Double
    ) -> SpectralProfile {
        let log2n = vDSP_Length(log2(Double(windowSize)))
        let halfN = windowSize / 2
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return SpectralProfile(
                subRatio: 0, lowMidRatio: 0, midRatio: 0, upperMidRatio: 0,
                highRatio: 0, airRatio: 0, centroidHz: 1000, rollOff85Hz: 6000,
                rollOff95Hz: 10000, flatness: 0.2
            )
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var windowed = [Float](repeating: 0, count: windowSize)
        var hann = [Float](repeating: 0, count: windowSize)
        vDSP_hann_window(&hann, vDSP_Length(windowSize), Int32(vDSP_HANN_NORM))

        let available = max(0, min(windowSize, mono.count - startIndex))
        for i in 0..<available {
            windowed[i] = mono[startIndex + i] * hann[i]
        }

        var realp = [Float](repeating: 0, count: halfN)
        var imagp = [Float](repeating: 0, count: halfN)
        var mags = [Float](repeating: 0, count: halfN)

        realp.withUnsafeMutableBufferPointer { rBuf in
            imagp.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                windowed.withUnsafeBytes { rawBytes in
                    let complexPtr = rawBytes.bindMemory(to: DSPComplex.self)
                    vDSP_ctoz(complexPtr.baseAddress!, 2, &split, 1, vDSP_Length(halfN))
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(halfN))
            }
        }

        let binHz = Float(sampleRate / Double(windowSize))
        var totalEnergy: Float = 1e-12
        var subE: Float = 0
        var lowMidE: Float = 0
        var midE: Float = 0
        var upperMidE: Float = 0
        var highE: Float = 0
        var airE: Float = 0
        var weightedFreqSum: Float = 0
        var logMagSum: Double = 0
        var activeBins = 0

        for k in 1..<halfN {
            let f = Float(k) * binHz
            let e = mags[k]
            totalEnergy += e
            weightedFreqSum += f * e

            if e > 1e-12 {
                logMagSum += log(Double(e))
                activeBins += 1
            }

            if f < 140 { subE += e }
            else if f < 450 { lowMidE += e }
            else if f < 2200 { midE += e }
            else if f < 6000 { upperMidE += e }
            else if f < 12000 { highE += e }
            else { airE += e }
        }

        var cum: Float = 0
        var roll85: Float = Float(sampleRate * 0.45)
        var roll95: Float = Float(sampleRate * 0.45)
        var found85 = false
        for k in 1..<halfN {
            cum += mags[k]
            let ratio = cum / totalEnergy
            if !found85 && ratio >= 0.85 {
                roll85 = Float(k) * binHz
                found85 = true
            }
            if ratio >= 0.95 {
                roll95 = Float(k) * binHz
                break
            }
        }

        let geoMean = activeBins > 0 ? exp(logMagSum / Double(activeBins)) : 0.0
        let arithMean = Double(totalEnergy) / Double(max(1, halfN - 1))
        let flatness = Float(min(max(geoMean / max(arithMean, 1e-12), 0.0), 1.0))

        return SpectralProfile(
            subRatio: subE / totalEnergy,
            lowMidRatio: lowMidE / totalEnergy,
            midRatio: midE / totalEnergy,
            upperMidRatio: upperMidE / totalEnergy,
            highRatio: highE / totalEnergy,
            airRatio: airE / totalEnergy,
            centroidHz: weightedFreqSum / totalEnergy,
            rollOff85Hz: roll85,
            rollOff95Hz: roll95,
            flatness: flatness
        )
    }

    // MARK: - Drum Family Classification (vDSP + Optional CoreML Fusion)

    private func classifyFamily(
        spec: SpectralProfile,
        effectiveDurSec: Double,
        durationSec: Double,
        zcrHz: Float,
        clapPeaks: Int,
        hasPitchDrop: Bool,
        attackMs: Float,
        mlHint: OneShotMLHint?
    ) -> (SampleGalaxy, AcousticTag) {
        // Long atmospheric / non-percussive swells -> FX / Others
        if durationSec > 2.6 && attackMs > 45.0 {
            return (.fxOthers, .fx)
        }

        // High-confidence CoreML override when PANNs is stacked on top of vDSP
        if let hint = mlHint, hint.confidence >= 0.42, let mlGalaxy = hint.galaxy, let mlRole = hint.roleTag {
            // Protect obvious sub kicks & high-frequency hats from misclassification
            if mlGalaxy == .kicks && spec.subRatio >= 0.20 {
                return (.kicks, .kick)
            }
            if mlGalaxy == .hiHats && (spec.highRatio + spec.airRatio) >= 0.14 {
                return (.hiHats, effectiveDurSec > 0.65 ? .cymbal : .hiHat)
            }
            if mlGalaxy != .kicks && mlGalaxy != .hiHats {
                return (mlGalaxy, mlRole)
            }
        }

        let hfTotal = spec.highRatio + spec.airRatio
        let bodyLow = spec.subRatio + spec.lowMidRatio

        // 1. KICKS: Dominant sub/low energy or pitch-dropping low punch
        if (spec.subRatio >= 0.38 && spec.centroidHz < 1_600) || (hasPitchDrop && bodyLow >= 0.55) {
            return (.kicks, .kick)
        }

        // 2. HI-HATS & CYMBALS: Strong high-frequency energy + high ZCR
        if (hfTotal >= 0.30 && spec.subRatio < 0.12) || (spec.centroidHz >= 4_600 && zcrHz >= 2_800) {
            if effectiveDurSec >= 0.72 {
                return (.hiHats, .cymbal)
            }
            return (.hiHats, .hiHat)
        }

        // 3. CLAPS: Multi-peak staggered micro-transients with mid/upper-mid splash
        if clapPeaks >= 3 && spec.subRatio < 0.16 && (spec.midRatio + spec.upperMidRatio) >= 0.40 {
            return (.snares, .clap)
        }

        // 4. SNARES: Low-mid body + upper-mid/high wire noise
        if (spec.lowMidRatio >= 0.14 || spec.midRatio >= 0.25)
            && (spec.upperMidRatio + hfTotal) >= 0.20
            && spec.flatness >= 0.08
            && effectiveDurSec < 0.95 {
            return (.snares, .snare)
        }

        // 5. TOMS: Tonal low-mid resonance with low noise flatness
        if spec.lowMidRatio >= 0.34 && spec.flatness < 0.12 && spec.centroidHz < 1_100 {
            return (.percussion, .tom)
        }

        // 6. PERCUSSION: Short-to-mid tonal/wood/rim/shaker hits
        if effectiveDurSec < 0.85 && attackMs < 22.0 {
            return (.percussion, .percussion)
        }

        return (.fxOthers, .fx)
    }

    // MARK: - Helpers

    private func countMicroTransients(
        mono: [Float],
        start: Int,
        end: Int,
        peakAbs: Float,
        sampleRate: Double
    ) -> Int {
        guard end > start + 8 else { return 0 }
        let hop = max(1, Int(sampleRate * 0.0025)) // 2.5 ms envelope hops
        let thresh = peakAbs * 0.38
        var prevEnv: Float = 0
        var rising = false
        var peaks = 0

        var idx = start
        while idx < end {
            let blockEnd = min(end, idx + hop)
            var localMax: Float = 0
            for j in idx..<blockEnd {
                let a = abs(mono[j])
                if a > localMax { localMax = a }
            }
            if localMax > prevEnv * 1.15 && localMax >= thresh {
                rising = true
            } else if rising && localMax < prevEnv * 0.88 {
                peaks += 1
                rising = false
            }
            prevEnv = localMax
            idx = blockEnd
        }
        return peaks
    }

    private func buildWaveformBins(mono: [Float], count: Int) -> [Float] {
        guard !mono.isEmpty, count > 0 else { return [] }
        var bins = [Float](repeating: 0, count: count)
        var maxPeak: Float = 1e-6
        let step = Double(mono.count) / Double(count)

        for b in 0..<count {
            let s = Int(Double(b) * step)
            let e = min(mono.count, max(s + 1, Int(Double(b + 1) * step)))
            var p: Float = 0
            for i in s..<e {
                let a = abs(mono[i])
                if a > p { p = a }
            }
            bins[b] = p
            if p > maxPeak { maxPeak = p }
        }
        for b in 0..<count {
            bins[b] = min(max(bins[b] / maxPeak, 0.0), 1.0)
        }
        return bins
    }

    private func computeGalaxyCoordinates(
        galaxy: SampleGalaxy,
        traditionalWildScore: Float,
        brightness: Float,
        durationNorm: Float,
        seedString: String,
        mlOffset: (Float, Float)?
    ) -> (x: Float, y: Float) {
        let anchor = galaxy.anchorPoint
        // Stable hash jitter so identical acoustic stats never stack onto the exact same pixel
        var hash: UInt64 = 14695981039346656037
        for byte in seedString.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let jitterAngle = Float(hash & 0xFFFF) / 65535.0 * 0.45
        let jitterRadius = (Float((hash >> 16) & 0xFFFF) / 65535.0 - 0.5) * 0.032

        // Angle maps sonic brightness + duration cleanly around the galaxy
        let baseAngle = (brightness * 1.65 + durationNorm * 0.75) * Float.pi * 2.0 + jitterAngle
        // Radius maps Traditional (0.0 -> tight bright core) to Wild (1.0 -> wider outer fringe)
        let baseRadius: Float = 0.018 + pow(traditionalWildScore, 0.85) * 0.135 + jitterRadius

        var x = Float(anchor.x) + cos(baseAngle) * baseRadius * 1.12
        var y = Float(anchor.y) + sin(baseAngle) * baseRadius * 0.92

        if let offset = mlOffset {
            x += offset.0 * 0.038
            y += offset.1 * 0.032
        }

        return (
            x: min(max(x, 0.05), 0.95),
            y: min(max(y, 0.08), 0.92)
        )
    }
}