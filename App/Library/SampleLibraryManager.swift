import Foundation
import SwiftUI
import MetricKit

// MARK: - Reusable 3-Deep Atomic Rolling Backup Store (Library + Kit Sessions)

enum AtomicRollingStore {
    static func backupURL(for primaryURL: URL, slot: Int) -> URL {
        let dir = primaryURL.deletingLastPathComponent()
        let stem = primaryURL.deletingPathExtension().lastPathComponent
        let ext = primaryURL.pathExtension
        let name = ext.isEmpty ? "\(stem)_backup_\(slot)" : "\(stem)_backup_\(slot).\(ext)"
        return dir.appendingPathComponent(name)
    }

    static func writeAtomicRolling(data: Data, to primaryURL: URL, depth: Int = 3) throws {
        let fm = FileManager.default
        let dir = primaryURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // Rotate existing backups from oldest down to slot 1
        if depth >= 1 {
            for slot in stride(from: depth, through: 2, by: -1) {
                let newer = backupURL(for: primaryURL, slot: slot - 1)
                let older = backupURL(for: primaryURL, slot: slot)
                if fm.fileExists(atPath: newer.path) {
                    try? fm.removeItem(at: older)
                    try? fm.moveItem(at: newer, to: older)
                }
            }
            if fm.fileExists(atPath: primaryURL.path) {
                let slot1 = backupURL(for: primaryURL, slot: 1)
                try? fm.removeItem(at: slot1)
                try? fm.copyItem(at: primaryURL, to: slot1)
            }
        }

        // Write to unique temp file first, then swap atomically
        let tempURL = dir.appendingPathComponent(".\(primaryURL.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try data.write(to: tempURL, options: .atomic)
            if fm.fileExists(atPath: primaryURL.path) {
                _ = try fm.replaceItemAt(primaryURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: primaryURL)
            }
        } catch {
            try? fm.removeItem(at: tempURL)
            throw error
        }
    }

    static func readWithFallback<T: Decodable>(
        _ type: T.Type,
        from primaryURL: URL,
        depth: Int = 3
    ) -> (value: T, recoveredFromBackupSlot: Int?)? {
        var candidates: [(URL, Int?)] = [(primaryURL, nil)]
        for slot in 1...max(1, depth) {
            candidates.append((backupURL(for: primaryURL, slot: slot), slot))
        }
        let decoder = JSONDecoder()
        for (url, slot) in candidates {
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? decoder.decode(type, from: data) else {
                continue
            }
            return (decoded, slot)
        }
        return nil
    }

    static func existingBackupCount(for primaryURL: URL, depth: Int = 3) -> Int {
        let fm = FileManager.default
        return (1...max(1, depth)).filter { fm.fileExists(atPath: backupURL(for: primaryURL, slot: $0).path) }.count
    }
}

// MARK: - Local MetricKit + Crash Sentinel Diagnostic Logger (Zero Telemetry, Offline)

final class DrumbaCrashReporter: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = DrumbaCrashReporter()

    private var isStarted = false
    private let lock = NSLock()

    var crashLogsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Drumba/CrashLogs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !isStarted else { return }
        isStarted = true
        MXMetricManager.shared.add(self)
    }

    func recordSentinelEvent(category: String, details: String) {
        let now = Date()
        let formatter = ISO8601DateFormatter()
        let stamp = formatter.string(from: now)
        let safeStamp = stamp.replacingOccurrences(of: ":", with: "-")
        let report = """
        DRUMBA CRASH SENTINEL REPORT
        Timestamp: \(stamp)
        Category: \(category)
        Thermal State: \(thermalLabel(ProcessInfo.processInfo.thermalState))
        Physical Memory: \(String(format: "%.1f GB", Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0))
        Details: \(details)
        """
        let url = crashLogsDirectory.appendingPathComponent("sentinel_\(safeStamp).txt")
        try? report.write(to: url, atomically: true, encoding: .utf8)
        pruneOldLogs(maxCount: 20)
    }

    @objc func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let formatter = ISO8601DateFormatter()
        for (idx, payload) in payloads.enumerated() {
            let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let url = crashLogsDirectory.appendingPathComponent("os_crash_\(stamp)_\(idx).json")
            let data = payload.jsonRepresentation()
            try? data.write(to: url, options: .atomic)
        }
        pruneOldLogs(maxCount: 20)
    }

    func listCrashLogs() -> [URL] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: crashLogsDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return urls.sorted { a, b in
            let dA = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let dB = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return dA > dB
        }
    }

    func readLog(at url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? "Unable to read log file."
    }

    func clearLogs() {
        let fm = FileManager.default
        for url in listCrashLogs() {
            try? fm.removeItem(at: url)
        }
    }

    private func pruneOldLogs(maxCount: Int) {
        let logs = listCrashLogs()
        guard logs.count > maxCount else { return }
        for old in logs.dropFirst(maxCount) {
            try? FileManager.default.removeItem(at: old)
        }
    }

    private func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal:  return "Nominal"
        case .fair:     return "Fair"
        case .serious:  return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}

