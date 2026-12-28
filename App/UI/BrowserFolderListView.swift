import SwiftUI

// MARK: - 2-Column Split Folder & File Browser (Replaces Constellation Canvas, Keeps Bottom Cards Visible)

private struct SubfolderNode: Identifiable, Hashable {
    let name: String
    let fullSubpath: String
    let fileCount: Int

    var id: String { fullSubpath }
}

struct BrowserFolderListView: View {
    @ObservedObject var library: SampleLibraryManager
    @ObservedObject var previewBus: ConstellationPreviewBus

    /// Samples already filtered by active TAGS & TRAD <-> WILD
    let baseSamples: [SampleItem]
    let selectedSample: SampleItem?
    @Binding var selectedFolderID: UUID?
    @Binding var currentSubpath: String
    @Binding var searchText: String

    let onSelectSample: (SampleItem) -> Void
    let onRequestLinkFolder: () -> Void

    // Controlled Logic-style scrub-scroll rail state
    @State private var isScrubbing: Bool = false
    @State private var scrubAnchorIndex: Int = 0
    @State private var scrubStartY: CGFloat = 0
    @State private var scrubEdgeDirection: Int = 0
    @State private var lastScrubTriggerTime: TimeInterval = 0
    @State private var edgeScrollTask: Task<Void, Never>? = nil

    private var theme: DrumbaThemePalette { DrumbaTheme.current }

    private var activeRootFolder: LinkedSampleFolder? {
        guard let fID = selectedFolderID else { return nil }
        return library.linkedFolders.first(where: { $0.id == fID })
    }

    private var currentFolderTitle: String {
        guard let root = activeRootFolder else { return "FOLDERS" }
        if currentSubpath.isEmpty { return root.displayName }
        return (currentSubpath as NSString).lastPathComponent
    }

    private var canStepBack: Bool {
        selectedFolderID != nil
    }

