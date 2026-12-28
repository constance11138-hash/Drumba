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

    /// Anchor center in normalized 0...1 Constellation space (matches preview layout)
    var anchorPoint: CGPoint {
        switch self {
        case .kicks:      return CGPoint(x: 0.25, y: 0.72)
        case .percussion: return CGPoint(x: 0.27, y: 0.25)
        case .snares:     return CGPoint(x: 0.52, y: 0.49)
        case .hiHats:     return CGPoint(x: 0.76, y: 0.26)
        case .fxOthers:   return CGPoint(x: 0.78, y: 0.72)
        }
    }

    /// NASA solar-plasma core -> mid -> outer neon colors
    var coreColor: Color {
        switch self {
        case .kicks:      return Color(red: 1.00, green: 0.94, blue: 0.78)
        case .snares:     return Color(red: 1.00, green: 0.97, blue: 0.80)
        case .hiHats:     return Color(red: 0.88, green: 0.99, blue: 1.00)
        case .percussion: return Color(red: 1.00, green: 0.86, blue: 0.98)
        case .fxOthers:   return Color(red: 0.84, green: 1.00, blue: 0.94)
        }
    }

    var midColor: Color {
        switch self {
        case .kicks:      return Color(red: 1.00, green: 0.44, blue: 0.16)
        case .snares:     return Color(red: 1.00, green: 0.74, blue: 0.14)
        case .hiHats:     return Color(red: 0.16, green: 0.84, blue: 1.00)
        case .percussion: return Color(red: 0.92, green: 0.30, blue: 0.96)
        case .fxOthers:   return Color(red: 0.18, green: 0.92, blue: 0.72)
        }
    }

    var outerColor: Color {
        switch self {
        case .kicks:      return Color(red: 0.92, green: 0.14, blue: 0.22)
        case .snares:     return Color(red: 0.96, green: 0.40, blue: 0.08)
        case .hiHats:     return Color(red: 0.14, green: 0.42, blue: 0.98)
        case .percussion: return Color(red: 0.56, green: 0.18, blue: 0.98)
        case .fxOthers:   return Color(red: 0.12, green: 0.56, blue: 0.68)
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

    // Acoustic & Constellation Data
    var galaxy: SampleGalaxy
    var normalizedX: Float
    var normalizedY: Float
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
}

// MARK: - Persistent Library Cache Container

struct SampleLibraryIndex: Codable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = SampleLibraryIndex.currentSchemaVersion
    var folders: [LinkedSampleFolder] = []
    var samples: [SampleItem] = []
    var customTagCatalog: [String] = []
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