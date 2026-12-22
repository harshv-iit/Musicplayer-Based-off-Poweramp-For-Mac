//
//  MainWindowView.swift
//  PowerampMac
//

import SwiftUI

struct MainWindowView: View {
    @Bindable var libraryStore: LibraryStore
    @Bindable var playerStore: PlayerStore

    @State private var folderNavPath: [String] = []
    @State private var showLibrary = true
    @State private var libraryWidth: CGFloat = 620
    @State private var dragStartWidth: CGFloat?
    @State private var spaceKeyMonitor: Any?
    @State private var mouseFocusMonitor: Any?
    @FocusState private var isSearchFocused: Bool

    private var accentColor: Color {
        Color(hex: playerStore.currentPalette.accentHex)
    }

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(1, geo.size.width)
            let totalHeight = max(1, geo.size.height)

            if showLibrary {
                let minPlayerWidth: CGFloat = min(360, totalWidth * 0.42)
                let minLibraryWidth: CGFloat = min(320, totalWidth * 0.45)
                let maxLibraryWidth = max(minLibraryWidth, totalWidth - minPlayerWidth - 6)
                let resolvedLibraryWidth = min(max(libraryWidth, minLibraryWidth), maxLibraryWidth)
                let resolvedPlayerWidth = max(180, totalWidth - resolvedLibraryWidth - 6)

                HStack(spacing: 0) {
                    librarySplitPane(paneWidth: resolvedLibraryWidth)
                        .frame(width: resolvedLibraryWidth, height: totalHeight)
                        .clipped()

                    splitDivider(
                        minLibraryWidth: minLibraryWidth,
                        maxLibraryWidth: maxLibraryWidth
                    )

                    NowPlayingView(
                        playerStore: playerStore,
                        libraryStore: libraryStore,
                        isLibraryVisible: showLibrary,
                        onToggleLibrary: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showLibrary.toggle()
                            }
                        },
                        onSelectFolderContext: { folderPath in
                            jumpToFolderInHierarchy(folderPath: folderPath)
                        }
                    )
                    .frame(width: resolvedPlayerWidth, height: totalHeight)
                    .clipped()
                }
                .frame(width: totalWidth, height: totalHeight)
            } else {
                NowPlayingView(
                    playerStore: playerStore,
                    libraryStore: libraryStore,
                    isLibraryVisible: showLibrary,
                    onToggleLibrary: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showLibrary.toggle()
                        }
                    },
                    onSelectFolderContext: { folderPath in
                        jumpToFolderInHierarchy(folderPath: folderPath)
                    }
                )
                .frame(width: totalWidth, height: totalHeight)
                .clipped()
            }
        }
        .frame(minWidth: showLibrary ? 640 : 340, minHeight: 440)
        .background(Color(hex: "#0A0C11"))
        .preferredColorScheme(.dark)
        .overlay(alignment: .bottom) {
            if let err = playerStore.lastErrorMessage {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(err)
                        .font(.system(size: 12))
                        .lineLimit(2)
                    Button("Dismiss") {
                        playerStore.dismissError()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.bottom, 12)
            }
        }
        .sheet(
            isPresented: Binding(
                get: { libraryStore.pendingNewPlaylistTracks != nil },
                set: { isPresented in
                    if !isPresented {
                        libraryStore.pendingNewPlaylistTracks = nil
                    }
                }
            )
        ) {
            PlaylistNameSheet(
                title: "New Playlist",
                confirmLabel: "Create",
                initialName: ""
            ) { name in
                let initial = libraryStore.pendingNewPlaylistTracks ?? []
                libraryStore.createPlaylist(name: name, initialTracks: initial)
                libraryStore.pendingNewPlaylistTracks = nil
            }
        }
        .onAppear {
            installInputMonitors()
        }
        .onDisappear {
            removeInputMonitors()
        }
    }

    // MARK: - Split Divider

    private func splitDivider(minLibraryWidth: CGFloat, maxLibraryWidth: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 1)

            Rectangle()
                .fill(Color.clear)
                .frame(width: 6)
                .contentShape(Rectangle())
        }
        .frame(width: 6)
        .onHover { hovering in
            guard dragStartWidth == nil else { return }
            if hovering {
                NSCursor.resizeLeftRight.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartWidth == nil {
                        dragStartWidth = libraryWidth
                        NSCursor.resizeLeftRight.set()
                    }
                    let base = dragStartWidth ?? libraryWidth
                    libraryWidth = min(max(base + value.translation.width, minLibraryWidth), maxLibraryWidth)
                }
                .onEnded { _ in
                    dragStartWidth = nil
                    NSCursor.arrow.set()
                }
        )
    }

    // MARK: - Library Split (Adaptive Sidebar + Content)

    private func librarySplitPane(paneWidth: CGFloat) -> some View {
        let isCompactSidebar = paneWidth < 470
        let sidebarWidth: CGFloat = isCompactSidebar ? 54 : 200

        return HStack(spacing: 0) {
            Group {
                if isCompactSidebar {
                    compactSidebar
                } else {
                    expandedSidebar
                }
            }
            .frame(width: sidebarWidth)
            .background(Color(hex: "#0E1118"))

            Divider().opacity(0.35)

            VStack(spacing: 0) {
                librarySearchHeader(isCompactSidebar: isCompactSidebar, paneWidth: paneWidth)
                Divider().opacity(0.35)
                libraryTabContent

                if libraryStore.scanProgress.isScanning {
                    scanBanner
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(hex: "#11151E"))
        }
    }

    private var compactSidebar: some View {
        VStack(spacing: 6) {
            ForEach(LibraryTab.allCases) { tab in
                let isSelected = libraryStore.selectedTab == tab
                Button {
                    libraryStore.selectedTab = tab
                } label: {
                    Image(systemName: tab.systemImage)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(isSelected ? accentColor : .secondary)
                        .frame(width: 38, height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? accentColor.opacity(0.18) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help(tab.rawValue)
            }

            Divider().opacity(0.3).padding(.horizontal, 10)

            Button {
                libraryStore.presentAddFolderPanel()
            } label: {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 38, height: 34)
            }
            .buttonStyle(.plain)
            .help("Add root music folder")

            Button {
                Task {
                    await libraryStore.rescanAll()
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(libraryStore.scanProgress.isScanning ? accentColor : .secondary)
                    .frame(width: 38, height: 34)
            }
            .buttonStyle(.plain)
            .disabled(libraryStore.scanProgress.isScanning || libraryStore.rootFolders.isEmpty)
            .help("Rescan all music folders")

            Spacer()

            SettingsLink {
                Image(systemName: "gearshape")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 38, height: 34)
            }
            .buttonStyle(.plain)
            .help("Settings (⌘,)")
            .padding(.bottom, 10)
        }
        .padding(.top, 38)
    }

    private var expandedSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("LIBRARY")
                .font(.system(size: 10.5, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 38)
                .padding(.bottom, 6)

            VStack(spacing: 2) {
                ForEach(LibraryTab.allCases) { tab in
                    let isSelected = libraryStore.selectedTab == tab
                    Button {
                        libraryStore.selectedTab = tab
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(isSelected ? accentColor : .secondary)
                                .frame(width: 18)

                            Text(tab.rawValue)
                                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(1)

                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? accentColor.opacity(0.16) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)

            Divider()
                .opacity(0.3)
                .padding(.vertical, 12)

            HStack {
                Text("ROOT FOLDERS")
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)

                Spacer()

                HStack(spacing: 10) {
                    Button {
                        Task {
                            await libraryStore.rescanAll()
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(libraryStore.scanProgress.isScanning ? accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(libraryStore.scanProgress.isScanning || libraryStore.rootFolders.isEmpty)
                    .help("Rescan all music folders")

                    Button {
                        libraryStore.presentAddFolderPanel()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Add root music folder")
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)

            ScrollView {
                VStack(spacing: 3) {
                    if libraryStore.rootFolders.isEmpty {
                        Text("No folders added")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                    } else {
                        ForEach(libraryStore.rootFolders) { folder in
                            Button {
                                libraryStore.selectedTab = .folderHierarchy
                                folderNavPath = [folder.path]
                            } label: {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(folder.isAccessible ? Color.green.opacity(0.85) : Color.red.opacity(0.85))
                                        .frame(width: 6, height: 6)

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(folder.displayName)
                                            .font(.system(size: 12, weight: .medium))
                                            .lineLimit(1)
                                        Text("\(folder.trackCount) tracks")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(folderNavPath.first == folder.path && libraryStore.selectedTab == .folderHierarchy ? Color.white.opacity(0.07) : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Rescan All Folders") {
                                    Task { await libraryStore.rescanAll() }
                                }
                                Button("Reveal in Finder") {
                                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
                                }
                                Divider()
                                Button("Remove Folder", role: .destructive) {
                                    Task {
                                        if folderNavPath.first == folder.path {
                                            folderNavPath = []
                                        }
                                        await libraryStore.removeFolder(path: folder.path)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
            }

            Spacer(minLength: 4)

            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(libraryStore.allTracks.count) tracks")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Text("FLAC • ALAC • OPUS • MP3 • WAV")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                SettingsLink {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.white.opacity(0.05))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Settings (⌘,)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private func librarySearchHeader(isCompactSidebar: Bool, paneWidth: CGFloat) -> some View {
        let showSortLabel = paneWidth >= 365

        return HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                ZStack(alignment: .leading) {
                    if libraryStore.searchText.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            Text("Search tracks, albums, artists, folders...")
                                .fixedSize(horizontal: true, vertical: false)
                            Text("Search tracks, albums, artists...")
                                .fixedSize(horizontal: true, vertical: false)
                            Text("Search library...")
                                .fixedSize(horizontal: true, vertical: false)
                            Text("Search...")
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary.opacity(0.75))
                        .allowsHitTesting(false)
                    }

                    TextField("", text: $libraryStore.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .focused($isSearchFocused)
                        .onSubmit {
                            resignTextInputFocus()
                        }
                        .onExitCommand {
                            resignTextInputFocus()
                        }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !libraryStore.searchText.isEmpty {
                    Button {
                        libraryStore.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .frame(minWidth: 120, maxWidth: .infinity)
            .layoutPriority(0)

            Menu {
                Section("Sort Tracks By") {
                    ForEach(TrackSortOrder.allCases) { order in
                        Button {
                            if libraryStore.sortOrder == order {
                                libraryStore.sortAscending.toggle()
                            } else {
                                libraryStore.sortOrder = order
                                libraryStore.sortAscending = (order != .dateModified && order != .sampleRate)
                            }
                        } label: {
                            HStack {
                                Text(order.rawValue)
                                if libraryStore.sortOrder == order {
                                    Image(systemName: libraryStore.sortAscending ? "chevron.up" : "chevron.down")
                                }
                            }
                        }
                    }
                    Button {
                        libraryStore.sortAscending.toggle()
                    } label: {
                        Label(
                            libraryStore.sortAscending ? "Ascending (A → Z / Low → High)" : "Descending (Z → A / High → Low)",
                            systemImage: libraryStore.sortAscending ? "arrow.up" : "arrow.down"
                        )
                    }
                }

                Divider()

                Section("Sort Folders / Albums / Playlists By") {
                    ForEach(CollectionSortOrder.allCases) { order in
                        Button {
                            if libraryStore.collectionSortOrder == order {
                                libraryStore.collectionSortAscending.toggle()
                            } else {
                                libraryStore.collectionSortOrder = order
                                libraryStore.collectionSortAscending = (order != .dateModified && order != .trackCount)
                            }
                        } label: {
                            HStack {
                                Text(order.rawValue)
                                if libraryStore.collectionSortOrder == order {
                                    Image(systemName: libraryStore.collectionSortAscending ? "chevron.up" : "chevron.down")
                                }
                            }
                        }
                    }
                }

                if abs(libraryStore.libraryZoomScale - 1.0) > 0.03 {
                    Divider()
                    Button("Reset Zoom (\(Int((libraryStore.libraryZoomScale * 100).rounded()))%)") {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            libraryStore.libraryZoomScale = 1.0
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 11, weight: .semibold))
                    if showSortLabel {
                        Text(libraryStore.sortOrder.rawValue)
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(.primary.opacity(0.88))
                .padding(.horizontal, showSortLabel ? 9 : 8)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .layoutPriority(2)
            .help("Sort tracks & lists")

            Menu {
                Section("View Layout (or Pinch Trackpad)") {
                    ForEach(LibraryPresentationMode.allCases) { mode in
                        Button {
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.85)) {
                                libraryStore.setPresentationMode(mode)
                            }
                        } label: {
                            HStack {
                                Label(mode.rawValue, systemImage: mode.systemImage)
                                if libraryStore.presentationMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: libraryStore.presentationMode.systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.88))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .layoutPriority(2)
            .help("Switch between Compact List, Large List, and Grid views (or pinch to zoom)")
        }
        .padding(.leading, isCompactSidebar ? 26 : 14)
        .padding(.trailing, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var libraryTabContent: some View {
        Group {
            switch libraryStore.selectedTab {
            case .folderHierarchy:
                FolderHierarchyView(
                    libraryStore: libraryStore,
                    playerStore: playerStore,
                    navigationPath: $folderNavPath
                )
            case .foldersFlat:
                FlatFoldersView(libraryStore: libraryStore, playerStore: playerStore)
            case .albums:
                AlbumsGridView(libraryStore: libraryStore, playerStore: playerStore)
            case .artists:
                ArtistsListView(libraryStore: libraryStore, playerStore: playerStore)
            case .allSongs:
                AllSongsView(libraryStore: libraryStore, playerStore: playerStore)
            case .playlists:
                PlaylistsView(libraryStore: libraryStore, playerStore: playerStore)
            }
        }
        .overlay {
            TrackpadSwipeRepresentable(
                onMagnifyChanged: { delta in
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        libraryStore.libraryZoomScale = min(2.75, max(0.75, libraryStore.libraryZoomScale * (1.0 + delta)))
                    }
                }
            )
        }
    }

    private var scanBanner: some View {
        VStack(spacing: 5) {
            Divider().opacity(0.35)
            HStack(spacing: 10) {
                ProgressView(value: libraryStore.scanProgress.fractionCompleted)
                    .progressViewStyle(.linear)
                    .tint(accentColor)
                    .frame(width: 96)

                Text("Indexing \(libraryStore.scanProgress.processedFiles)/\(libraryStore.scanProgress.totalFilesFound)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)

                Text(libraryStore.scanProgress.currentFileName)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(Color(hex: "#0D1017"))
    }

    // MARK: - Navigation Helper

    private func jumpToFolderInHierarchy(folderPath: String) {
        let stdTarget = URL(fileURLWithPath: folderPath, isDirectory: true).standardizedFileURL.path
        guard let root = libraryStore.folderHierarchyRoots.first(where: { stdTarget.hasPrefix($0.fullPath) }) else {
            return
        }

        var pathStack = [root.fullPath]
        if stdTarget != root.fullPath {
            let rootComps = URL(fileURLWithPath: root.fullPath).pathComponents
            let targetComps = URL(fileURLWithPath: stdTarget).pathComponents
            if targetComps.count > rootComps.count {
                var built = root.fullPath
                for segment in targetComps.dropFirst(rootComps.count) {
                    built = (built as NSString).appendingPathComponent(segment)
                    pathStack.append(built)
                }
            }
        }

        withAnimation(.easeInOut(duration: 0.2)) {
            showLibrary = true
            libraryStore.selectedTab = .folderHierarchy
            folderNavPath = pathStack
        }
    }

    private func installInputMonitors() {
        if spaceKeyMonitor == nil {
            spaceKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [playerStore] event in
                guard event.keyCode == 49,
                      !event.isARepeat,
                      event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                      !(NSApp.keyWindow?.firstResponder is NSTextView),
                      !(event.window?.firstResponder is NSTextView) else {
                    return event
                }
                Task { @MainActor in
                    playerStore.togglePlayPause()
                }
                return nil
            }
        }

        if mouseFocusMonitor == nil {
            mouseFocusMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                guard let window = event.window,
                      window.firstResponder is NSTextView else {
                    return event
                }
                let hitView = window.contentView?.hitTest(event.locationInWindow)
                if !isTextInputView(hitView) {
                    Task { @MainActor in
                        isSearchFocused = false
                        window.makeFirstResponder(nil)
                    }
                }
                return event
            }
        }
    }

    private func removeInputMonitors() {
        if let spaceKeyMonitor {
            NSEvent.removeMonitor(spaceKeyMonitor)
            self.spaceKeyMonitor = nil
        }
        if let mouseFocusMonitor {
            NSEvent.removeMonitor(mouseFocusMonitor)
            self.mouseFocusMonitor = nil
        }
    }

    private func resignTextInputFocus() {
        isSearchFocused = false
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    private func isTextInputView(_ view: NSView?) -> Bool {
        var current = view
        while let candidate = current {
            if candidate is NSTextView || candidate is NSTextField {
                return true
            }
            current = candidate.superview
        }
        return false
    }
}
