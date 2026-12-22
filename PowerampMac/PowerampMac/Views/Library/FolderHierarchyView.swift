//
//  FolderHierarchyView.swift
//  PowerampMac
//
//  Hierarchical Music Folders browser with responsive collapsing breadcrumbs.
//

import SwiftUI

struct FolderHierarchyView: View {
    @Bindable var libraryStore: LibraryStore
    @Bindable var playerStore: PlayerStore
    @Binding var navigationPath: [String]

    private var accentColor: Color {
        Color(hex: playerStore.currentPalette.accentHex)
    }

    nonisolated private static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
    }

    private var currentNode: FolderNode? {
        guard !navigationPath.isEmpty else { return nil }
        var candidates = libraryStore.folderHierarchyRoots
        var found: FolderNode?
        for rawPath in navigationPath {
            let stdPath = Self.standardizedPath(rawPath)
            guard let match = candidates.first(where: {
                $0.fullPath == rawPath || Self.standardizedPath($0.fullPath) == stdPath
            }) else {
                return found
            }
            found = match
            candidates = match.subfolders
        }
        return found
    }

    private var breadcrumbNodes: [FolderNode] {
        var nodes: [FolderNode] = []
        var candidates = libraryStore.folderHierarchyRoots
        for rawPath in navigationPath {
            let stdPath = Self.standardizedPath(rawPath)
            if let match = candidates.first(where: {
                $0.fullPath == rawPath || Self.standardizedPath($0.fullPath) == stdPath
            }) {
                nodes.append(match)
                candidates = match.subfolders
            } else {
                break
            }
        }
        return nodes
    }

    private var currentRenderKey: String {
        currentNode?.fullPath ?? (navigationPath.last.map(Self.standardizedPath) ?? "__roots__")
    }

    var body: some View {
        VStack(spacing: 0) {
            if libraryStore.rootFolders.isEmpty {
                emptyFolderState
            } else {
                breadcrumbHeader
                Divider().opacity(0.35)

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4 * libraryStore.libraryZoomScale) {
                            Color.clear
                                .frame(height: 0)
                                .id("__folder_top__")

                            folderBodyContent
                        }
                        .id(currentRenderKey)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                    }
                    .onChange(of: navigationPath) { _, _ in
                        proxy.scrollTo("__folder_top__", anchor: .top)
                    }
                }
                .swipeBackGesture(enabled: !navigationPath.isEmpty) {
                    if !navigationPath.isEmpty {
                        navigationPath.removeLast()
                    }
                }
            }
        }
    }

    // MARK: - Body State Router

    @ViewBuilder
    private var folderBodyContent: some View {
        if libraryStore.isLoadingLibrary && libraryStore.folderHierarchyRoots.isEmpty {
            loadingFolderState(message: "Loading music folders...")
        } else if let node = currentNode {
            if node.subfolders.isEmpty && node.directTracks.isEmpty {
                if libraryStore.scanProgress.isScanning || libraryStore.isLoadingLibrary {
                    loadingFolderState(message: "Scanning folder...")
                } else if !libraryStore.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    emptyMessageState(
                        symbol: "magnifyingglass",
                        title: "No Matching Tracks",
                        message: "No audio files in \"\(node.name)\" matched your search."
                    )
                } else {
                    emptyMessageState(
                        symbol: "folder",
                        title: "Folder Is Empty",
                        message: "This folder contains no supported audio files (FLAC, ALAC, OPUS, MP3, WAV)."
                    )
                }
            } else {
                nodeContent(node: node)
            }
        } else if !navigationPath.isEmpty {
            if libraryStore.isLoadingLibrary || libraryStore.scanProgress.isScanning {
                loadingFolderState(message: "Loading folder...")
            } else {
                emptyMessageState(
                    symbol: "folder.badge.questionmark",
                    title: libraryStore.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "Folder Unavailable"
                        : "No Matching Items",
                    message: libraryStore.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "This folder could not be found in the current library index."
                        : "No subfolders or tracks in this path matched your search.",
                    actionTitle: "Back to Music Folders",
                    action: {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            navigationPath = []
                        }
                    }
                )
            }
        } else {
            rootsContent
        }
    }

    // MARK: - Breadcrumb Header

    private var breadcrumbHeader: some View {
        let nodes = breadcrumbNodes

        return HStack(spacing: 8) {
            breadcrumbTrail(nodes: nodes)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(0)

            if let node = currentNode {
                let playable = libraryStore.collectAllTracks(in: node)
                if !playable.isEmpty {
                    HStack(spacing: 6) {
                        Menu {
                            Button("New Playlist...") {
                                libraryStore.promptCreatePlaylist(with: playable)
                            }
                            if !libraryStore.playlists.isEmpty {
                                Divider()
                                ForEach(libraryStore.playlists) { playlist in
                                    Button(playlist.name) {
                                        libraryStore.addTracks(playable, toPlaylist: playlist.id)
                                    }
                                }
                            }
                        } label: {
                            Image(systemName: "text.badge.plus")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(6)
                                .background(Color.white.opacity(0.08), in: Circle())
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Add folder to playlist")

                        Button {
                            playerStore.play(track: playable[0], in: playable)
                        } label: {
                            Label("Play Folder", systemImage: "play.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(accentColor, in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                    }
                    .fixedSize()
                    .layoutPriority(2)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func breadcrumbTrail(nodes: [FolderNode]) -> some View {
        if nodes.isEmpty {
            musicFoldersButton(isCurrent: true)
                .fixedSize(horizontal: true, vertical: false)
        } else {
            ViewThatFits(in: .horizontal) {
                // 1. Full path (no truncation)
                HStack(spacing: 4) {
                    musicFoldersButton(isCurrent: false)
                    ForEach(Array(nodes.enumerated()), id: \.element.id) { idx, node in
                        chevronSeparator
                        segmentButton(node: node, index: idx, isLast: idx == nodes.count - 1, truncatable: false)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)

                // 2. Keep Music Folders + ellipsis menu for middle ancestors + parent + current (when >= 3 segments)
                if nodes.count >= 3 {
                    let collapsedMiddle = Array(nodes.prefix(nodes.count - 2).enumerated())
                    let parentIdx = nodes.count - 2
                    let lastIdx = nodes.count - 1
                    HStack(spacing: 4) {
                        musicFoldersButton(isCurrent: false)
                        chevronSeparator
                        collapsedAncestorsMenu(includeRoot: false, ancestors: collapsedMiddle)
                        chevronSeparator
                        segmentButton(node: nodes[parentIdx], index: parentIdx, isLast: false, truncatable: false)
                        chevronSeparator
                        segmentButton(node: nodes[lastIdx], index: lastIdx, isLast: true, truncatable: false)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                // 3. Collapse Music Folders + all ancestors into ellipsis menu, showing current segment untruncated
                if nodes.count >= 2 {
                    let collapsedAll = Array(nodes.dropLast().enumerated())
                    let lastIdx = nodes.count - 1
                    HStack(spacing: 4) {
                        collapsedAncestorsMenu(includeRoot: true, ancestors: collapsedAll)
                        chevronSeparator
                        segmentButton(node: nodes[lastIdx], index: lastIdx, isLast: true, truncatable: false)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                // 4. Compact fallback: ellipsis menu + tail-truncated current segment (never clips off leading edge)
                let collapsedAll = Array(nodes.dropLast().enumerated())
                let lastIdx = nodes.count - 1
                HStack(spacing: 4) {
                    collapsedAncestorsMenu(includeRoot: true, ancestors: collapsedAll)
                        .fixedSize()
                    chevronSeparator
                        .fixedSize()
                    segmentButton(node: nodes[lastIdx], index: lastIdx, isLast: true, truncatable: true)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var chevronSeparator: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func musicFoldersButton(isCurrent: Bool) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                navigationPath = []
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "externaldrive.fill")
                    .font(.system(size: 11))
                Text("Music Folders")
                    .font(.system(size: 12, weight: isCurrent ? .semibold : .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(isCurrent ? accentColor.opacity(0.20) : Color.white.opacity(0.06))
            )
        }
        .buttonStyle(.plain)
    }

    private func segmentButton(node: FolderNode, index: Int, isLast: Bool, truncatable: Bool) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                navigationPath = Array(navigationPath.prefix(index + 1))
            }
        } label: {
            Text(node.name)
                .font(.system(size: 12, weight: isLast ? .semibold : .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(isLast ? accentColor.opacity(0.20) : Color.white.opacity(0.06))
                )
        }
        .buttonStyle(.plain)
        .if(!truncatable) { view in
            view.fixedSize(horizontal: true, vertical: false)
        }
    }

    private func collapsedAncestorsMenu(includeRoot: Bool, ancestors: [(offset: Int, element: FolderNode)]) -> some View {
        Menu {
            if includeRoot {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        navigationPath = []
                    }
                } label: {
                    Label("Music Folders", systemImage: "externaldrive.fill")
                }
            }
            ForEach(ancestors, id: \.element.id) { idx, node in
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        navigationPath = Array(navigationPath.prefix(idx + 1))
                    }
                } label: {
                    Label(node.name, systemImage: "folder.fill")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.08)))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Jump to parent folder")
    }

    // MARK: - Contents

    @ViewBuilder
    private var rootsContent: some View {
        let mode = libraryStore.presentationMode
        let zoom = libraryStore.libraryZoomScale

        if libraryStore.folderHierarchyRoots.isEmpty {
            if libraryStore.scanProgress.isScanning || libraryStore.isLoadingLibrary {
                loadingFolderState(message: "Indexing music folders...")
            } else {
                emptyMessageState(
                    symbol: "magnifyingglass",
                    title: "No Matching Tracks",
                    message: "No audio files matched your search."
                )
            }
        } else if mode.isGrid {
            let minCol = mode.gridMinimumWidth(for: zoom)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minCol, maximum: minCol + 60), spacing: 14)], spacing: 16) {
                ForEach(libraryStore.folderHierarchyRoots) { root in
                    CollectionGridCardView(
                        title: root.name,
                        subtitle: "\(root.totalTrackCount) tracks",
                        artworkKey: root.representativeArtworkKey,
                        fallbackSymbol: "folder.fill",
                        accentColor: accentColor,
                        canPlay: root.totalTrackCount > 0,
                        onOpen: {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                navigationPath = [root.fullPath]
                            }
                        },
                        onPlay: {
                            let tracks = libraryStore.collectAllTracks(in: root)
                            if let first = tracks.first {
                                playerStore.play(track: first, in: tracks)
                            }
                        }
                    )
                }
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 4 * zoom) {
                ForEach(libraryStore.folderHierarchyRoots) { root in
                    FolderRowCard(
                        node: root,
                        accentColor: accentColor,
                        zoomScale: min(1.65, zoom),
                        onOpen: {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                navigationPath = [root.fullPath]
                            }
                        },
                        onPlayFolder: {
                            let tracks = libraryStore.collectAllTracks(in: root)
                            if let first = tracks.first {
                                playerStore.play(track: first, in: tracks)
                            }
                        }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func nodeContent(node: FolderNode) -> some View {
        let mode = libraryStore.presentationMode
        let zoom = libraryStore.libraryZoomScale
        let minCol = mode.gridMinimumWidth(for: zoom)
        let gridColumns = [GridItem(.adaptive(minimum: minCol, maximum: minCol + 60), spacing: 14)]

        if !node.subfolders.isEmpty {
            Text("Folders")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 6)
                .padding(.top, 2)

            if mode.isGrid {
                LazyVGrid(columns: gridColumns, spacing: 16) {
                    ForEach(node.subfolders) { child in
                        CollectionGridCardView(
                            title: child.name,
                            subtitle: "\(child.totalTrackCount) tracks",
                            artworkKey: child.representativeArtworkKey,
                            fallbackSymbol: "folder.fill",
                            accentColor: accentColor,
                            canPlay: child.totalTrackCount > 0,
                            onOpen: {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    navigationPath.append(child.fullPath)
                                }
                            },
                            onPlay: {
                                let tracks = libraryStore.collectAllTracks(in: child)
                                if let first = tracks.first {
                                    playerStore.play(track: first, in: tracks)
                                }
                            }
                        )
                    }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 4 * zoom) {
                    ForEach(node.subfolders) { child in
                        FolderRowCard(
                            node: child,
                            accentColor: accentColor,
                            zoomScale: min(1.65, zoom),
                            onOpen: {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    navigationPath.append(child.fullPath)
                                }
                            },
                            onPlayFolder: {
                                let tracks = libraryStore.collectAllTracks(in: child)
                                if let first = tracks.first {
                                    playerStore.play(track: first, in: tracks)
                                }
                            }
                        )
                    }
                }
            }
        }

        if !node.directTracks.isEmpty {
            Text("Tracks (\(node.directTracks.count))")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 6)
                .padding(.top, node.subfolders.isEmpty ? 2 : 12)

            if mode.isGrid {
                LazyVGrid(columns: gridColumns, spacing: 16) {
                    ForEach(node.directTracks) { track in
                        TrackGridCardView(
                            track: track,
                            isCurrent: playerStore.currentTrack?.filePath == track.filePath,
                            isPlaying: playerStore.isPlaying,
                            accentColor: accentColor,
                            playlists: libraryStore.playlists,
                            onPlay: {
                                playerStore.play(track: track, in: node.directTracks)
                            },
                            onPlayNext: {
                                playerStore.enqueueNext(track)
                            },
                            onAddToPlaylist: { playlist in
                                libraryStore.addTracks([track], toPlaylist: playlist.id)
                            },
                            onCreatePlaylistWithTrack: {
                                libraryStore.promptCreatePlaylist(with: [track])
                            }
                        )
                    }
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 4 * zoom) {
                    ForEach(node.directTracks) { track in
                        TrackRowView(
                            track: track,
                            isCurrent: playerStore.currentTrack?.filePath == track.filePath,
                            isPlaying: playerStore.isPlaying,
                            showArtwork: true,
                            accentColor: accentColor,
                            zoomScale: zoom,
                            playlists: libraryStore.playlists,
                            onPlay: {
                                playerStore.play(track: track, in: node.directTracks)
                            },
                            onPlayNext: {
                                playerStore.enqueueNext(track)
                            },
                            onAddToPlaylist: { playlist in
                                libraryStore.addTracks([track], toPlaylist: playlist.id)
                            },
                            onCreatePlaylistWithTrack: {
                                libraryStore.promptCreatePlaylist(with: [track])
                            }
                        )
                    }
                }
            }
        }
    }

    // MARK: - Loading & Empty States

    private func loadingFolderState(message: String) -> some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
                .tint(accentColor)
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func emptyMessageState(
        symbol: String,
        title: String,
        message: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.secondary)

            Text(title)
                .font(.system(size: 14, weight: .semibold))

            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08), in: Capsule())
                    .buttonStyle(.plain)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
    }

    private var emptyFolderState: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(accentColor)

            Text("Add Your Music Folders")
                .font(.system(size: 20, weight: .bold, design: .rounded))

            Text("Select root folders containing FLAC, ALAC, OPUS, MP3, or WAV files.\nFolder permissions persist securely across app launches.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)

            Button {
                libraryStore.presentAddFolderPanel()
            } label: {
                Label("Choose Music Folder...", systemImage: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(accentColor, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}

private extension View {
    @ViewBuilder
    func `if`<Transformed: View>(_ condition: Bool, transform: (Self) -> Transformed) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }
}

private struct FolderRowCard: View {
    let node: FolderNode
    let accentColor: Color
    var zoomScale: CGFloat = 1.0
    let onOpen: () -> Void
    let onPlayFolder: () -> Void

    @State private var isHovering = false

    var body: some View {
        let iconSize = 42 * zoomScale
        HStack(spacing: 12 * zoomScale) {
            HStack(spacing: 12 * zoomScale) {
                ArtworkImageView(
                    artworkKey: node.representativeArtworkKey,
                    cornerRadius: min(14, 8 * zoomScale),
                    thumbnail: true,
                    fallbackSymbol: "folder.fill"
                )
                .frame(width: iconSize, height: iconSize)

                VStack(alignment: .leading, spacing: 3 * zoomScale) {
                    Text(node.name)
                        .font(.system(size: 13.5 * zoomScale, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 8) {
                        if !node.subfolders.isEmpty {
                            Label("\(node.subfolders.count) folders", systemImage: "folder")
                                .font(.system(size: 11 * zoomScale))
                                .foregroundStyle(.secondary)
                        }
                        Label("\(node.totalTrackCount) tracks", systemImage: "music.note")
                            .font(.system(size: 11 * zoomScale))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)

            if isHovering && node.totalTrackCount > 0 {
                Button(action: onPlayFolder) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 22 * min(1.3, zoomScale)))
                        .foregroundStyle(accentColor)
                }
                .buttonStyle(.plain)
                .help("Play folder")
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .onTapGesture(perform: onOpen)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7 * zoomScale)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isHovering ? Color.white.opacity(0.07) : Color.white.opacity(0.025))
        )
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
