import Foundation
import AVFoundation
import Accelerate

// MARK: - Fast vDSP Acoustic Feature + Filename-First / Folder-Fallback + 3D Cluster Analyzer

final class OneShotAnalyzer: @unchecked Sendable {
    static let supportedExtensions: Set<String> = ["wav", "aif", "aiff", "caf", "mp3", "m4a", "flac"]
    static let waveformBinCount = 64

    func analyze(
        fileURL: URL,
        folderID: UUID,
        relativePath: String,
        fileSize: Int64,
        modifiedAt: Date,
        inheritedUserTags: [String],
        manualGalaxyOverride: SampleGalaxy? = nil,
        useFilenameHints: Bool = true
    ) -> SampleItem? {
        guard let audioFile = try? AVAudioFile(forReading: fileURL) else { return nil }

        let format = audioFile.processingFormat
        let sampleRate = max(8_000.0, format.sampleRate)
        let totalFrames = Int(audioFile.length)
        guard totalFrames > 32 else { return nil }

        let durationSec = Double(totalFrames) / sampleRate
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

        // 1. Mono Mix + 1-pole DC Blocker
        var mono = [Float](repeating: 0, count: frameCount)
        var peakAbs: Float = 0
        var peakIndex: Int = 0
        var sumSq: Double = 0
        var sumL2: Double = 0
        var sumR2: Double = 0
        var sumLR: Double = 0

        var prevIn: Float = 0
        var prevOut: Float = 0
        let dcR: Float = 0.995

        for i in 0..<frameCount {
            let l = leftPtr[i]
            let r = rightPtr[i]
            let rawM = channelCount > 1 ? 0.5 * (l + r) : l
            let m = rawM - prevIn + dcR * prevOut
            prevIn = rawM
            prevOut = m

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

        let stereoCorrelation: Float = {
            if channelCount <= 1 { return 1.0 }
            let denom = sqrt(max(sumL2 * sumR2, 1e-12))
            return Float(min(max(sumLR / denom, -1.0), 1.0))
        }()

        let clipThreshold = peakAbs * 0.96
        var clippedCount = 0
        let clipWindow = max(1, min(frameCount, Int(sampleRate * 0.15)))
        for i in 0..<clipWindow where abs(mono[i]) >= clipThreshold {
            clippedCount += 1
        }
        let clipRatio = Float(clippedCount) / Float(clipWindow)

        // 2. Effective Audible Duration (-36 dB from peak)
        let silenceThresh = peakAbs * 0.01585
        var lastAudible = peakIndex
        for i in stride(from: frameCount - 1, through: peakIndex, by: -1) {
            if abs(mono[i]) >= silenceThresh {
                lastAudible = i
                break
            }
        }
        let effectiveDurSec = max(0.01, Double(max(1, lastAudible - peakIndex)) / sampleRate)

        // 3. Attack Rise Time (10% -> 90%) & Tail Energy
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

        let clapPeaks = countMicroTransients(
            mono: mono,
            start: max(0, idx10),
            end: min(frameCount, idx10 + Int(sampleRate * 0.048)),
            peakAbs: peakAbs,
            sampleRate: sampleRate
        )

        let zcrEnd = min(frameCount, peakIndex + Int(sampleRate * 0.11))
        var zcrCrossings = 0
        if zcrEnd > peakIndex + 2 {
            for i in (peakIndex + 1)..<zcrEnd {
                if (mono[i] >= 0 && mono[i - 1] < 0) || (mono[i] < 0 && mono[i - 1] >= 0) {
                    zcrCrossings += 1
                }
            }
        }
        let zcrHz = Float(Double(zcrCrossings) * sampleRate / Double(max(1, 2 * (zcrEnd - peakIndex))))

        // 4. Perceptual-Weighted Spectral Profile via Accelerate vDSP FFT
        let spec = computeSpectralProfile(mono: mono, startIndex: max(0, peakIndex - 64), sampleRate: sampleRate)
        let earlySpec = computeSpectralProfile(mono: mono, startIndex: max(0, peakIndex - 32), windowSize: 1024, sampleRate: sampleRate)
        let bodyStart = min(max(0, frameCount - 1024), peakIndex + Int(sampleRate * 0.025))
        let bodySpec = computeSpectralProfile(mono: mono, startIndex: bodyStart, windowSize: 1024, sampleRate: sampleRate)
        let hasPitchDrop = (earlySpec.centroidHz > bodySpec.centroidHz * 1.28) && (bodySpec.subPowerRatio > 0.36)

        let bins = buildWaveformBins(mono: mono, count: Self.waveformBinCount)

        // 5. Filename-First -> Parent-Folder Fallback (Specific Drum Roles Checked BEFORE "808")
        let nameHint = useFilenameHints ? parsePathHint(relativePath: relativePath) : nil

        // 6. Classify Drum Family (Respecting Locked Manual Override If Present)
        let (galaxy, roleTag): (SampleGalaxy, AcousticTag) = {
            if let locked = manualGalaxyOverride {
                return (locked, locked.defaultRoleTag)
            }
            return classifyFamily(
                spec: spec,
                effectiveDurSec: effectiveDurSec,
                durationSec: durationSec,
                zcrHz: zcrHz,
                clapPeaks: clapPeaks,
                hasPitchDrop: hasPitchDrop,
                attackMs: attackMs,
                nameHint: nameHint
            )
        }()

        var tags: [AcousticTag] = [roleTag]

        if spec.rollOff95Hz < 8_200 || (spec.airMagRatio < 0.03 && spec.highMagRatio < 0.08 && galaxy != .kicks) {
            tags.append(.loFi)
        } else if spec.rollOff95Hz >= 12_800 && (spec.airMagRatio >= 0.07 || spec.highMagRatio >= 0.18) && clipRatio < 0.04 {
            tags.append(.hiFi)
        }

        if spec.centroidHz < 1_450 && spec.highMagRatio < 0.14 { tags.append(.warm) }
        if spec.highMagRatio >= 0.22 || spec.centroidHz >= 4_200 { tags.append(.crisp) }
        if spec.airMagRatio >= 0.11 { tags.append(.airy) }
        if spec.subPowerRatio >= 0.42 { tags.append(.subby) }
        if spec.subPowerRatio >= 0.30 && effectiveDurSec >= 0.24 { tags.append(.boomy) }

        if attackMs <= 5.5 && earlyRatio >= 0.32 && crestDb >= 9.5 { tags.append(.punchy) }
        if effectiveDurSec <= 0.16 && tailEnergyRatio < 0.18 { tags.append(.tight) }
        if attackMs >= 14.0 || (crestDb < 8.5 && clipRatio < 0.02) { tags.append(.soft) }
        if clipRatio >= 0.035 || (crestDb < 7.8 && spec.flatness > 0.28) { tags.append(.distorted) }

        let isReverby = (tailEnergyRatio >= 0.22 && effectiveDurSec >= 0.28 && (tailSideRatio >= 0.12 || tailEnergyRatio >= 0.38))
        if isReverby {
            tags.append(.reverb)
        } else if tailEnergyRatio < 0.16 || effectiveDurSec < 0.18 {
            tags.append(.dry)
        }

        if effectiveDurSec < 0.14 { tags.append(.short) }
        else if effectiveDurSec > 0.55 { tags.append(.long) }
        tags.append(stereoCorrelation >= 0.96 ? .mono : .stereo)

        var seen = Set<AcousticTag>()
        let uniqueTags = tags.filter { seen.insert($0).inserted }

        let wildDistortion = min(clipRatio * 9.5, 1.0) * 0.34
        let wildReverb = min(tailEnergyRatio * 1.35, 1.0) * 0.26
        let wildStereo = min(max(0.0, (0.96 - stereoCorrelation) * 1.5), 1.0) * 0.18
        let wildLength = (durationSec > 1.4 || attackMs > 18.0) ? Float(0.18) : Float(0.0)
        let wildFlatness = min(spec.flatness * 0.45, 0.18)
        let traditionalWildScore = min(max(wildDistortion + wildReverb + wildStereo + wildLength + wildFlatness, 0.0), 1.0)

        let brightnessNorm = min(max(Float(log10(max(spec.centroidHz, 60.0) / 60.0) / log10(14_000.0 / 60.0)), 0.0), 1.0)
        let durNorm = min(max(Float(effectiveDurSec / 1.0), 0.0), 1.0)
        let coords = computeLocalCluster3D(
            traditionalWildScore: traditionalWildScore,
            brightness: brightnessNorm,
            durationNorm: durNorm,
            tailRatio: tailEnergyRatio,
            seedString: relativePath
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
            manualGalaxyOverride: manualGalaxyOverride,
            normalizedX: coords.x,
            normalizedY: coords.y,
            normalizedZ: coords.z,
            traditionalWildScore: traditionalWildScore,
            brightness: brightnessNorm,
            autoTags: uniqueTags,
            userTags: inheritedUserTags
        )
    }

    // MARK: - Filename-First + Folder-Fallback Parser (808 Prefix Protected)

    private struct FilenameHint {
        let galaxy: SampleGalaxy
        let roleTag: AcousticTag
        let isLoopOrFX: Bool
        let requiresSubSanityCheck: Bool
    }

    private func parsePathHint(relativePath: String) -> FilenameHint? {
        let fileNameNoExt = ((relativePath as NSString).lastPathComponent as NSString).deletingPathExtension
        // 1. Filename always wins over parent folder names (e.g. "808 Kit/Closed_Hat_02.wav" -> HI-HATS)
        if let fileHint = matchTokens(in: fileNameNoExt, allowBare808: true) {
            return fileHint
        }
        // 2. Parent subfolder fallback for unnamed files (e.g. "My Samples/Hi-Hats/012.wav" -> HI-HATS)
        let subfolder = (relativePath as NSString).deletingLastPathComponent
        if !subfolder.isEmpty && subfolder != "." && subfolder != "/" {
            // Check nearest parent folders first, ignoring bare "808" kit folder names so "808 Kit/012.wav" uses audio
            let components = subfolder.split(separator: "/").reversed()
            for comp in components {
                if let folderHint = matchTokens(in: String(comp), allowBare808: false) {
                    return folderHint
                }
            }
        }
        return nil
    }

    private func matchTokens(in text: String, allowBare808: Bool) -> FilenameHint? {
        let spaced = text.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
        let lower = spaced.lowercased()

        let rawTokens = lower.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        var tokens = Set<String>(rawTokens)
        for tok in rawTokens {
            let lettersOnly = tok.trimmingCharacters(in: .decimalDigits)
            if lettersOnly.count >= 2 {
                tokens.insert(lettersOnly)
            }
        }

        // 1. Loops / FX first
        let fxTokens: Set<String> = [
            "fx", "sfx", "riser", "risers", "sweep", "sweeps", "impact", "impacts",
            "downlifter", "uplifter", "drone", "drones", "atmos", "atmosphere",
            "vox", "vocal", "vocals", "chant", "scratch", "laser", "zap", "siren",
            "transition", "texture", "textures", "noise", "loop", "loops", "top", "break", "breaks"
        ]
        if !tokens.isDisjoint(with: fxTokens) {
            return FilenameHint(galaxy: .fxOthers, roleTag: .fx, isLoopOrFX: true, requiresSubSanityCheck: false)
        }

        // 2. Specific drum roles checked BEFORE "808" / Kick
        let hatTokens: Set<String> = [
            "hat", "hats", "hihat", "hihats", "hh", "ch", "oh", "chh", "ohh",
            "closedhat", "openhat", "pedalhat", "openhh", "closedhh"
        ]
        if !tokens.isDisjoint(with: hatTokens) || lower.contains("hi hat") || lower.contains("hi-hat") || lower.contains("open hat") || lower.contains("closed hat") {
            return FilenameHint(galaxy: .hiHats, roleTag: .hiHat, isLoopOrFX: false, requiresSubSanityCheck: false)
        }

        let cymbalTokens: Set<String> = ["cymbal", "cymbals", "cym", "crash", "crashes", "ride", "rides", "splash", "china"]
        if !tokens.isDisjoint(with: cymbalTokens) {
            return FilenameHint(galaxy: .hiHats, roleTag: .cymbal, isLoopOrFX: false, requiresSubSanityCheck: false)
        }

        let clapTokens: Set<String> = ["clap", "claps", "clp", "snap", "snaps", "handclap"]
        if !tokens.isDisjoint(with: clapTokens) {
            return FilenameHint(galaxy: .snares, roleTag: .clap, isLoopOrFX: false, requiresSubSanityCheck: false)
        }

        let snareTokens: Set<String> = [
            "snare", "snares", "snr", "sd", "rimshot", "rimshots", "sidestick", "crossstick"
        ]
        if !tokens.isDisjoint(with: snareTokens) {
            return FilenameHint(galaxy: .snares, roleTag: .snare, isLoopOrFX: false, requiresSubSanityCheck: false)
        }

        let tomTokens: Set<String> = ["tom", "toms", "floortom", "racktom"]
        if !tokens.isDisjoint(with: tomTokens) {
            return FilenameHint(galaxy: .percussion, roleTag: .tom, isLoopOrFX: false, requiresSubSanityCheck: false)
        }

        let percTokens: Set<String> = [
            "perc", "percs", "percussion", "rim", "cowbell", "cb", "shaker", "shakers",
            "tamb", "tambourine", "conga", "congas", "bongo", "bongos", "timbale",
            "clave", "claves", "woodblock", "block", "triangle", "cabasa", "guiro",
            "agogo", "maraca", "maracas", "bell", "bells", "chime", "foley", "djembe", "tabla"
        ]
        if !tokens.isDisjoint(with: percTokens) {
            return FilenameHint(galaxy: .percussion, roleTag: .percussion, isLoopOrFX: false, requiresSubSanityCheck: false)
        }

        // 3. Explicit Kick keywords
        let explicitKickTokens: Set<String> = [
            "kick", "kicks", "kck", "kik", "bd", "bassdrum", "subkick", "stomp"
        ]
        if !tokens.isDisjoint(with: explicitKickTokens) || lower.contains("bass drum") || lower.contains("sub kick") {
            return FilenameHint(galaxy: .kicks, roleTag: .kick, isLoopOrFX: false, requiresSubSanityCheck: false)
        }

        // 4. Bare "808" ONLY when no other drum role matched, with acoustic sub-bass sanity check
        if allowBare808 && !tokens.isDisjoint(with: ["808", "808s"]) {
            return FilenameHint(galaxy: .kicks, roleTag: .kick, isLoopOrFX: false, requiresSubSanityCheck: true)
        }

        return nil
    }

    private func countMicroTransients(mono: [Float], start: Int, end: Int, peakAbs: Float, sampleRate: Double) -> Int {
        guard end > start + 8 else { return 0 }
        let hop = max(1, Int(sampleRate * 0.0025))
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

    private func computeSpectralProfile(mono: [Float], startIndex: Int, windowSize: Int = 4096, sampleRate: Double) -> SpectralProfile {
        let log2n = vDSP_Length(log2(Double(windowSize)))
        let halfN = windowSize / 2
        guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return SpectralProfile(
                subPowerRatio: 0, subMagRatio: 0, lowMidMagRatio: 0, midMagRatio: 0,
                upperMidMagRatio: 0, highMagRatio: 0, airMagRatio: 0,
                centroidHz: 1000, rollOff95Hz: 10000, flatness: 0.2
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
        var powers = [Float](repeating: 0, count: halfN)

        realp.withUnsafeMutableBufferPointer { rBuf in
            imagp.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                windowed.withUnsafeBytes { rawBytes in
                    let complexPtr = rawBytes.bindMemory(to: DSPComplex.self)
                    vDSP_ctoz(complexPtr.baseAddress!, 2, &split, 1, vDSP_Length(halfN))
                }
                vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &powers, 1, vDSP_Length(halfN))
            }
        }

        let binHz = Float(sampleRate / Double(windowSize))
        var totalPower: Float = 1e-12
        var subPower: Float = 0

        var totalWeightedMag: Float = 1e-12
        var subM: Float = 0
        var lowMidM: Float = 0
        var midM: Float = 0
        var upperMidM: Float = 0
        var highM: Float = 0
        var airM: Float = 0
        var weightedFreqSum: Float = 0
        var logPowerSum: Double = 0
        var activeBins = 0

        for k in 1..<halfN {
            let f = Float(k) * binHz
            if f < 28.0 { continue }

            let p = powers[k]
            let mag = sqrt(max(p, 0.0))
            let pWeight = pow(max(f, 30.0) / 1000.0, 0.28)
            let wMag = mag * pWeight

            totalPower += p
            if f < 140.0 { subPower += p }

            totalWeightedMag += wMag
            weightedFreqSum += f * wMag

            if p > 1e-12 {
                logPowerSum += log(Double(p))
                activeBins += 1
            }

            if f < 140 { subM += wMag }
            else if f < 450 { lowMidM += wMag }
            else if f < 2200 { midM += wMag }
            else if f < 6000 { upperMidM += wMag }
            else if f < 12000 { highM += wMag }
            else { airM += wMag }
        }

        var cumMag: Float = 0
        var roll95: Float = Float(sampleRate * 0.45)
        for k in 1..<halfN {
            let f = Float(k) * binHz
            if f < 28.0 { continue }
            let wMag = sqrt(max(powers[k], 0.0)) * pow(max(f, 30.0) / 1000.0, 0.28)
            cumMag += wMag
            if cumMag / totalWeightedMag >= 0.95 {
                roll95 = f
                break
            }
        }

        let geoMean = activeBins > 0 ? exp(logPowerSum / Double(activeBins)) : 0.0
        let arithMean = Double(totalPower) / Double(max(1, activeBins))
        let flatness = Float(min(max(geoMean / max(arithMean, 1e-12), 0.0), 1.0))

        return SpectralProfile(
            subPowerRatio: subPower / totalPower,
            subMagRatio: subM / totalWeightedMag,
            lowMidMagRatio: lowMidM / totalWeightedMag,
            midMagRatio: midM / totalWeightedMag,
            upperMidMagRatio: upperMidM / totalWeightedMag,
            highMagRatio: highM / totalWeightedMag,
            airMagRatio: airM / totalWeightedMag,
            centroidHz: weightedFreqSum / totalWeightedMag,
            rollOff95Hz: roll95,
            flatness: flatness
        )
    }

    private func classifyFamily(
        spec: SpectralProfile,
        effectiveDurSec: Double,
        durationSec: Double,
        zcrHz: Float,
        clapPeaks: Int,
        hasPitchDrop: Bool,
        attackMs: Float,
        nameHint: FilenameHint?
    ) -> (SampleGalaxy, AcousticTag) {
        if durationSec > 4.5 {
            return (.fxOthers, .fx)
        }
        if durationSec > 3.2 && attackMs > 32.0 {
            return (.fxOthers, .fx)
        }

        if let hint = nameHint {
            if hint.isLoopOrFX {
                return (.fxOthers, .fx)
            }
            if hint.requiresSubSanityCheck {
                // Only route bare "808" names to Kicks if they genuinely carry low-end weight
                if spec.subPowerRatio >= 0.24 && (spec.highMagRatio + spec.airMagRatio) < 0.35 {
                    return (.kicks, .kick)
                }
            } else if durationSec <= 3.8 || hint.galaxy == .kicks || hint.roleTag == .cymbal {
                return (hint.galaxy, hint.roleTag)
            }
        }

        let hfMag = spec.highMagRatio + spec.airMagRatio
        let upperMag = spec.upperMidMagRatio + hfMag

        let kickScore: Float =
            spec.subPowerRatio * 1.45
            + spec.subMagRatio * 1.60
            + (hasPitchDrop ? 0.55 : 0.0)
            + (spec.centroidHz < 1_300 ? 0.35 : 0.0)
            - (hfMag > 0.28 ? 0.90 : 0.0)
            - (zcrHz > 2_000 ? 0.65 : 0.0)

        let hatScore: Float =
            hfMag * 1.85
            + (spec.centroidHz > 4_400 ? 0.55 : 0.0)
            + (zcrHz > 2_600 ? 0.45 : 0.0)
            - spec.subPowerRatio * 1.40

        let snareScore: Float =
            (spec.lowMidMagRatio * 1.10 + spec.midMagRatio * 1.05 + spec.upperMidMagRatio * 0.95)
            + (spec.flatness > 0.06 ? 0.28 : 0.0)
            + (clapPeaks >= 3 ? 0.35 : 0.0)
            - (spec.subPowerRatio > 0.58 ? 0.65 : 0.0)
            - (hfMag > 0.58 ? 0.55 : 0.0)
            - (effectiveDurSec > 1.1 ? 0.45 : 0.0)

        let percScore: Float =
            (spec.lowMidMagRatio + spec.midMagRatio) * 1.15
            + (spec.flatness < 0.09 ? 0.45 : 0.0)
            + (effectiveDurSec < 0.75 && attackMs < 18.0 ? 0.20 : 0.0)
            - (spec.subPowerRatio > 0.55 ? 0.55 : 0.0)
            - (hfMag > 0.50 ? 0.45 : 0.0)

        let fxScore: Float =
            (durationSec > 1.8 ? 0.65 : 0.0)
            + (attackMs > 25.0 ? 0.65 : 0.0)
            + (effectiveDurSec > 1.5 ? 0.45 : 0.0)

        let bestScore = max(kickScore, max(hatScore, max(snareScore, max(percScore, fxScore))))

        if bestScore == fxScore && fxScore >= 0.75 { return (.fxOthers, .fx) }
        if bestScore == kickScore && kickScore >= 0.65 { return (.kicks, .kick) }
        if bestScore == hatScore && hatScore >= 0.65 { return (.hiHats, effectiveDurSec >= 0.68 ? .cymbal : .hiHat) }
        if bestScore == snareScore && snareScore >= 0.58 {
            if clapPeaks >= 3 && spec.subPowerRatio < 0.14 && spec.lowMidMagRatio < 0.16 && upperMag >= 0.35 {
                return (.snares, .clap)
            }
            return (.snares, .snare)
        }
        if bestScore == percScore && percScore >= 0.50 {
            if spec.lowMidMagRatio >= 0.28 && spec.centroidHz < 1_100 && spec.flatness < 0.10 {
                return (.percussion, .tom)
            }
            return (.percussion, .percussion)
        }

        return (.fxOthers, .fx)
    }

    private struct SpectralProfile {
        var subPowerRatio: Float
        var subMagRatio: Float
        var lowMidMagRatio: Float
        var midMagRatio: Float
        var upperMidMagRatio: Float
        var highMagRatio: Float
        var airMagRatio: Float
        var centroidHz: Float
        var rollOff95Hz: Float
        var flatness: Float
    }

    private func computeLocalCluster3D(
        traditionalWildScore: Float,
        brightness: Float,
        durationNorm: Float,
        tailRatio: Float,
        seedString: String
    ) -> (x: Float, y: Float, z: Float) {
        var hash: UInt64 = 14695981039346656037
        for byte in seedString.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let u1 = Float(hash & 0xFFFF) / 65535.0
        let u2 = Float((hash >> 16) & 0xFFFF) / 65535.0
        let u3 = Float((hash >> 32) & 0xFFFF) / 65535.0

        let angle = (brightness * 1.45 + durationNorm * 0.55 + u1 * 0.42) * Float.pi * 2.0
        let radialSeed = min(max(traditionalWildScore * 0.72 + u2 * 0.28, 0.0), 1.0)
        let radius = 0.05 + sqrt(radialSeed) * 0.92

        let x = cos(angle) * radius
        let z = sin(angle) * radius

        let rawY = ((durationNorm * 0.45 + min(tailRatio * 1.2, 1.0) * 0.35 + u3 * 0.20) * 2.0 - 1.0)
        let y = rawY * (1.0 - radius * 0.35)

        return (
            x: min(max(x, -1.0), 1.0),
            y: min(max(y, -1.0), 1.0),
            z: min(max(z, -1.0), 1.0)
        )
    }
}