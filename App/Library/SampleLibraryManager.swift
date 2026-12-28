import Foundation
import SwiftUI

// MARK: - iPadOS Linked-Folder Sample Library Manager + Atomic Rolling Safe State + Manual Galaxy Moves

@MainActor
final class SampleLibraryManager: ObservableObject {
    @Published private(set) var linkedFolders: [LinkedSampleFolder] = []
    @Published private(set) var samples: [SampleItem] = []
    @Published private(set) var customTagCatalog: [String] = []
    @Published private(set) var libraryRevision: Int = 0
    @Published var useFilenameHints: Bool = true

    @Published private(set) var isScanning: Bool = false
    @Published private(set) var scanProgress: Double = 0.0
    @Published private(set) var scanStatusText: String = ""
    @Published var lastLibraryError: String? = nil

    private let analyzer = OneShotAnalyzer()
    private var scanTask: Task<Void, Never>? = nil
    private var needsSchemaMigrationScan: Bool = false
    private var activeScopedFolders: [UUID: URL] = [:]

    init() {
        checkCrashSentinelAndLoad()
    }

    private var libraryDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Drumba/Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var indexFileURL: URL {
        libraryDirectoryURL.appendingPathComponent("library_index.json")
    }

    private func backupFileURL(index: Int) -> URL {
        libraryDirectoryURL.appendingPathComponent("library_index_backup_\(index).json")
    }

    // MARK: - Crash Sentinel & 3-Deep Rolling Save State

    private func checkCrashSentinelAndLoad() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "drumba.crash_sentinel.scanning_active") {
            defaults.set(false, forKey: "drumba.crash_sentinel.scanning_active")
            lastLibraryError = "Failsafe triggered: Recovered from an interrupted scan."
        }

        let urls = [indexFileURL, backupFileURL(index: 1), backupFileURL(index: 2), backupFileURL(index: 3)]
        var loadedData: Data? = nil
        for url in urls {
            if let data = try? Data(contentsOf: url) {
                loadedData = data
                break
            }
        }

        guard let data = loadedData,
              let decoded = try? JSONDecoder().decode(SampleLibraryIndex.self, from: data) else {
            return
        }

        linkedFolders = decoded.folders
        customTagCatalog = decoded.customTagCatalog
        useFilenameHints = decoded.useFilenameHints
        // Preserve existing items (user tags + manual galaxy moves) even when schema migration triggers a re-analysis
        samples = decoded.samples
        libraryRevision &+= 1

        if decoded.schemaVersion < SampleLibraryIndex.currentSchemaVersion {
            needsSchemaMigrationScan = !decoded.folders.isEmpty
        }
    }

    private func saveIndexAtomic() {
        let snapshot = SampleLibraryIndex(
            schemaVersion: SampleLibraryIndex.currentSchemaVersion,
            folders: linkedFolders,
            samples: samples,
            customTagCatalog: customTagCatalog,
            useFilenameHints: useFilenameHints
        )
        let mainURL = indexFileURL
        let b1 = backupFileURL(index: 1)
        let b2 = backupFileURL(index: 2)
        let b3 = backupFileURL(index: 3)

        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }

            if FileManager.default.fileExists(atPath: b2.path) {
                try? FileManager.default.removeItem(at: b3)
                try? FileManager.default.moveItem(at: b2, to: b3)
            }
            if FileManager.default.fileExists(atPath: b1.path) {
                try? FileManager.default.moveItem(at: b1, to: b2)
            }
            if FileManager.default.fileExists(atPath: mainURL.path) {
                try? FileManager.default.copyItem(at: mainURL, to: b1)
            }

            let tempURL = mainURL.deletingLastPathComponent().appendingPathComponent("temp_index.json")
            do {
                try data.write(to: tempURL, options: .atomic)
                if FileManager.default.fileExists(atPath: mainURL.path) {
                    try FileManager.default.removeItem(at: mainURL)
                }
                try FileManager.default.moveItem(at: tempURL, to: mainURL)
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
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

    // MARK: - Manual Move to Galaxy (Locked Across Rescans)

    @discardableResult
    func moveSample(id: UUID, to targetGalaxy: SampleGalaxy) -> SampleItem? {
        guard let idx = samples.firstIndex(where: { $0.id == id }) else { return nil }
        samples[idx].galaxy = targetGalaxy
        samples[idx].manualGalaxyOverride = targetGalaxy

        // Keep TYPE / ROLE tag aligned with the chosen galaxy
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

            if let existingIdx = linkedFolders.firstIndex(where: { $0.displayName == displayName }) {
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
                var isStale = false
                guard let rootURL = try? URL(resolvingBookmarkData: folder.bookmarkData, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale) else { continue }
                guard rootURL.startAccessingSecurityScopedResource() else { continue }
                openedRoots.append(rootURL)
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

    func createCustomTag(_ rawName: String) {
        let clean = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !customTagCatalog.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            customTagCatalog.append(clean)
            customTagCatalog.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            saveIndexAtomic()
        }
    }

    func deleteCustomTag(_ tag: String) {
        customTagCatalog.removeAll { $0 == tag }
        for i in samples.indices { samples[i].userTags.removeAll { $0 == tag } }
        for i in linkedFolders.indices { linkedFolders[i].defaultUserTags.removeAll { $0 == tag } }
        libraryRevision &+= 1
        saveIndexAtomic()
    }

    func toggleUserTag(_ tag: String, onSampleID sampleID: UUID) {
        guard let idx = samples.firstIndex(where: { $0.id == sampleID }) else { return }
        if let existing = samples[idx].userTags.firstIndex(of: tag) {
            samples[idx].userTags.remove(at: existing)
        } else {
            samples[idx].userTags.append(tag)
            createCustomTag(tag)
        }
        libraryRevision &+= 1
        saveIndexAtomic()
    }

    func applyUserTag(_ tag: String, toFolderID folderID: UUID) {
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        createCustomTag(clean)

        if let fIdx = linkedFolders.firstIndex(where: { $0.id == folderID }),
           !linkedFolders[fIdx].defaultUserTags.contains(clean) {
            linkedFolders[fIdx].defaultUserTags.append(clean)
        }

        for i in samples.indices where samples[i].folderID == folderID {
            if !samples[i].userTags.contains(clean) {
                samples[i].userTags.append(clean)
            }
        }
        libraryRevision &+= 1
        saveIndexAtomic()
    }
}