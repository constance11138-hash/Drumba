import Foundation
import SwiftUI

// MARK: - iPadOS Linked-Folder Sample Library Manager (Security-Scoped Bookmarks + Persistent Index)

@MainActor
final class SampleLibraryManager: ObservableObject {
    @Published private(set) var linkedFolders: [LinkedSampleFolder] = []
    @Published private(set) var samples: [SampleItem] = []
    @Published private(set) var customTagCatalog: [String] = []

    @Published private(set) var isScanning: Bool = false
    @Published private(set) var scanProgress: Double = 0.0
    @Published private(set) var scanStatusText: String = ""
    @Published var lastLibraryError: String? = nil

    private let analyzer = OneShotAnalyzer()
    private var scanTask: Task<Void, Never>? = nil

    /// Active security-scoped folder URLs kept open while the browser is active
    private var activeScopedFolders: [UUID: URL] = [:]

    var isCoreMLStacked: Bool { analyzer.isCoreMLActive }

    init() {
        loadIndexFromDisk()
    }

    // MARK: - Persistent Index Storage (AUv3 App-Group Migration Ready)

    private var libraryDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Drumba/Library", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var indexFileURL: URL {
        libraryDirectoryURL.appendingPathComponent("library_index.json")
    }

    private func loadIndexFromDisk() {
        guard let data = try? Data(contentsOf: indexFileURL),
              let decoded = try? JSONDecoder().decode(SampleLibraryIndex.self, from: data) else {
            return
        }
        linkedFolders = decoded.folders
        samples = decoded.samples
        customTagCatalog = decoded.customTagCatalog
    }

    private func saveIndexToDisk() {
        let snapshot = SampleLibraryIndex(
            schemaVersion: SampleLibraryIndex.currentSchemaVersion,
            folders: linkedFolders,
            samples: samples,
            customTagCatalog: customTagCatalog
        )
        let destination = indexFileURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: destination, options: .atomic)
            }
        }
    }

    // MARK: - Security-Scoped Folder Linking (Native iPad Files — Zero Duplication)

    func linkFolder(at url: URL) {
        lastLibraryError = nil
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }

        do {
            // iPadOS uses .minimalBookmark (macOS-only .withSecurityScope does not exist on iOS)
            let bookmark = try url.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            let displayName = url.lastPathComponent.isEmpty ? "Sample Folder" : url.lastPathComponent

            // Avoid duplicate folder entry if user re-picks same name & path
            if let existingIdx = linkedFolders.firstIndex(where: { $0.displayName == displayName }) {
                linkedFolders[existingIdx].bookmarkData = bookmark
                saveIndexToDisk()
                rescanFolder(id: linkedFolders[existingIdx].id)
                return
            }

            let folder = LinkedSampleFolder(displayName: displayName, bookmarkData: bookmark)
            linkedFolders.append(folder)
            saveIndexToDisk()
            rescanFolder(id: folder.id)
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
        saveIndexToDisk()
    }

    /// Call when opening the Sound / Constellation Browser so auditioning is instant
    func beginBrowserSession() {
        for idx in linkedFolders.indices {
            let folder = linkedFolders[idx]
            guard activeScopedFolders[folder.id] == nil else { continue }
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: folder.bookmarkData,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if url.startAccessingSecurityScopedResource() {
                    activeScopedFolders[folder.id] = url
                    if isStale, let refreshed = try? url.bookmarkData(
                        options: .minimalBookmark,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    ) {
                        linkedFolders[idx].bookmarkData = refreshed
                        saveIndexToDisk()
                    }
                }
            }
        }
    }

    /// Call when closing the Sound / Constellation Browser to release iPadOS security scopes cleanly
    func endBrowserSession() {
        for (_, url) in activeScopedFolders {
            url.stopAccessingSecurityScopedResource()
        }
        activeScopedFolders.removeAll()
    }

    /// Resolves the live file URL for auditioning or copying into a kit on LOAD
    func resolveFileURL(for item: SampleItem) -> URL? {
        if let root = activeScopedFolders[item.folderID] {
            let fileURL = root.appendingPathComponent(item.relativePath)
            return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
        }
        guard let folder = linkedFolders.first(where: { $0.id == item.folderID }) else { return nil }
        var isStale = false
        guard let root = try? URL(
            resolvingBookmarkData: folder.bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return nil }
        if root.startAccessingSecurityScopedResource() {
            activeScopedFolders[folder.id] = root
            let fileURL = root.appendingPathComponent(item.relativePath)
            return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
        }
        return nil
    }

    // MARK: - Background Incremental Scanner

    func rescanAllFolders() {
        let ids = linkedFolders.map(\.id)
        guard !ids.isEmpty else { return }
        runScan(forFolderIDs: ids)
    }

    func rescanFolder(id: UUID) {
        runScan(forFolderIDs: [id])
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        isScanning = false
        scanStatusText = ""
    }

    private func runScan(forFolderIDs targetIDs: [UUID]) {
        scanTask?.cancel()

        let foldersToScan = linkedFolders.filter { targetIDs.contains($0.id) }
        guard !foldersToScan.isEmpty else { return }

        // Index existing samples by (folderID + relativePath) for fast incremental skip
        var existingByKey: [String: SampleItem] = [:]
        for item in samples where targetIDs.contains(item.folderID) {
            existingByKey["\(item.folderID.uuidString)|\(item.relativePath)"] = item
        }

        isScanning = true
        scanProgress = 0.0
        scanStatusText = "Scanning linked folders..."
        lastLibraryError = nil

        let localAnalyzer = self.analyzer

        scanTask = Task.detached(priority: .utility) { [weak self] in
            var newSamplesByFolder: [UUID: [SampleItem]] = [:]
            var discoveredFiles: [(folder: LinkedSampleFolder, rootURL: URL, fileURL: URL, relPath: String, size: Int64, modDate: Date)] = []
            var openedRoots: [URL] = []

            defer {
                for root in openedRoots {
                    root.stopAccessingSecurityScopedResource()
                }
            }

            let fm = FileManager.default
            let keys: [URLResourceKey] = [
                .isRegularFileKey,
                .fileSizeKey,
                .contentModificationDateKey,
                .isUbiquitousItemKey,
                .ubiquitousItemDownloadingStatusKey
            ]

            // Step 1: Enumerate audio files across target linked folders
            for folder in foldersToScan {
                if Task.isCancelled { return }
                var isStale = false
                guard let rootURL = try? URL(
                    resolvingBookmarkData: folder.bookmarkData,
                    options: [],
                    relativeTo: nil,
                    bookmarkDataIsStale: &isStale
                ) else { continue }

                guard rootURL.startAccessingSecurityScopedResource() else { continue }
                openedRoots.append(rootURL)
                newSamplesByFolder[folder.id] = []

                let standardizedRoot = rootURL.standardizedFileURL.path
                guard let enumerator = fm.enumerator(
                    at: rootURL,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) else { continue }

                for case let fileURL as URL in enumerator {
                    if Task.isCancelled { return }
                    let ext = fileURL.pathExtension.lowercased()
                    guard OneShotAnalyzer.supportedExtensions.contains(ext) else { continue }

                    guard let vals = try? fileURL.resourceValues(forKeys: Set(keys)),
                          vals.isRegularFile == true else { continue }

                    // Skip unloaded iCloud stubs gracefully so scanning never stalls
                    if vals.isUbiquitousItem == true,
                       let status = vals.ubiquitousItemDownloadingStatus,
                       status != .current {
                        continue
                    }

                    let fullPath = fileURL.standardizedFileURL.path
                    let relPath: String
                    if fullPath.hasPrefix(standardizedRoot + "/") {
                        relPath = String(fullPath.dropFirst(standardizedRoot.count + 1))
                    } else {
                        relPath = fileURL.lastPathComponent
                    }

                    let size = Int64(vals.fileSize ?? 0)
                    let modDate = vals.contentModificationDate ?? Date.distantPast
                    discoveredFiles.append((folder, rootURL, fileURL, relPath, size, modDate))
                }
            }

            let total = discoveredFiles.count
            await MainActor.run { [weak self] in
                self?.scanStatusText = total == 0 ? "No audio files found" : "Analyzing 0 / \(total)..."
            }

            // Step 2: Analyze new/modified files (skip unchanged cached entries)
            for (index, entry) in discoveredFiles.enumerated() {
                if Task.isCancelled { return }

                let cacheKey = "\(entry.folder.id.uuidString)|\(entry.relPath)"
                if let cached = existingByKey[cacheKey],
                   cached.fileSize == entry.size,
                   abs(cached.modifiedAt.timeIntervalSince(entry.modDate)) < 1.0 {
                    newSamplesByFolder[entry.folder.id, default: []].append(cached)
                } else if let analyzed = localAnalyzer.analyze(
                    fileURL: entry.fileURL,
                    folderID: entry.folder.id,
                    relativePath: entry.relPath,
                    fileSize: entry.size,
                    modifiedAt: entry.modDate,
                    inheritedUserTags: entry.folder.defaultUserTags
                ) {
                    newSamplesByFolder[entry.folder.id, default: []].append(analyzed)
                }

                if index % 12 == 0 || index == total - 1 {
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
                self.isScanning = false
                self.scanProgress = 1.0
                self.scanStatusText = "\(self.samples.count) one-shots ready"
                self.saveIndexToDisk()
            }
        }
    }

    // MARK: - Filtering & Querying (Constellation + Folder List + Tags)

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

            if !selectedAutoTags.isEmpty {
                let itemAuto = Set(item.autoTags)
                if !selectedAutoTags.isSubset(of: itemAuto) { return false }
            }

            if !selectedUserTags.isEmpty {
                let itemUser = Set(item.userTags)
                if !selectedUserTags.isSubset(of: itemUser) { return false }
            }

            if !query.isEmpty {
                let matchesName = item.fileName.lowercased().contains(query)
                let matchesSub = item.subfolderPath.lowercased().contains(query)
                let matchesTag = item.allTagLabels.contains { $0.lowercased().contains(query) }
                if !matchesName && !matchesSub && !matchesTag { return false }
            }

            return true
        }
    }

    // MARK: - User Custom Tags (Per-Sample & Bulk-by-Folder)

    func createCustomTag(_ rawName: String) {
        let clean = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !customTagCatalog.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            customTagCatalog.append(clean)
            customTagCatalog.sort { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            saveIndexToDisk()
        }
    }

    func deleteCustomTag(_ tag: String) {
        customTagCatalog.removeAll { $0 == tag }
        for i in samples.indices {
            samples[i].userTags.removeAll { $0 == tag }
        }
        for i in linkedFolders.indices {
            linkedFolders[i].defaultUserTags.removeAll { $0 == tag }
        }
        saveIndexToDisk()
    }

    func toggleUserTag(_ tag: String, onSampleID sampleID: UUID) {
        guard let idx = samples.firstIndex(where: { $0.id == sampleID }) else { return }
        if let existing = samples[idx].userTags.firstIndex(of: tag) {
            samples[idx].userTags.remove(at: existing)
        } else {
            samples[idx].userTags.append(tag)
            createCustomTag(tag)
        }
        saveIndexToDisk()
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
        saveIndexToDisk()
    }

    func overrideGalaxy(_ galaxy: SampleGalaxy, forSampleID sampleID: UUID) {
        guard let idx = samples.firstIndex(where: { $0.id == sampleID }) else { return }
        samples[idx].galaxy = galaxy
        let anchor = galaxy.anchorPoint
        samples[idx].normalizedX = min(max(Float(anchor.x) + Float.random(in: -0.06...0.06), 0.05), 0.95)
        samples[idx].normalizedY = min(max(Float(anchor.y) + Float.random(in: -0.06...0.06), 0.08), 0.92)
        saveIndexToDisk()
    }
}