    /// Direct child subfolders inside the currently open folder
    private var childSubfolders: [SubfolderNode] {
        guard let fID = selectedFolderID else { return [] }
        let prefix = currentSubpath.isEmpty ? "" : (currentSubpath + "/")
        var counts: [String: Int] = [:]

        for item in baseSamples where item.folderID == fID {
            let sp = item.subfolderPath
            if currentSubpath.isEmpty {
                guard !sp.isEmpty else { continue }
                let firstComp = sp.split(separator: "/").first.map(String.init) ?? sp
                counts[firstComp, default: 0] += 1
            } else if sp.hasPrefix(prefix) {
                let remainder = String(sp.dropFirst(prefix.count))
                guard !remainder.isEmpty else { continue }
                let firstComp = remainder.split(separator: "/").first.map(String.init) ?? remainder
                counts[firstComp, default: 0] += 1
            }
        }

        return counts.map { name, count in
            let full = currentSubpath.isEmpty ? name : "\(currentSubpath)/\(name)"
            return SubfolderNode(name: name, fullSubpath: full, fileCount: count)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Files shown in the right column (direct files in current folder; falls back to subfolder contents when parent has only subfolders)
    private var displayedFilesResult: (items: [SampleItem], showingSubfolderFallback: Bool) {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        func matchesSearch(_ item: SampleItem) -> Bool {
            guard !query.isEmpty else { return true }
            return item.fileName.lowercased().contains(query)
                || item.subfolderPath.lowercased().contains(query)
                || item.allTagLabels.contains { $0.lowercased().contains(query) }
        }

        guard let fID = selectedFolderID else {
            return (baseSamples.filter(matchesSearch), false)
        }

        let inFolder = baseSamples.filter { $0.folderID == fID }
        let direct = inFolder.filter { $0.subfolderPath == currentSubpath }
        let descendants = inFolder.filter { item in
            if currentSubpath.isEmpty { return true }
            return item.subfolderPath == currentSubpath || item.subfolderPath.hasPrefix(currentSubpath + "/")
        }

        if !query.isEmpty {
            return (descendants.filter(matchesSearch), false)
        }

        if !direct.isEmpty {
            return (direct, false)
        }
        return (descendants, !descendants.isEmpty)
    }

    var body: some View {
        let result = displayedFilesResult
        let files = result.items

        Group {
            if library.linkedFolders.isEmpty {
                emptyState
            } else {
                HStack(spacing: 0) {
                    // LEFT COLUMN: Dedicated Folder Navigator with Back Button
                    folderTreeColumn
                        .frame(width: 230)

                    Rectangle().fill(theme.panelBorder).frame(width: 1)

                    // RIGHT COLUMN: Search Bar + Tap-to-Play Files + Side AUTO/SCRUB Rail
                    VStack(spacing: 0) {
                        rightColumnHeader(fileCount: files.count, showingSubfolderFallback: result.showingSubfolderFallback)
                        Rectangle().fill(theme.panelBorder).frame(height: 1)

                        if files.isEmpty {
                            noResultsState
                        } else {
                            ScrollViewReader { proxy in
                                HStack(spacing: 0) {
                                    ScrollView(.vertical, showsIndicators: false) {
                                        LazyVStack(spacing: 3) {
                                            ForEach(files) { item in
                                                fileRow(item: item)
                                                    .id(item.id)
                                            }
                                        }
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 6)
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                                    Rectangle().fill(theme.panelBorder).frame(width: 1)

                                    sidePreviewAndScrubRail(files: files, proxy: proxy)
                                        .frame(width: 56)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(Color(red: 0.055, green: 0.06, blue: 0.075))
        .onDisappear {
            stopEdgeAutoScroll()
        }
    }

    // MARK: - Left Column: Folder Navigator (Back Button + Drill-In Folders)

    private var folderTreeColumn: some View {
        VStack(spacing: 0) {
            // Back Button + Current Folder Header
            HStack(spacing: 6) {
                if canStepBack {
                    Button {
                        stepBackOneLevel()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10.5, weight: .heavy))
                            Text("Back")
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(theme.layerAccent)
                        .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                }

                Text(currentFolderTitle)
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer(minLength: 2)

                Button {
                    library.rescanAllFolders()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(.gray)
                        .frame(width: 26, height: 26)
                        .background(theme.cardFill)
                        .cornerRadius(5)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(theme.panelBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(library.isScanning)
            }
            .padding(.horizontal, 8)
            .frame(height: 40)
            .background(theme.panelFill)

            Rectangle().fill(theme.panelBorder).frame(height: 1)

            // Folder List Body
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 4) {
                    if selectedFolderID == nil {
                        // Root View: All Linked Folders
                        ForEach(library.linkedFolders) { folder in
                            let count = baseSamples.filter { $0.folderID == folder.id }.count
                            folderNavRow(
                                title: folder.displayName,
                                count: count,
                                icon: "folder.fill",
                                tint: theme.layerAccent
                            ) {
                                selectedFolderID = folder.id
                                currentSubpath = ""
                            }
                            .contextMenu {
                                Button {
                                    library.rescanFolder(id: folder.id, forceReanalyze: true)
                                } label: {
                                    Label("Rescan Folder", systemImage: "arrow.clockwise")
                                }
                                Button(role: .destructive) {
                                    if selectedFolderID == folder.id {
                                        selectedFolderID = nil
                                        currentSubpath = ""
                                    }
                                    library.unlinkFolder(id: folder.id)
                                } label: {
                                    Label("Unlink Folder", systemImage: "folder.badge.minus")
                                }
                            }
                        }
                    } else if childSubfolders.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "folder.open")
                                .font(.system(size: 18))
                                .foregroundColor(.gray.opacity(0.6))
                            Text("No subfolders here")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(.gray)
                            Text("Tap Back to return up a level.")
                                .font(.system(size: 9.5))
                                .foregroundColor(.gray.opacity(0.75))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 28)
                    } else {
                        ForEach(childSubfolders) { node in
                            folderNavRow(
                                title: node.name,
                                count: node.fileCount,
                                icon: "folder.fill",
                                tint: theme.allAccent
                            ) {
                                currentSubpath = node.fullSubpath
                            }
                        }
                    }
                }
                .padding(7)
            }
        }
        .background(Color(red: 0.07, green: 0.075, blue: 0.09))
    }

    private func folderNavRow(
        title: String,
        count: Int,
        icon: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundColor(tint)

                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text("\(count)")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(.gray)

                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(.gray.opacity(0.7))
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(theme.cardFill.opacity(0.78))
            .cornerRadius(6)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.06), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func stepBackOneLevel() {
        guard selectedFolderID != nil else { return }
        if currentSubpath.isEmpty {
            selectedFolderID = nil
        } else {
            let parent = (currentSubpath as NSString).deletingLastPathComponent
            currentSubpath = (parent == "." || parent == "/") ? "" : parent
        }
    }

    // MARK: - Right Column Header (Path Breadcrumb + Search Input)

    private func rightColumnHeader(fileCount: Int, showingSubfolderFallback: Bool) -> some View {
        let pathLabel: String = {
            guard let root = activeRootFolder else {
                return "All Linked Samples (\(fileCount))"
            }
            let base = currentSubpath.isEmpty ? root.displayName : "\(root.displayName) › \(currentSubpath.replacingOccurrences(of: "/", with: " › "))"
            return showingSubfolderFallback ? "\(base) · \(fileCount) in subfolders" : "\(base) · \(fileCount)"
        }()

        return HStack(spacing: 8) {
            Text(pathLabel)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .foregroundColor(.gray)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10.5))
                    .foregroundColor(.gray)
                TextField("Filter files...", text: $searchText)
                    .font(.system(size: 11.5))
                    .foregroundColor(.white)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .frame(width: 180, height: 28)
            .background(Color.black.opacity(0.45))
            .cornerRadius(6)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.panelBorder, lineWidth: 1))
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(theme.panelFill)
    }

    // MARK: - Tap-to-Play Sample Row (No Play Icon)

    private func fileRow(item: SampleItem) -> some View {
        let isSelected = (selectedSample?.id == item.id)

        return Button {
            onSelectSample(item)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(item.galaxy.midColor)
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(item.fileName)
                        .font(.system(size: 12, weight: isSelected ? .bold : .semibold))
                        .foregroundColor(isSelected ? theme.layerAccent : .white.opacity(0.92))
                        .lineLimit(1)

                    if !item.subfolderPath.isEmpty && (selectedFolderID == nil || item.subfolderPath != currentSubpath) {
                        Text(item.subfolderPath)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundColor(.gray)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    ForEach(item.allTagLabels.prefix(2), id: \.self) { tag in
                        Text(tag)
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundColor(item.galaxy.midColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(item.galaxy.midColor.opacity(0.14))
                            .cornerRadius(4)
                    }
                }

                Text(item.formattedInfo)
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.gray)
                    .frame(width: 112, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? theme.layerAccent.opacity(0.16) : theme.cardFill.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isSelected ? theme.layerAccent.opacity(0.85) : Color.white.opacity(0.05), lineWidth: isSelected ? 1.2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Side Auto-Preview Switch + Logic-Style Controlled Scrub Rail

    private func sidePreviewAndScrubRail(files: [SampleItem], proxy: ScrollViewProxy) -> some View {
        let activeIdx = files.firstIndex(where: { $0.id == selectedSample?.id }) ?? 0

        return VStack(spacing: 6) {
            Button {
                previewBus.autoPreviewEnabled.toggle()
                if !previewBus.autoPreviewEnabled {
                    previewBus.stop()
                }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: previewBus.autoPreviewEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.system(size: 13, weight: .bold))
                    Text(previewBus.autoPreviewEnabled ? "AUTO" : "OFF")
                        .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                }
                .foregroundColor(previewBus.autoPreviewEnabled ? .black : .gray)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(previewBus.autoPreviewEnabled ? theme.layerAccent : theme.cardFill)
                .cornerRadius(7)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(previewBus.autoPreviewEnabled ? theme.layerAccent : theme.panelBorder, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            GeometryReader { railGeo in
                let h = max(1, railGeo.size.height)
                let progress = files.count > 1 ? CGFloat(activeIdx) / CGFloat(files.count - 1) : 0.0
                let thumbY = 14.0 + progress * max(1, h - 28.0)

                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isScrubbing ? theme.layerAccent.opacity(0.14) : Color.black.opacity(0.42))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(isScrubbing ? theme.layerAccent.opacity(0.85) : theme.panelBorder, lineWidth: 1)
                        )

                    Capsule()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 4)
                        .padding(.vertical, 12)

                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isScrubbing ? theme.layerAccent : Color.white.opacity(0.75))
                        .frame(width: 24, height: 14)
                        .position(x: railGeo.size.width * 0.5, y: thumbY)

                    if !isScrubbing {
                        Text("SCRUB")
                            .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(.white.opacity(0.32))
                            .rotationEffect(.degrees(-90))
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            guard !files.isEmpty else { return }

                            if !isScrubbing {
                                isScrubbing = true
                                scrubAnchorIndex = files.firstIndex(where: { $0.id == selectedSample?.id }) ?? 0
                                scrubStartY = drag.startLocation.y
                            }

                            let rowDelta = Int((drag.location.y - scrubStartY) / 26.0)
                            let targetIdx = min(max(scrubAnchorIndex + rowDelta, 0), files.count - 1)
                            selectScrubIndex(targetIdx, in: files, proxy: proxy)

                            let normY = drag.location.y / h
                            if normY > 0.86 {
                                startEdgeAutoScroll(direction: 1, files: files, proxy: proxy)
                            } else if normY < 0.14 {
                                startEdgeAutoScroll(direction: -1, files: files, proxy: proxy)
                            } else {
                                stopEdgeAutoScroll()
                            }
                        }
                        .onEnded { _ in
                            isScrubbing = false
                            stopEdgeAutoScroll()
                        }
                )
            }
            .frame(maxHeight: .infinity)

            Text("\(min(activeIdx + 1, files.count))/\(files.count)")
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundColor(.gray)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(6)
        .background(theme.panelFill)
    }

    private func selectScrubIndex(_ index: Int, in files: [SampleItem], proxy: ScrollViewProxy) {
        guard index >= 0, index < files.count else { return }
        let item = files[index]
        guard item.id != selectedSample?.id else { return }

        let now = Date().timeIntervalSinceReferenceDate
        if now - lastScrubTriggerTime >= 0.085 {
            lastScrubTriggerTime = now
            onSelectSample(item)
        }
        withAnimation(.easeOut(duration: 0.08)) {
            proxy.scrollTo(item.id, anchor: .center)
        }
    }

    private func startEdgeAutoScroll(direction: Int, files: [SampleItem], proxy: ScrollViewProxy) {
        guard scrubEdgeDirection != direction else { return }
        stopEdgeAutoScroll()
        scrubEdgeDirection = direction

        edgeScrollTask = Task { @MainActor in
            while !Task.isCancelled && isScrubbing && scrubEdgeDirection == direction {
                try? await Task.sleep(nanoseconds: 165_000_000)
                guard !Task.isCancelled, isScrubbing, !files.isEmpty else { break }
                let curIdx = files.firstIndex(where: { $0.id == selectedSample?.id }) ?? 0
                let nextIdx = min(max(curIdx + direction, 0), files.count - 1)
                if nextIdx != curIdx {
                    scrubAnchorIndex = nextIdx
                    onSelectSample(files[nextIdx])
                    withAnimation(.easeOut(duration: 0.10)) {
                        proxy.scrollTo(files[nextIdx].id, anchor: .center)
                    }
                }
            }
        }
    }

    private func stopEdgeAutoScroll() {
        scrubEdgeDirection = 0
        edgeScrollTask?.cancel()
        edgeScrollTask = nil
    }

    // MARK: - Empty States

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 28))
                .foregroundColor(theme.layerAccent)
            Text("No Linked Folders Yet")
                .font(.system(size: 13.5, weight: .bold))
                .foregroundColor(.white)
            Button(action: onRequestLinkFolder) {
                Text("+ Link Folder")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(theme.layerAccent)
                    .cornerRadius(7)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noResultsState: some View {
        VStack(spacing: 6) {
            Text("No matching files in this folder")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.white)
            Text("Pick another folder on the left or clear your search/tag filters.")
                .font(.system(size: 11))
                .foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}