// MARK: - iPadOS Linked-Folder + Built-In Internal Samples Library Manager

@MainActor
final class SampleLibraryManager: ObservableObject {
    static let internalSamplesFolderID = UUID(uuidString: "00000000-0000-4000-8000-D20BA0000001")!
    static let internalSamplesDisplayName = "Internal Samples"

    static var internalSamplesDirectoryURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("DrumbaState/InternalSamples", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func isInternalFolder(_ id: UUID) -> Bool {
        id == internalSamplesFolderID
    }

    static func sanitizedOneShotFileName(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutExt = trimmed.lowercased().hasSuffix(".wav")
            ? String(trimmed.dropLast(4))
            : trimmed
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let mapped = withoutExt.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let cleaned = String(mapped).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "OneShot" : cleaned
    }

    static func uniqueInternalOneShotURL(for rawName: String) -> URL {
        let dir = internalSamplesDirectoryURL
        let base = sanitizedOneShotFileName(rawName)
        let fm = FileManager.default
        var candidate = dir.appendingPathComponent("\(base).wav")
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base)_\(suffix).wav")
            suffix += 1
        }
        return candidate
    }

    @Published private(set) var linkedFolders: [LinkedSampleFolder] = []
    @Published private(set) var samples: [SampleItem] = []
    @Published private(set) var customTagCatalog: [String] = []
    @Published private(set) var libraryRevision: Int = 0
    @Published var useFilenameHints: Bool = true

    @Published private(set) var isScanning: Bool = false
    @Published private(set) var scanProgress: Double = 0.0
    @Published private(set) var scanStatusText: String = ""
    @Published var lastLibraryError: String? = nil
    @Published private(set) var lastSavedAt: Date? = nil
    @Published private(set) var rollingBackupCount: Int = 0

    private let analyzer = OneShotAnalyzer()
    private var scanTask: Task<Void, Never>? = nil
    private var needsSchemaMigrationScan: Bool = false
    private var activeScopedFolders: [UUID: URL] = [:]

    init() {
        DrumbaCrashReporter.shared.start()
        checkCrashSentinelAndLoad()
        syncInternalSamplesFolderIfPopulated()
    }

    private var libraryDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Drumba/Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var indexFileURL: URL {
        libraryDirectoryURL.appendingPathComponent("library_index.json")
    }

    // MARK: - Crash Sentinel & 3-Deep Rolling Save State

    private func checkCrashSentinelAndLoad() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "drumba.crash_sentinel.scanning_active") {
            defaults.set(false, forKey: "drumba.crash_sentinel.scanning_active")
            lastLibraryError = "Failsafe: Recovered from an interrupted folder scan."
            DrumbaCrashReporter.shared.recordSentinelEvent(
                category: "Folder Scan Interrupted",
                details: "Drumba detected an unclean exit during background folder analysis and restored the last intact library snapshot."
            )
        }

        rollingBackupCount = AtomicRollingStore.existingBackupCount(for: indexFileURL, depth: 3)

        guard let loaded = AtomicRollingStore.readWithFallback(SampleLibraryIndex.self, from: indexFileURL, depth: 3) else {
            return
        }

        if let slot = loaded.recoveredFromBackupSlot {
            lastLibraryError = "Recovered library from rolling backup #\(slot)."
            DrumbaCrashReporter.shared.recordSentinelEvent(
                category: "Library Index Recovery",
                details: "Primary library_index.json could not be decoded. Automatically restored from rolling backup #\(slot)."
            )
        }

        let decoded = loaded.value
        linkedFolders = decoded.folders
        customTagCatalog = decoded.customTagCatalog
        useFilenameHints = decoded.useFilenameHints
        samples = decoded.samples
        libraryRevision &+= 1

        if decoded.schemaVersion < SampleLibraryIndex.currentSchemaVersion {
            needsSchemaMigrationScan = !decoded.folders.isEmpty
        }
    }

    func saveIndexAtomic() {
        let snapshot = SampleLibraryIndex(
            schemaVersion: SampleLibraryIndex.currentSchemaVersion,
            folders: linkedFolders,
            samples: samples,
            customTagCatalog: customTagCatalog,
            useFilenameHints: useFilenameHints
        )
        let mainURL = indexFileURL

        Task.detached(priority: .utility) { [weak self] in
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            do {
                try AtomicRollingStore.writeAtomicRolling(data: data, to: mainURL, depth: 3)
                let count = AtomicRollingStore.existingBackupCount(for: mainURL, depth: 3)
                await MainActor.run {
                    self?.lastSavedAt = Date()
                    self?.rollingBackupCount = count
                }
            } catch {
                DrumbaCrashReporter.shared.recordSentinelEvent(
                    category: "Library Save Error",
                    details: error.localizedDescription
                )
            }
        }
    }

    func setUseFilenameHints(_ enabled: Bool) {
        guard useFilenameHints != enabled else { return }
        useFilenameHints = enabled
        saveIndexAtomic()
        if !linkedFolders.isEmpty {
            rescanAllFolders(forceReanalyze: true)
        }
    }

    // MARK: - Built-In Internal Samples Registration & Auto-Indexing

    private func ensureInternalFolderEntry() {
        if linkedFolders.contains(where: { Self.isInternalFolder($0.id) }) {
            return
        }
        let internalFolder = LinkedSampleFolder(
            id: Self.internalSamplesFolderID,
            displayName: Self.internalSamplesDisplayName,
            bookmarkData: Data()
        )
        linkedFolders.insert(internalFolder, at: 0)
    }

    private func syncInternalSamplesFolderIfPopulated() {
        let dir = Self.internalSamplesDirectoryURL
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let audioFiles = urls.filter { OneShotAnalyzer.supportedExtensions.contains($0.pathExtension.lowercased()) }
        guard !audioFiles.isEmpty else { return }

        ensureInternalFolderEntry()
        let indexedInternalCount = samples.filter { Self.isInternalFolder($0.folderID) }.count
        if indexedInternalCount != audioFiles.count {
            rescanFolder(id: Self.internalSamplesFolderID, forceReanalyze: false)
        }
    }

    /// Indexes a freshly rendered one-shot inside `DrumbaState/InternalSamples/` with shared Default Acoustic Tags + Custom User Tags
    @discardableResult
    func registerInternalOneShot(
        at fileURL: URL,
        autoTags selectedAutoTags: [AcousticTag] = [],
        userTags: [String]
    ) -> SampleItem? {
        ensureInternalFolderEntry()

        var resolvedTags: [String] = []
        for raw in userTags {
            if let clean = createCustomTag(raw), !resolvedTags.contains(clean) {
                resolvedTags.append(clean)
            }
        }

        let explicitRoleTags = selectedAutoTags.filter { $0.category == .type }
        let explicitGalaxy = explicitRoleTags.compactMap(\.preferredGalaxy).first

        let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(vals?.fileSize ?? 0)
        let modDate = vals?.contentModificationDate ?? Date()

        let rootPath = Self.internalSamplesDirectoryURL.standardizedFileURL.path
        let fullPath = fileURL.standardizedFileURL.path
        let relPath = fullPath.hasPrefix(rootPath + "/")
            ? String(fullPath.dropFirst(rootPath.count + 1))
            : fileURL.lastPathComponent

        guard var analyzed = analyzer.analyze(
            fileURL: fileURL,
            folderID: Self.internalSamplesFolderID,
            relativePath: relPath,
            fileSize: size,
            modifiedAt: modDate,
            inheritedUserTags: resolvedTags,
            manualGalaxyOverride: explicitGalaxy,
            useFilenameHints: useFilenameHints
        ) else {
            lastLibraryError = "Saved WAV, but analysis failed for \(fileURL.lastPathComponent)."
            return nil
        }

        if !selectedAutoTags.isEmpty {
            analyzed.autoTags = Self.mergeExplicitAutoTags(selectedAutoTags, onto: analyzed.autoTags)
        }
        if let explicitGalaxy {
            analyzed.galaxy = explicitGalaxy
            analyzed.manualGalaxyOverride = explicitGalaxy
        }

        samples.removeAll { Self.isInternalFolder($0.folderID) && $0.relativePath == relPath }
        samples.append(analyzed)
        samples.sort { $0.fileName.localizedCaseInsensitiveCompare($1.fileName) == .orderedAscending }

        if let fIdx = linkedFolders.firstIndex(where: { Self.isInternalFolder($0.id) }) {
            linkedFolders[fIdx].sampleCount = samples.filter { Self.isInternalFolder($0.folderID) }.count
            linkedFolders[fIdx].lastScannedAt = Date()
        }

        libraryRevision &+= 1
        lastLibraryError = nil
        scanStatusText = "Saved \"\(analyzed.displayTitle)\""
        saveIndexAtomic()
        return analyzed
    }

    private static func mergeExplicitAutoTags(_ chosen: [AcousticTag], onto detected: [AcousticTag]) -> [AcousticTag] {
        var result = detected
        let chosenSet = Set(chosen)

        let chosenTypes = chosen.filter { $0.category == .type }
        if !chosenTypes.isEmpty {
            result.removeAll { $0.category == .type }
            for tag in chosenTypes.reversed() {
                if !result.contains(tag) {
                    result.insert(tag, at: 0)
                }
            }
        }

        let opposingPairs: [(AcousticTag, AcousticTag)] = [
            (.dry, .reverb),
            (.short, .long),
            (.hiFi, .loFi),
            (.mono, .stereo)
        ]
        for (a, b) in opposingPairs {
            if chosenSet.contains(a) && !chosenSet.contains(b) {
                result.removeAll { $0 == b }
            } else if chosenSet.contains(b) && !chosenSet.contains(a) {
                result.removeAll { $0 == a }
            }
        }

        for tag in chosen where tag.category != .type {
            if !result.contains(tag) {
                result.append(tag)
            }
        }
        return result
    }

    // MARK: - Manual Move to Galaxy (Locked Across Rescans)

    @discardableResult
    func moveSample(id: UUID, to targetGalaxy: SampleGalaxy) -> SampleItem? {
        guard let idx = samples.firstIndex(where: { $0.id == id }) else { return nil }
        samples[idx].galaxy = targetGalaxy
        samples[idx].manualGalaxyOverride = targetGalaxy

        var updatedTags = samples[idx].autoTags.filter { $0.category != .type }
        updatedTags.insert(targetGalaxy.defaultRoleTag, at: 0)
        samples[idx].autoTags = updatedTags

        libraryRevision &+= 1
        scanStatusText = "Moved to \(targetGalaxy.shortPickerLabel)"
        saveIndexAtomic()
        return samples[idx]
    }

    // MARK: - Linked Folders

    func linkFolder(at url: URL) {
        lastLibraryError = nil
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        do {
            let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            let displayName = url.lastPathComponent.isEmpty ? "Sample Folder" : url.lastPathComponent

            if let existingIdx = linkedFolders.firstIndex(where: { !Self.isInternalFolder($0.id) && $0.displayName == displayName }) {
                linkedFolders[existingIdx].bookmarkData = bookmark
                saveIndexAtomic()
                rescanFolder(id: linkedFolders[existingIdx].id, forceReanalyze: true)
                return
            }

            let folder = LinkedSampleFolder(displayName: displayName, bookmarkData: bookmark)
            linkedFolders.append(folder)
            saveIndexAtomic()
            rescanFolder(id: folder.id, forceReanalyze: true)
        } catch {
            lastLibraryError = "Could not link folder: \(error.localizedDescription)"
        }
    }

    func unlinkFolder(id: UUID) {
        guard !Self.isInternalFolder(id) else { return }
        if let active = activeScopedFolders.removeValue(forKey: id) {
            active.stopAccessingSecurityScopedResource()
        }
        linkedFolders.removeAll { $0.id == id }
        samples.removeAll { $0.folderID == id }
        libraryRevision &+= 1
        saveIndexAtomic()
    }

    func beginBrowserSession() {
        for idx in linkedFolders.indices {
            let folder = linkedFolders[idx]
            if Self.isInternalFolder(folder.id) { continue }
            guard activeScopedFolders[folder.id] == nil else { continue }
            var isStale = false
            if let url = try? URL(resolvingBookmarkData: folder.bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) {
                if url.startAccessingSecurityScopedResource() {
                    activeScopedFolders[folder.id] = url
                    if isStale, let refreshed = try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                        linkedFolders[idx].bookmarkData = refreshed
                        saveIndexAtomic()
                    }
                }
            }
        }

        if needsSchemaMigrationScan && !isScanning {
            needsSchemaMigrationScan = false
            rescanAllFolders(forceReanalyze: true)
        }
    }

    func endBrowserSession() {
        for (_, url) in activeScopedFolders {
            url.stopAccessingSecurityScopedResource()
        }
        activeScopedFolders.removeAll()
    }

    func resolveFileURL(for item: SampleItem) -> URL? {
        if Self.isInternalFolder(item.folderID) {
            let fileURL = Self.internalSamplesDirectoryURL.appendingPathComponent(item.relativePath)
            return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
        }

        if let root = activeScopedFolders[item.folderID] {
            let fileURL = root.appendingPathComponent(item.relativePath)
            return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
        }
        guard let folder = linkedFolders.first(where: { $0.id == item.folderID }) else { return nil }
        var isStale = false
        guard let root = try? URL(resolvingBookmarkData: folder.bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) else { return nil }
        if root.startAccessingSecurityScopedResource() {
            activeScopedFolders[folder.id] = root
            let fileURL = root.appendingPathComponent(item.relativePath)
            return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
        }
        return nil
    }

    // MARK: - Scanning

    func rescanAllFolders(forceReanalyze: Bool = false) {
        let ids = linkedFolders.map(\.id)
        guard !ids.isEmpty else { return }
        runScan(forFolderIDs: ids, forceReanalyze: forceReanalyze)
    }

    func rescanFolder(id: UUID, forceReanalyze: Bool = false) {
        runScan(forFolderIDs: [id], forceReanalyze: forceReanalyze)
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
        scanStatusText = ""
        UserDefaults.standard.set(false, forKey: "drumba.crash_sentinel.scanning_active")
    }

    private func runScan(forFolderIDs targetIDs: [UUID], forceReanalyze: Bool) {
        scanTask?.cancel()

        let foldersToScan = linkedFolders.filter { targetIDs.contains($0.id) }
        guard !foldersToScan.isEmpty else { return }

        var existingByKey: [String: SampleItem] = [:]
        for item in samples where targetIDs.contains(item.folderID) {
            existingByKey["\(item.folderID.uuidString)|\(item.relativePath)"] = item
        }

        isScanning = true
        scanProgress = 0.0
        scanStatusText = "Scanning folders..."
        lastLibraryError = nil
        UserDefaults.standard.set(true, forKey: "drumba.crash_sentinel.scanning_active")

        let localAnalyzer = self.analyzer
        let useHints = self.useFilenameHints
        let internalID = Self.internalSamplesFolderID
        let internalRoot = Self.internalSamplesDirectoryURL

        scanTask = Task.detached(priority: .utility) { [weak self] in
            var newSamplesByFolder: [UUID: [SampleItem]] = [:]
            var discoveredFiles: [(folder: LinkedSampleFolder, rootURL: URL, fileURL: URL, relPath: String, size: Int64, modDate: Date)] = []
            var openedRoots: [URL] = []

            defer {
                for root in openedRoots { root.stopAccessingSecurityScopedResource() }
            }

            let fm = FileManager.default
            let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]

            for folder in foldersToScan {
                if Task.isCancelled { return }
                let rootURL: URL
                if folder.id == internalID {
                    rootURL = internalRoot
                } else {
                    var isStale = false
                    guard let resolved = try? URL(resolvingBookmarkData: folder.bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) else { continue }
                    guard resolved.startAccessingSecurityScopedResource() else { continue }
                    openedRoots.append(resolved)
                    rootURL = resolved
                }

                newSamplesByFolder[folder.id] = []

                let standardizedRoot = rootURL.standardizedFileURL.path
                guard let enumerator = fm.enumerator(at: rootURL, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }

                for case let fileURL as URL in enumerator {
                    if Task.isCancelled { return }
                    let ext = fileURL.pathExtension.lowercased()
                    guard OneShotAnalyzer.supportedExtensions.contains(ext) else { continue }

                    guard let vals = try? fileURL.resourceValues(forKeys: Set(keys)), vals.isRegularFile == true else { continue }

                    let fullPath = fileURL.standardizedFileURL.path
                    let relPath = fullPath.hasPrefix(standardizedRoot + "/") ? String(fullPath.dropFirst(standardizedRoot.count + 1)) : fileURL.lastPathComponent
                    let size = Int64(vals.fileSize ?? 0)
                    let modDate = vals.contentModificationDate ?? Date.distantPast
                    discoveredFiles.append((folder, rootURL, fileURL, relPath, size, modDate))
                }
            }

            let total = discoveredFiles.count
            await MainActor.run { [weak self] in
                self?.scanStatusText = total == 0 ? "No audio files found" : "Analyzing 0 / \(total)..."
            }

            for (index, entry) in discoveredFiles.enumerated() {
                if Task.isCancelled { return }

                let cacheKey = "\(entry.folder.id.uuidString)|\(entry.relPath)"
                let existing = existingByKey[cacheKey]
                if !forceReanalyze,
                   let cached = existing,
                   cached.fileSize == entry.size,
                   abs(cached.modifiedAt.timeIntervalSince(entry.modDate)) < 1.0 {
                    newSamplesByFolder[entry.folder.id, default: []].append(cached)
                } else if let analyzed = localAnalyzer.analyze(
                    fileURL: entry.fileURL,
                    folderID: entry.folder.id,
                    relativePath: entry.relPath,
                    fileSize: entry.size,
                    modifiedAt: entry.modDate,
                    inheritedUserTags: existing?.userTags ?? entry.folder.defaultUserTags,
                    manualGalaxyOverride: existing?.manualGalaxyOverride,
                    useFilenameHints: useHints
                ) {
                    newSamplesByFolder[entry.folder.id, default: []].append(analyzed)
                }

                if index % 16 == 0 || index == total - 1 {
                    let progress = Double(index + 1) / Double(max(1, total))
                    let done = index + 1
                    await MainActor.run { [weak self] in
                        self?.scanProgress = progress
                        self?.scanStatusText = "Analyzing \(done) / \(total)..."
                    }
                }
            }

            let finalByFolder = newSamplesByFolder
            await MainActor.run { [weak self] in
                guard let self else { return }
                let scannedIDs = Set(finalByFolder.keys)
                var merged = self.samples.filter { !scannedIDs.contains($0.folderID) }
                for (folderID, items) in finalByFolder {
                    merged.append(contentsOf: items)
                    if let idx = self.linkedFolders.firstIndex(where: { $0.id == folderID }) {
                        self.linkedFolders[idx].sampleCount = items.count
                        self.linkedFolders[idx].lastScannedAt = Date()
                    }
                }
                self.samples = merged.sorted { $0.fileName.localizedCaseInsensitiveCompare($1.fileName) == .orderedAscending }
                self.libraryRevision &+= 1
                self.isScanning = false
                self.scanProgress = 1.0
                self.scanStatusText = "\(self.samples.count) one-shots"
                UserDefaults.standard.set(false, forKey: "drumba.crash_sentinel.scanning_active")
                self.saveIndexAtomic()
            }
        }
    }

    // MARK: - Filtering

    func filteredSamples(
        selectedAutoTags: Set<AcousticTag>,
        selectedUserTags: Set<String>,
        traditionalWild: TraditionalWildMode,
        folderID: UUID? = nil,
        searchText: String = ""
    ) -> [SampleItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return samples.filter { item in
            if let fID = folderID, item.folderID != fID { return false }
            if !traditionalWild.matches(score: item.traditionalWildScore) { return false }

            if !selectedAutoTags.isEmpty && !selectedAutoTags.isSubset(of: Set(item.autoTags)) { return false }
            if !selectedUserTags.isEmpty && !selectedUserTags.isSubset(of: Set(item.userTags)) { return false }

            if !query.isEmpty {
                let mName = item.fileName.lowercased().contains(query)
                let mSub = item.subfolderPath.lowercased().contains(query)
                let mTag = item.allTagLabels.contains { $0.lowercased().contains(query) }
                if !mName && !mSub && !mTag { return false }
            }
            return true
        }
    }

    // MARK: - Custom User Tag Manager (Create, Rename, Delete, Per-Sample & Bulk Folder Tagging)

    @discardableResult
    func createCustomTag(_ rawName: String) -> String? {
        let clean = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if let existing = customTagCatalog.first(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            return existing
        }
        customTagCatalog.append(clean)
        customTagCatalog.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        saveIndexAtomic()
        return clean
    }

    func renameCustomTag(_ oldName: String, to rawNewName: String) {
        let clean = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != oldName else { return }
        let targetName = customTagCatalog.first(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) ?? clean

        customTagCatalog.removeAll { $0 == oldName }
        if !customTagCatalog.contains(targetName) {
            customTagCatalog.append(targetName)
            customTagCatalog.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }

        for i in samples.indices {
            if samples[i].userTags.contains(oldName) {
                samples[i].userTags.removeAll { $0 == oldName }
                if !samples[i].userTags.contains(targetName) {
                    samples[i].userTags.append(targetName)
                }
            }
        }
        for i in linkedFolders.indices {
            if linkedFolders[i].defaultUserTags.contains(oldName) {
                linkedFolders[i].defaultUserTags.removeAll { $0 == oldName }
                if !linkedFolders[i].defaultUserTags.contains(targetName) {
                    linkedFolders[i].defaultUserTags.append(targetName)
                }
            }
        }
        libraryRevision &+= 1
        scanStatusText = "Renamed tag to \"\(targetName)\""
        saveIndexAtomic()
    }

    func deleteCustomTag(_ tag: String) {
        customTagCatalog.removeAll { $0 == tag }
        for i in samples.indices { samples[i].userTags.removeAll { $0 == tag } }
        for i in linkedFolders.indices { linkedFolders[i].defaultUserTags.removeAll { $0 == tag } }
        libraryRevision &+= 1
        scanStatusText = "Deleted tag \"\(tag)\""
        saveIndexAtomic()
    }

    func toggleUserTag(_ tag: String, onSampleID sampleID: UUID) {
        guard let idx = samples.firstIndex(where: { $0.id == sampleID }) else { return }
        if let existing = samples[idx].userTags.firstIndex(of: tag) {
            samples[idx].userTags.remove(at: existing)
        } else {
            let resolved = createCustomTag(tag) ?? tag
            if !samples[idx].userTags.contains(resolved) {
                samples[idx].userTags.append(resolved)
            }
        }
        libraryRevision &+= 1
        saveIndexAtomic()
    }

    func sampleCount(forUserTag tag: String) -> Int {
        samples.reduce(into: 0) { count, item in
            if item.userTags.contains(tag) { count += 1 }
        }
    }

    func applyUserTag(_ rawTag: String, toFolderID folderID: UUID, subpath: String = "") {
        guard let clean = createCustomTag(rawTag) else { return }

        if subpath.isEmpty,
           let fIdx = linkedFolders.firstIndex(where: { $0.id == folderID }),
           !linkedFolders[fIdx].defaultUserTags.contains(clean) {
            linkedFolders[fIdx].defaultUserTags.append(clean)
        }

        var updatedCount = 0
        for i in samples.indices where samples[i].folderID == folderID {
            let matchesPath = subpath.isEmpty
                || samples[i].subfolderPath == subpath
                || samples[i].subfolderPath.hasPrefix(subpath + "/")
            if matchesPath && !samples[i].userTags.contains(clean) {
                samples[i].userTags.append(clean)
                updatedCount += 1
            }
        }
        libraryRevision &+= 1
        scanStatusText = "Tagged \(updatedCount) files with \"\(clean)\""
        saveIndexAtomic()
    }

    func removeUserTag(_ tag: String, fromFolderID folderID: UUID, subpath: String = "") {
        if subpath.isEmpty,
           let fIdx = linkedFolders.firstIndex(where: { $0.id == folderID }) {
            linkedFolders[fIdx].defaultUserTags.removeAll { $0 == tag }
        }

        var removedCount = 0
        for i in samples.indices where samples[i].folderID == folderID {
            let matchesPath = subpath.isEmpty
                || samples[i].subfolderPath == subpath
                || samples[i].subfolderPath.hasPrefix(subpath + "/")
            if matchesPath && samples[i].userTags.contains(tag) {
                samples[i].userTags.removeAll { $0 == tag }
                removedCount += 1
            }
        }
        libraryRevision &+= 1
        scanStatusText = "Removed \"\(tag)\" from \(removedCount) files"
        saveIndexAtomic()
    }
}