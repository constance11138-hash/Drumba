import SwiftUI

// MARK: - In-Place Folder File Browser (Replaces Constellation Canvas, Keeps Bottom Cards Visible)

struct BrowserFolderListView: View {
    @ObservedObject var library: SampleLibraryManager
    @ObservedObject var previewBus: ConstellationPreviewBus

    let samples: [SampleItem]
    let selectedSample: SampleItem?
    @Binding var selectedFolderID: UUID?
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

    var body: some View {
        VStack(spacing: 0) {
            folderFilterBar
            Rectangle().fill(theme.panelBorder).frame(height: 1)

            if library.linkedFolders.isEmpty {
                emptyState
            } else if samples.isEmpty {
                noResultsState
            } else {
                ScrollViewReader { proxy in
                    HStack(spacing: 0) {
                        // Clean Tap-to-Play File List (No Per-Row Play Button)
                        ScrollView(.vertical, showsIndicators: false) {
                            LazyVStack(spacing: 3) {
                                ForEach(samples) { item in
                                    fileRow(item: item)
                                        .id(item.id)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        Rectangle().fill(theme.panelBorder).frame(width: 1)

                        // Side Rail: Auto-Preview ON/OFF Toggle + Controlled-Speed Scrub Scroll Strip
                        sidePreviewAndScrubRail(proxy: proxy)
                            .frame(width: 56)
                    }
                }
            }
        }
        .background(Color(red: 0.055, green: 0.06, blue: 0.075))
        .onDisappear {
            stopEdgeAutoScroll()
        }
    }

    // MARK: - Folder Chips & Search Header

    private var folderFilterBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    folderChip(title: "ALL FOLDERS (\(library.samples.count))", isSelected: selectedFolderID == nil) {
                        selectedFolderID = nil
                    }
                    ForEach(library.linkedFolders) { folder in
                        folderChip(title: "\(folder.displayName) (\(folder.sampleCount))", isSelected: selectedFolderID == folder.id) {
                            selectedFolderID = folder.id
                        }
                        .contextMenu {
                            Button {
                                library.rescanFolder(id: folder.id)
                            } label: {
                                Label("Rescan Folder", systemImage: "arrow.clockwise")
                            }
                            Button(role: .destructive) {
                                if selectedFolderID == folder.id { selectedFolderID = nil }
                                library.unlinkFolder(id: folder.id)
                            } label: {
                                Label("Unlink Folder", systemImage: "folder.badge.minus")
                            }
                        }
                    }
                }
            }

            // Compact Search Input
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
            .frame(width: 175, height: 28)
            .background(Color.black.opacity(0.45))
            .cornerRadius(6)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.panelBorder, lineWidth: 1))

            Button {
                library.rescanAllFolders()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .background(theme.cardFill)
                    .cornerRadius(6)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.panelBorder, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(library.linkedFolders.isEmpty || library.isScanning)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(theme.panelFill)
    }

    private func folderChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(isSelected ? .black : .white.opacity(0.82))
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(isSelected ? theme.layerAccent : theme.cardFill)
                .cornerRadius(5)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(isSelected ? theme.layerAccent : theme.panelBorder, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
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
                    .shadow(color: item.galaxy.midColor.opacity(0.75), radius: 3)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(item.fileName)
                        .font(.system(size: 12, weight: isSelected ? .bold : .semibold))
                        .foregroundColor(isSelected ? theme.layerAccent : .white.opacity(0.92))
                        .lineLimit(1)

                    if !item.subfolderPath.isEmpty {
                        Text(item.subfolderPath)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundColor(.gray)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                // Top 2 acoustic/user tags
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
                    .frame(width: 118, alignment: .trailing)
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

    // MARK: - Side Auto-Preview Switch + Logic-iPad-Style Controlled Scrub Rail

    private func sidePreviewAndScrubRail(proxy: ScrollViewProxy) -> some View {
        let activeIdx = samples.firstIndex(where: { $0.id == selectedSample?.id }) ?? 0

        return VStack(spacing: 6) {
            // Auto-Preview ON/OFF Button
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

            // Controlled-Speed Vertical Scrub Strip (26 pt per row + gentle edge cruise)
            GeometryReader { railGeo in
                let h = max(1, railGeo.size.height)
                let progress = samples.count > 1 ? CGFloat(activeIdx) / CGFloat(samples.count - 1) : 0.0
                let thumbY = 14.0 + progress * max(1, h - 28.0)

                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isScrubbing ? theme.layerAccent.opacity(0.14) : Color.black.opacity(0.42))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(isScrubbing ? theme.layerAccent.opacity(0.85) : theme.panelBorder, lineWidth: 1)
                        )

                    // Center track line
                    Capsule()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 4)
                        .padding(.vertical, 12)

                    // Scrub thumb showing current position
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isScrubbing ? theme.layerAccent : Color.white.opacity(0.75))
                        .frame(width: 24, height: 14)
                        .position(x: railGeo.size.width * 0.5, y: thumbY)

                    // Subtle "SCRUB" label when idle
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
                            guard !samples.isEmpty else { return }

                            if !isScrubbing {
                                isScrubbing = true
                                scrubAnchorIndex = samples.firstIndex(where: { $0.id == selectedSample?.id }) ?? 0
                                scrubStartY = drag.startLocation.y
                            }

                            // Controlled relative pace: 1 file per 26 pt of finger movement
                            let rowDelta = Int((drag.location.y - scrubStartY) / 26.0)
                            let targetIdx = min(max(scrubAnchorIndex + rowDelta, 0), samples.count - 1)
                            selectScrubIndex(targetIdx, proxy: proxy)

                            // Gentle edge auto-scroll when holding near top or bottom 14% of rail
                            let normY = drag.location.y / h
                            if normY > 0.86 {
                                startEdgeAutoScroll(direction: 1, proxy: proxy)
                            } else if normY < 0.14 {
                                startEdgeAutoScroll(direction: -1, proxy: proxy)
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

            Text("\(min(activeIdx + 1, samples.count))/\(samples.count)")
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundColor(.gray)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(6)
        .background(theme.panelFill)
    }

    private func selectScrubIndex(_ index: Int, proxy: ScrollViewProxy) {
        guard index >= 0, index < samples.count else { return }
        let item = samples[index]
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

    private func startEdgeAutoScroll(direction: Int, proxy: ScrollViewProxy) {
        guard scrubEdgeDirection != direction else { return }
        stopEdgeAutoScroll()
        scrubEdgeDirection = direction

        edgeScrollTask = Task { @MainActor in
            while !Task.isCancelled && isScrubbing && scrubEdgeDirection == direction {
                try? await Task.sleep(nanoseconds: 165_000_000) // ~6 rows/sec gentle cruise
                guard !Task.isCancelled, isScrubbing, !samples.isEmpty else { break }
                let curIdx = samples.firstIndex(where: { $0.id == selectedSample?.id }) ?? 0
                let nextIdx = min(max(curIdx + direction, 0), samples.count - 1)
                if nextIdx != curIdx {
                    scrubAnchorIndex = nextIdx
                    onSelectSample(samples[nextIdx])
                    withAnimation(.easeOut(duration: 0.10)) {
                        proxy.scrollTo(samples[nextIdx].id, anchor: .center)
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
            Text("No matching files in this view")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.white)
            Text("Clear your search or tag filters to see all one-shots.")
                .font(.system(size: 11))
                .foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}