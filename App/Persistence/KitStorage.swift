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

    // MARK: - Session Persistence

    func saveSessionSync(_ state: KitState) {
        let url = sessionFileURL
        let kitsDir = kitsDirectoryURL
        let samplesDir = samplesDirectoryURL

        ioQueue.sync {
            let fm = FileManager.default
            try? fm.createDirectory(at: kitsDir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: samplesDir, withIntermediateDirectories: true)
            guard let data = Self.encode(state) else { return }
            try? data.write(to: url, options: .atomic)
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
                try data.write(to: url, options: .atomic)
            } catch {
                DispatchQueue.main.async {
                    onError?(error)
                }
            }
        }
    }

    func loadSessionIfAvailable() throws -> KitState? {
        guard FileManager.default.fileExists(atPath: sessionFileURL.path) else {
            return nil
        }
        let data = try Data(contentsOf: sessionFileURL)
        return try Self.decode(data)
    }

    // MARK: - Named Kits

    func listSavedKitNames() -> [String] {
        ensureDirectories()
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: kitsDirectoryURL,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }
        return urls
            .filter { $0.pathExtension.lowercased() == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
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
                try data.write(to: targetURL, options: .atomic)
                try? data.write(to: sessionURL, options: .atomic)
                DispatchQueue.main.async {
                    completion(.success(cleanName))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func loadKit(named name: String) throws -> KitState {
        let url = kitFileURL(for: name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw KitStorageError.kitNotFound(name)
        }
        let data = try Data(contentsOf: url)
        return try Self.decode(data)
    }

    func deleteKit(named name: String) throws {
        let url = kitFileURL(for: name)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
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