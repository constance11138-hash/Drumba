import Foundation

enum KitStorageError: LocalizedError {
    case encodeFailed(String)
    case kitNotFound(String)

    var errorDescription: String? {
        switch self {
        case .encodeFailed(let name):
            return "Failed to encode kit '\(name)'."
        case .kitNotFound(let name):
            return "Kit '\(name)' not found."
        }
    }
}

// MARK: - Native Drum Kit Custom Tag Catalog (Stored Atomically Alongside Saved Kits)

struct KitTagCatalog: Codable, Sendable {
    var catalogTags: [String] = []
    var tagsByKitName: [String: [String]] = [:]
}

// MARK: - Lightweight Saved Drum Kit Summary (Static Intermingled 3D Milky Way Coordinates)

struct SavedKitSummary: Identifiable, Hashable, Sendable {
    var id: String { name }

    let name: String
    let savedAt: Date
    let activeChannelCount: Int
    let channelNames: [String]
    let channelHasAudio: [Bool]
    var userTags: [String]

    /// Static deterministic 3D coordinates spread across the entire space canvas (no sections, no Sun)
    let posX: Float
    let posY: Float
    let posZ: Float
    let tiltAngle: Float
    let colorIndex: Int

    static func deterministicCoords(for kitName: String) -> (x: Float, y: Float, z: Float, tilt: Float, colorIdx: Int) {
        var h1: UInt64 = 14695981039346656037
        for byte in kitName.lowercased().utf8 {
            h1 ^= UInt64(byte)
            h1 &*= 1099511628211
        }
        let h2 = h1 &* 6364136223846793005 &+ 1442695040888963407
        let h3 = h2 &* 2862933555777941757 &+ 3037000493

        let uX = Float(h1 & 0xFFFF) / 65535.0
        let uY = Float((h1 >> 16) & 0xFFFF) / 65535.0
        let uZ = Float(h2 & 0xFFFF) / 65535.0
        let uTilt = Float((h2 >> 16) & 0xFFFF) / 65535.0
        let colorIdx = Int(h3 % 6)

        // Full-canvas intermingled scatter across X, Y, Z (keeps kits comfortably framed inside 0° view)
        let x = (uX * 2.0 - 1.0) * 0.96
        let y = (uY * 2.0 - 1.0) * 0.24
        let z = (uZ * 2.0 - 1.0) * 0.68
        let tilt = (uTilt * 2.0 - 1.0) * 0.42
        return (x, y, z, tilt, colorIdx)
    }
}

final class KitStorage {
    let rootURL: URL
    private let ioQueue = DispatchQueue(label: "com.drumba.ioQueue", qos: .utility)

    init(rootURL: URL? = nil) {
        if let rootURL = rootURL {
            self.rootURL = rootURL
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            self.rootURL = docs.appendingPathComponent("DrumbaState", isDirectory: true)
        }
        ensureDirectories()
    }

    var kitsDirectoryURL: URL {
        rootURL.appendingPathComponent("Kits", isDirectory: true)
    }

    var samplesDirectoryURL: URL {
        rootURL.appendingPathComponent("Samples", isDirectory: true)
    }

    var sessionFileURL: URL {
        rootURL.appendingPathComponent("session_state.json")
    }

    var kitTagsFileURL: URL {
        rootURL.appendingPathComponent("kit_tags.json")
    }

