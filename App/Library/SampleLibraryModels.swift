import Foundation
import SwiftUI

// MARK: - Constellation Galaxy Families

enum SampleGalaxy: String, CaseIterable, Codable, Identifiable, Sendable {
    case kicks = "KICKS"
    case snares = "SNARES"
    case hiHats = "HI-HATS"
    case percussion = "PERCUSSION"
    case fxOthers = "FX / OTHERS"

    var id: String { rawValue }

    var shortPickerLabel: String {
        switch self {
        case .kicks:      return "KICKS"
        case .snares:     return "SNARES"
        case .hiHats:     return "HI-HATS"
        case .percussion: return "PERCUSSION"
        case .fxOthers:   return "FX"
        }
    }

    /// Static 3D galactic coordinates arranged around the central Sun at (0, 0, 0)
    /// (+X right, +Y up, +Z toward camera)
    var anchor3D: (x: Float, y: Float, z: Float) {
        switch self {
        case .kicks:      return (-0.80, -0.02,  0.46)
        case .snares:     return ( 0.18, -0.02,  0.58)
        case .fxOthers:   return ( 1.00,  0.01, -0.04)
        case .hiHats:     return ( 0.36,  0.03, -0.62)
        case .percussion: return (-0.56,  0.02, -0.52)
        }
    }

    /// Toned-down solar-plasma core -> mid -> outer neon colors (crisp & non-blinding)
    var coreColor: Color {
        switch self {
        case .kicks:      return Color(red: 1.00, green: 0.91, blue: 0.76)
        case .snares:     return Color(red: 1.00, green: 0.94, blue: 0.74)
        case .hiHats:     return Color(red: 0.84, green: 0.97, blue: 1.00)
        case .percussion: return Color(red: 0.98, green: 0.84, blue: 1.00)
        case .fxOthers:   return Color(red: 0.80, green: 0.99, blue: 0.92)
        }
    }

    var midColor: Color {
        switch self {
        case .kicks:      return Color(red: 0.98, green: 0.44, blue: 0.20)
        case .snares:     return Color(red: 0.98, green: 0.72, blue: 0.20)
        case .hiHats:     return Color(red: 0.24, green: 0.80, blue: 0.98)
        case .percussion: return Color(red: 0.84, green: 0.36, blue: 0.95)
        case .fxOthers:   return Color(red: 0.22, green: 0.88, blue: 0.70)
        }
    }

    var outerColor: Color {
        switch self {
        case .kicks:      return Color(red: 0.86, green: 0.20, blue: 0.22)
        case .snares:     return Color(red: 0.88, green: 0.44, blue: 0.12)
        case .hiHats:     return Color(red: 0.20, green: 0.48, blue: 0.92)
        case .percussion: return Color(red: 0.56, green: 0.24, blue: 0.92)
        case .fxOthers:   return Color(red: 0.16, green: 0.58, blue: 0.66)
        }
    }
}

// MARK: - Auto-Detected Acoustic Tags (vDSP + Optional CoreML)

enum AcousticTagCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case type = "TYPE / ROLE"
    case timbre = "TIMBRE / CHARACTER"
    case processing = "DYNAMICS & SPACE"

    var id: String { rawValue }
}

enum AcousticTag: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    // Type / Role
    case kick = "Kick"
    case snare = "Snare"
    case clap = "Clap"
    case hiHat = "Hi-Hat"
    case tom = "Tom"
    case cymbal = "Cymbal"
    case percussion = "Perc"
    case fx = "FX"

    // Timbre / Character
    case hiFi = "Hi-Fi"
    case loFi = "Lo-Fi"
    case warm = "Warm"
    case crisp = "Crisp"
    case airy = "Airy"
    case punchy = "Punchy"
    case tight = "Tight"
    case boomy = "Boomy"
    case subby = "Subby"
    case soft = "Soft"
    case distorted = "Distorted"

    // Dynamics & Space
    case dry = "Dry"
    case reverb = "Reverb"
    case short = "Short"
    case long = "Long"
    case mono = "Mono"
    case stereo = "Stereo"

    var id: String { rawValue }

    var category: AcousticTagCategory {
        switch self {
        case .kick, .snare, .clap, .hiHat, .tom, .cymbal, .percussion, .fx:
            return .type
        case .hiFi, .loFi, .warm, .crisp, .airy, .punchy, .tight, .boomy, .subby, .soft, .distorted:
            return .timbre
        case .dry, .reverb, .short, .long, .mono, .stereo:
            return .processing
        }
    }

    static func tags(in category: AcousticTagCategory) -> [AcousticTag] {
        allCases.filter { $0.category == category }
    }
}

// MARK: - Traditional <-> Wild Filter Mode

enum TraditionalWildMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case all = "TRAD ↔ WILD"
    case traditional = "TRADITIONAL"
    case wild = "WILD"

    var id: String { rawValue }

    var next: TraditionalWildMode {
        switch self {
        case .all:         return .traditional
        case .traditional: return .wild
        case .wild:        return .all
        }
    }

    func matches(score: Float) -> Bool {
        switch self {
        case .all:         return true
        case .traditional: return score <= 0.48
        case .wild:        return score >= 0.52
        }
    }
}

// MARK: - Linked External iPad Folder (Security-Scoped Bookmark)

struct LinkedSampleFolder: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    var displayName: String
    var bookmarkData: Data
    var addedAt: Date
    var lastScannedAt: Date?
    var sampleCount: Int
    var defaultUserTags: [String]

    init(
        id: UUID = UUID(),
        displayName: String,
        bookmarkData: Data,
        addedAt: Date = Date(),
        lastScannedAt: Date? = nil,
        sampleCount: Int = 0,
        defaultUserTags: [String] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.bookmarkData = bookmarkData
        self.addedAt = addedAt
        self.lastScannedAt = lastScannedAt
        self.sampleCount = sampleCount
        self.defaultUserTags = defaultUserTags
    }
}

