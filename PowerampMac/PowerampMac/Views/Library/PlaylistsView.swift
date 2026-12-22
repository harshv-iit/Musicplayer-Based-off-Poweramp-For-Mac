//
//  PlaylistsView.swift
//  PowerampMac
//

import SwiftUI

struct PlaylistsView: View {
    @Bindable var libraryStore: LibraryStore
    @Bindable var playerStore: PlayerStore
    @State private var selectedPlaylistID: UUID?
    @State private var renamingPlaylist: PlaylistItem?
    @State private var renameText: String = ""

    private var accentColor: Color {
        Color(hex: playerStore.currentPalette.accentHex)
    }

    private var filteredPlaylists: [PlaylistItem] {
        let query = libraryStore.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = query.isEmpty
            ? libraryStore.playlists
            : libraryStore.playlists.filter { $0.name.localizedCaseInsensitiveContains(query) }
        return libraryStore.sortedPlaylists(base)
    }

    var body: some View {
        if let selectedID = selectedPlaylistID,
           let playlist = libraryStore.playlists.first(where: { $0.id == selectedID }) {
            playlistDetail(playlist: playlist)
        } else {
            playlistsList
        }
    }

    private var playlistsList: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(filteredPlaylists.count) playlists")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    libraryStore.promptCreatePlaylist(with: [])
                } label: {
                    Label("New Playlist", systemImage: "plus")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(accentColor, in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider().opacity(0.35)

            if filteredPlaylists.isEmpty {
                emptyState
            } else {
                let zoom = libraryStore.libraryZoomScale
                let mode = libraryStore.presentationMode
                let minCol = mode.gridMinimumWidth(for: zoom)
                let gridColumns = [GridItem(.adaptive(minimum: minCol, maximum: minCol + 60), spacing: 14)]

                ScrollView {
                    if mode.isGrid {
                        LazyVGrid(columns: gridColumns, spacing: 16) {
                            ForEach(filteredPlaylists) { playlist in
                                let resolvedTracks = libraryStore.tracks(for: playlist)
                                CollectionGridCardView(
                                    title: playlist.name,
                                    subtitle: "\(resolvedTracks.count) tracks",
                                    artworkKey: resolvedTracks.compactMap(\.artworkKey).first,
                                    fallbackSymbol: "music.note.list",
                                    accentColor: accentColor,
                                    canPlay: !resolvedTracks.isEmpty,
                                    onOpen: {
                                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                                            selectedPlaylistID = playlist.id
                                        }
                                    },
                                    onPlay: {
                                        if let first = resolvedTracks.first {
                                            playerStore.play(track: first, in: resolvedTracks)
                                        }
                                    }
                                )
                            }
                        }
                        .padding(14)
                    } else {
                        LazyVStack(spacing: 5 * min(1.5, zoom)) {
                            ForEach(filteredPlaylists) { playlist in
                                let resolvedTracks = libraryStore.tracks(for: playlist)
                                PlaylistRowCard(
                                    playlist: playlist,
                                    resolvedTracks: resolvedTracks,
                                    accentColor: accentColor,
                                    zoomScale: min(1.65, zoom),
                                    onOpen: {
                                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                                            selectedPlaylistID = playlist.id
                                        }
                                    },
                                    onPlay: {
                                        if let first = resolvedTracks.first {
                                            playerStore.play(track: first, in: resolvedTracks)
                                        }
                                    },
                                    onRename: {
                                        renameText = playlist.name
                                        renamingPlaylist = playlist
                                    },
                                    onDelete: {
                                        libraryStore.deletePlaylist(id: playlist.id)
                                    }
                                )
                            }
                        }
                        .padding(14)
                    }
                }
            }
        }
        .sheet(item: $renamingPlaylist) { playlist in
            PlaylistNameSheet(
                title: "Rename Playlist",
                confirmLabel: "Save",
                initialName: playlist.name
            ) { newName in
                libraryStore.renamePlaylist(id: playlist.id, newName: newName)
            }
        }
    }

    private func playlistDetail(playlist: PlaylistItem) -> some View {
        let resolvedTracks = libraryStore.tracks(for: playlist)
        let totalDuration = resolvedTracks.reduce(0.0) { $0 + $1.duration }

        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    selectedPlaylistID = nil
                } label: {
                    Label("Playlists", systemImage: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    renameText = playlist.name
                    renamingPlaylist = playlist
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(6)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Rename playlist")

                if !resolvedTracks.isEmpty {
                    Button {
                        if let first = resolvedTracks.first {
                            playerStore.play(track: first, in: resolvedTracks)
                        }
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(accentColor, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().opacity(0.35)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4 * libraryStore.libraryZoomScale) {
                    HStack(spacing: 14) {
                        ArtworkImageView(
                            artworkKey: resolvedTracks.compactMap(\.artworkKey).first,
                            cornerRadius: 12,
                            thumbnail: false,
                            fallbackSymbol: "music.note.list"
                        )
                        .frame(width: 82 * min(1.3, libraryStore.libraryZoomScale), height: 82 * min(1.3, libraryStore.libraryZoomScale))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(playlist.name)
                                .font(.system(size: 19 * min(1.25, libraryStore.libraryZoomScale), weight: .bold))
                            Text("\(resolvedTracks.count) tracks  •  \(AudioFormatFormatter.durationString(seconds: totalDuration))")
                                .font(.system(size: 12 * min(1.2, libraryStore.libraryZoomScale)))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.bottom, 10)

                    if resolvedTracks.isEmpty {
                        Text("Right-click any song, album, or playing track and choose \"Add to Playlist\" to add tracks here.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 20)
                    } else if libraryStore.presentationMode.isGrid {
                        let minCol = libraryStore.presentationMode.gridMinimumWidth(for: libraryStore.libraryZoomScale)
                        let gridColumns = [GridItem(.adaptive(minimum: minCol, maximum: minCol + 60), spacing: 14)]
                        LazyVGrid(columns: gridColumns, spacing: 16) {
                            ForEach(Array(resolvedTracks.enumerated()), id: \.offset) { index, track in
                                TrackGridCardView(
                                    track: track,
                                    isCurrent: playerStore.currentTrack?.filePath == track.filePath,
                                    isPlaying: playerStore.isPlaying,
                                    accentColor: accentColor,
                                    playlists: libraryStore.playlists,
                                    onPlay: {
                                        playerStore.play(track: track, in: resolvedTracks)
                                    },
                                    onPlayNext: {
                                        playerStore.enqueueNext(track)
                                    },
                                    onAddToPlaylist: { target in
                                        libraryStore.addTracks([track], toPlaylist: target.id)
                                    },
                                    onCreatePlaylistWithTrack: {
                                        libraryStore.promptCreatePlaylist(with: [track])
                                    },
                                    onRemoveFromPlaylist: {
                                        libraryStore.removeTrack(at: index, fromPlaylist: playlist.id)
                                    }
                                )
                            }
                        }
                    } else {
                        ForEach(Array(resolvedTracks.enumerated()), id: \.offset) { index, track in
                            TrackRowView(
                                track: track,
                                isCurrent: playerStore.currentTrack?.filePath == track.filePath,
                                isPlaying: playerStore.isPlaying,
                                showArtwork: true,
                                accentColor: accentColor,
                                zoomScale: libraryStore.libraryZoomScale,
                                playlists: libraryStore.playlists,
                                onPlay: {
                                    playerStore.play(track: track, in: resolvedTracks)
                                },
                                onPlayNext: {
                                    playerStore.enqueueNext(track)
                                },
                                onAddToPlaylist: { target in
                                    libraryStore.addTracks([track], toPlaylist: target.id)
                                },
                                onCreatePlaylistWithTrack: {
                                    libraryStore.promptCreatePlaylist(with: [track])
                                },
                                onRemoveFromPlaylist: {
                                    libraryStore.removeTrack(at: index, fromPlaylist: playlist.id)
                                }
                            )
                        }
                    }
                }
                .padding(14)
            }
        }
        .swipeBackGesture(enabled: true) {
            selectedPlaylistID = nil
        }
        .sheet(item: $renamingPlaylist) { target in
            PlaylistNameSheet(
                title: "Rename Playlist",
                confirmLabel: "Save",
                initialName: target.name
            ) { newName in
                libraryStore.renamePlaylist(id: target.id, newName: newName)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "list.bullet.rectangle.portrait")
                .font(.system(size: 42, weight: .light))
                .foregroundStyle(accentColor)

            Text("No Playlists Yet")
                .font(.system(size: 18, weight: .bold, design: .rounded))

            Text("Create playlists stored privately inside the app without writing any files to your music folders.")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)

            Button {
                libraryStore.promptCreatePlaylist(with: [])
            } label: {
                Label("Create Playlist", systemImage: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(accentColor, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }
}

private struct PlaylistRowCard: View {
    let playlist: PlaylistItem
    let resolvedTracks: [TrackItem]
    let accentColor: Color
    var zoomScale: CGFloat = 1.0
    let onOpen: () -> Void
    let onPlay: () -> Void
    let onRename: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        let iconSize = 42 * zoomScale
        HStack(spacing: 12 * zoomScale) {
            HStack(spacing: 12 * zoomScale) {
                ArtworkImageView(
                    artworkKey: resolvedTracks.compactMap(\.artworkKey).first,
                    cornerRadius: min(14, 8 * zoomScale),
                    thumbnail: true,
                    fallbackSymbol: "music.note.list"
                )
                .frame(width: iconSize, height: iconSize)

                VStack(alignment: .leading, spacing: 2 * zoomScale) {
                    Text(playlist.name)
                        .font(.system(size: 13.5 * zoomScale, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    let totalDur = resolvedTracks.reduce(0.0) { $0 + $1.duration }
                    Text("\(resolvedTracks.count) tracks  •  \(AudioFormatFormatter.durationString(seconds: totalDur))")
                        .font(.system(size: 11 * zoomScale))
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)

            if isHovering && !resolvedTracks.isEmpty {
                Button(action: onPlay) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 22 * min(1.3, zoomScale)))
                        .foregroundStyle(accentColor)
                }
                .buttonStyle(.plain)
                .help("Play playlist")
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
        .contextMenu {
            if !resolvedTracks.isEmpty {
                Button("Play Playlist", action: onPlay)
                Divider()
            }
            Button("Rename...", action: onRename)
            Button("Delete Playlist", role: .destructive, action: onDelete)
        }
    }
}

struct PlaylistNameSheet: View {
    let title: String
    let confirmLabel: String
    let initialName: String
    let onConfirm: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var nameText: String = ""
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)

            TextField("Playlist name", text: $nameText)
                .textFieldStyle(.roundedBorder)
                .focused($isFieldFocused)
                .onSubmit {
                    submit()
                }

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(confirmLabel) {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .disabled(nameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 320)
        .onAppear {
            nameText = initialName
            isFieldFocused = true
        }
    }

    private func submit() {
        let trimmed = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onConfirm(trimmed)
        dismiss()
    }
}