    func ensureDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: kitsDirectoryURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: samplesDirectoryURL, withIntermediateDirectories: true)
    }

    func sanitizeFileName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let mapped = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let cleaned = String(mapped).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Kit" : cleaned
    }

    func kitFileURL(for name: String) -> URL {
        kitsDirectoryURL.appendingPathComponent("\(sanitizeFileName(name)).json")
    }

    func sampleFileURL(for relativeFileName: String) -> URL {
        samplesDirectoryURL.appendingPathComponent(relativeFileName)
    }

    func sessionBackupCount() -> Int {
        AtomicRollingStore.existingBackupCount(for: sessionFileURL, depth: 3)
    }

    // MARK: - Data Encoding / Decoding (Shared with Future AUv3 fullState)

    static func encode(_ state: KitState) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try? encoder.encode(state)
    }

    static func decode(_ data: Data) throws -> KitState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(KitState.self, from: data)
    }

    private static func decodeKitWithRollingFallback(from primaryURL: URL, depth: Int = 3) throws -> (state: KitState, recoveredSlot: Int?) {
        var candidates: [(URL, Int?)] = [(primaryURL, nil)]
        for slot in 1...max(1, depth) {
            candidates.append((AtomicRollingStore.backupURL(for: primaryURL, slot: slot), slot))
        }

        var lastError: Error? = nil
        for (url, slot) in candidates {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            do {
                let data = try Data(contentsOf: url)
                let decoded = try Self.decode(data)
                return (decoded, slot)
            } catch {
                lastError = error
            }
        }

        throw lastError ?? KitStorageError.kitNotFound(primaryURL.deletingPathExtension().lastPathComponent)
    }

    // MARK: - Crash-Proof 3-Deep Rolling Session Persistence

    func saveSessionSync(_ state: KitState) {
        let url = sessionFileURL
        let kitsDir = kitsDirectoryURL
        let samplesDir = samplesDirectoryURL

        ioQueue.sync {
            let fm = FileManager.default
            try? fm.createDirectory(at: kitsDir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: samplesDir, withIntermediateDirectories: true)
            guard let data = Self.encode(state) else { return }
            do {
                try AtomicRollingStore.writeAtomicRolling(data: data, to: url, depth: 3)
            } catch {
                DrumbaCrashReporter.shared.recordSentinelEvent(
                    category: "Session Sync Save Error",
                    details: error.localizedDescription
                )
            }
        }
    }

    func saveSessionAsync(_ state: KitState, onError: ((Error) -> Void)? = nil) {
        let url = sessionFileURL
        let kitsDir = kitsDirectoryURL
        let samplesDir = samplesDirectoryURL

        ioQueue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: kitsDir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: samplesDir, withIntermediateDirectories: true)
            guard let data = Self.encode(state) else { return }
            do {
                try AtomicRollingStore.writeAtomicRolling(data: data, to: url, depth: 3)
            } catch {
                DrumbaCrashReporter.shared.recordSentinelEvent(
                    category: "Session Async Save Error",
                    details: error.localizedDescription
                )
                DispatchQueue.main.async {
                    onError?(error)
                }
            }
        }
    }

    func loadSessionIfAvailable() throws -> KitState? {
        let hasPrimaryOrBackup = FileManager.default.fileExists(atPath: sessionFileURL.path)
            || AtomicRollingStore.existingBackupCount(for: sessionFileURL, depth: 3) > 0
        guard hasPrimaryOrBackup else {
            return nil
        }

        let result = try Self.decodeKitWithRollingFallback(from: sessionFileURL, depth: 3)
        if let slot = result.recoveredSlot {
            DrumbaCrashReporter.shared.recordSentinelEvent(
                category: "Session Rolling Recovery",
                details: "Primary session_state.json could not be decoded. Automatically recovered from rolling backup #\(slot)."
            )
        }
        return result.state
    }

    // MARK: - Named Kits (With 3-Deep Rolling Backups & Backup Filename Filtering)

    private static func isRollingBackupFile(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        if name.hasPrefix(".") { return true }
        let stem = url.deletingPathExtension().lastPathComponent
        return stem.hasSuffix("_backup_1") || stem.hasSuffix("_backup_2") || stem.hasSuffix("_backup_3")
    }

    func listSavedKitNames() -> [String] {
        ensureDirectories()
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: kitsDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls
            .filter { $0.pathExtension.lowercased() == "json" && !Self.isRollingBackupFile($0) }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func loadAllSavedKitSummaries(tagCatalog: KitTagCatalog) -> [SavedKitSummary] {
        let names = listSavedKitNames()
        var summaries: [SavedKitSummary] = []
        summaries.reserveCapacity(names.count)

        for name in names {
            guard let state = try? loadKit(named: name) else { continue }
            var chNames = [String](repeating: "CH", count: DrumbaConstants.channelCount)
            var chHasAudio = [Bool](repeating: false, count: DrumbaConstants.channelCount)
            var activeCount = 0

            for ch in state.channels {
                guard ch.id >= 0, ch.id < DrumbaConstants.channelCount else { continue }
                chNames[ch.id] = ch.name
                let mainSlot = ch.auditionSlots.first
                let hasAny = mainSlot?.layers.contains(where: {
                    $0.isEnabled && ($0.relativeSampleFile != nil || $0.syntheticStarterIndex != nil || $0.isSyntheticStarter)
                }) ?? false
                chHasAudio[ch.id] = hasAny
                if hasAny { activeCount += 1 }
            }

            let coords = SavedKitSummary.deterministicCoords(for: name)
            let tags = tagCatalog.tagsByKitName[name] ?? []
            summaries.append(SavedKitSummary(
                name: name,
                savedAt: state.savedAt,
                activeChannelCount: activeCount,
                channelNames: chNames,
                channelHasAudio: chHasAudio,
                userTags: tags,
                posX: coords.x,
                posY: coords.y,
                posZ: coords.z,
                tiltAngle: coords.tilt,
                colorIndex: coords.colorIdx
            ))
        }

        return summaries
    }

    func saveKit(_ state: KitState, named rawName: String, completion: @escaping (Result<String, Error>) -> Void) {
        let cleanName = sanitizeFileName(rawName)
        var namedState = state
        namedState.kitName = cleanName

        let targetURL = kitFileURL(for: cleanName)
        let sessionURL = sessionFileURL
        let kitsDir = kitsDirectoryURL
        let samplesDir = samplesDirectoryURL

        ioQueue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: kitsDir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: samplesDir, withIntermediateDirectories: true)

            guard let data = Self.encode(namedState) else {
                DispatchQueue.main.async {
                    completion(.failure(KitStorageError.encodeFailed(cleanName)))
                }
                return
            }

            do {
                try AtomicRollingStore.writeAtomicRolling(data: data, to: targetURL, depth: 3)
                try? AtomicRollingStore.writeAtomicRolling(data: data, to: sessionURL, depth: 3)
                DispatchQueue.main.async {
                    completion(.success(cleanName))
                }
            } catch {
                DrumbaCrashReporter.shared.recordSentinelEvent(
                    category: "Kit Save Error",
                    details: "Failed saving '\(cleanName)': \(error.localizedDescription)"
                )
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func loadKit(named name: String) throws -> KitState {
        let url = kitFileURL(for: name)
        let hasPrimaryOrBackup = FileManager.default.fileExists(atPath: url.path)
            || AtomicRollingStore.existingBackupCount(for: url, depth: 3) > 0
        guard hasPrimaryOrBackup else {
            throw KitStorageError.kitNotFound(name)
        }

        let result = try Self.decodeKitWithRollingFallback(from: url, depth: 3)
        if let slot = result.recoveredSlot {
            DrumbaCrashReporter.shared.recordSentinelEvent(
                category: "Kit Rolling Recovery",
                details: "Kit '\(name)' was recovered automatically from rolling backup #\(slot)."
            )
        }
        return result.state
    }

    func deleteKit(named name: String) throws {
        let url = kitFileURL(for: name)
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
        for slot in 1...3 {
            let bURL = AtomicRollingStore.backupURL(for: url, slot: slot)
            if fm.fileExists(atPath: bURL.path) {
                try? fm.removeItem(at: bURL)
            }
        }
    }

    // MARK: - Native Drum Kit Custom Tags Persistence

    func loadKitTagCatalog() -> KitTagCatalog {
        if let loaded = AtomicRollingStore.readWithFallback(KitTagCatalog.self, from: kitTagsFileURL, depth: 3) {
            return loaded.value
        }
        return KitTagCatalog()
    }

    func saveKitTagCatalog(_ catalog: KitTagCatalog) {
        let url = kitTagsFileURL
        ioQueue.async {
            guard let data = try? JSONEncoder().encode(catalog) else { return }
            try? AtomicRollingStore.writeAtomicRolling(data: data, to: url, depth: 3)
        }
    }

    // MARK: - Sandbox Sample Copy

    func copySampleToSandbox(from url: URL) throws -> URL {
        ensureDirectories()
        let baseName = sanitizeFileName(url.deletingPathExtension().lastPathComponent)
        let ext = url.pathExtension.isEmpty ? "wav" : url.pathExtension
        let shortId = String(UUID().uuidString.prefix(8))
        let destName = "\(shortId)_\(baseName).\(ext)"
        let destURL = samplesDirectoryURL.appendingPathComponent(destName)

        let fm = FileManager.default
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: url, to: destURL)
        return destURL
    }
}