// MARK: - Indexed One-Shot Sample Entry

struct SampleItem: Codable, Identifiable, Hashable, Sendable {
    let id: UUID
    let folderID: UUID
    /// Path relative to the linked folder root (e.g. "Kicks/Punchy_Kick_04.wav")
    let relativePath: String
    let fileName: String
    let subfolderPath: String
    let fileSize: Int64
    let modifiedAt: Date

    // Audio Metadata
    let sampleRate: Int
    let channelCount: Int
    let durationSec: Double
    let waveformBins: [Float]

    // Acoustic & 3D Constellation Local Cluster Coordinates (-1...1 inside its galaxy)
    var galaxy: SampleGalaxy
    var normalizedX: Float
    var normalizedY: Float
    var normalizedZ: Float
    /// 0.0 = clean/traditional cluster core, 1.0 = processed/wild outer fringe
    var traditionalWildScore: Float
    var brightness: Float
    var autoTags: [AcousticTag]
    var userTags: [String]

    var displayTitle: String {
        (fileName as NSString).deletingPathExtension
    }

    var formattedInfo: String {
        let khz = String(format: "%.1fk", Double(sampleRate) / 1000.0)
        let ch = channelCount == 1 ? "Mono" : "Stereo"
        let dur = durationSec < 1.0
            ? "\(Int(round(durationSec * 1000.0)))ms"
            : String(format: "%.2fs", durationSec)
        return "\(khz) · \(ch) · \(dur)"
    }

    var allTagLabels: [String] {
        autoTags.map(\.rawValue) + userTags
    }

    enum CodingKeys: String, CodingKey {
        case id, folderID, relativePath, fileName, subfolderPath, fileSize, modifiedAt
        case sampleRate, channelCount, durationSec, waveformBins
        case galaxy, normalizedX, normalizedY, normalizedZ
        case traditionalWildScore, brightness, autoTags, userTags
    }

    init(
        id: UUID,
        folderID: UUID,
        relativePath: String,
        fileName: String,
        subfolderPath: String,
        fileSize: Int64,
        modifiedAt: Date,
        sampleRate: Int,
        channelCount: Int,
        durationSec: Double,
        waveformBins: [Float],
        galaxy: SampleGalaxy,
        normalizedX: Float,
        normalizedY: Float,
        normalizedZ: Float,
        traditionalWildScore: Float,
        brightness: Float,
        autoTags: [AcousticTag],
        userTags: [String]
    ) {
        self.id = id
        self.folderID = folderID
        self.relativePath = relativePath
        self.fileName = fileName
        self.subfolderPath = subfolderPath
        self.fileSize = fileSize
        self.modifiedAt = modifiedAt
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.durationSec = durationSec
        self.waveformBins = waveformBins
        self.galaxy = galaxy
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.normalizedZ = normalizedZ
        self.traditionalWildScore = traditionalWildScore
        self.brightness = brightness
        self.autoTags = autoTags
        self.userTags = userTags
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        folderID = try c.decode(UUID.self, forKey: .folderID)
        relativePath = try c.decode(String.self, forKey: .relativePath)
        fileName = try c.decode(String.self, forKey: .fileName)
        subfolderPath = try c.decode(String.self, forKey: .subfolderPath)
        fileSize = try c.decode(Int64.self, forKey: .fileSize)
        modifiedAt = try c.decode(Date.self, forKey: .modifiedAt)
        sampleRate = try c.decode(Int.self, forKey: .sampleRate)
        channelCount = try c.decode(Int.self, forKey: .channelCount)
        durationSec = try c.decode(Double.self, forKey: .durationSec)
        waveformBins = try c.decode([Float].self, forKey: .waveformBins)
        galaxy = try c.decode(SampleGalaxy.self, forKey: .galaxy)
        normalizedX = try c.decode(Float.self, forKey: .normalizedX)
        normalizedY = try c.decode(Float.self, forKey: .normalizedY)
        normalizedZ = try c.decodeIfPresent(Float.self, forKey: .normalizedZ) ?? 0.0
        traditionalWildScore = try c.decode(Float.self, forKey: .traditionalWildScore)
        brightness = try c.decode(Float.self, forKey: .brightness)
        autoTags = try c.decode([AcousticTag].self, forKey: .autoTags)
        userTags = try c.decode([String].self, forKey: .userTags)
    }
}

// MARK: - Persistent Library Cache Container

struct SampleLibraryIndex: Codable, Sendable {
    static let currentSchemaVersion = 2

    var schemaVersion: Int = SampleLibraryIndex.currentSchemaVersion
    var folders: [LinkedSampleFolder] = []
    var samples: [SampleItem] = []
    var customTagCatalog: [String] = []
    var useFilenameHints: Bool = true
}

// MARK: - Browser Load Settings Payload (RAW vs APPLY SETTINGS)

struct BrowserPreviewSettings: Equatable, Sendable {
    var pitchSemitones: Float = 0.0
    var hpfFreqHz: Float = 20.0
    var lpfFreqHz: Float = 20_000.0

    var isPitchActive: Bool { abs(pitchSemitones) >= 0.05 }
    var isHpfActive: Bool { hpfFreqHz > 22.0 }
    var isLpfActive: Bool { lpfFreqHz < 19_500.0 }
    var hasAnyActiveSetting: Bool { isPitchActive || isHpfActive || isLpfActive }
}