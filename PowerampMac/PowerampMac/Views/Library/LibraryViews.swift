//
//  LibraryViews.swift
//  PowerampMac
//

import SwiftUI

// MARK: - Flat Folders View

struct FlatFoldersView: View {
    @Bindable var libraryStore: LibraryStore
    @Bindable var playerStore: PlayerStore
    @State private var selectedFolder: FlatFolderGroup?

    private var accentColor: Color {
        Color(hex: playerStore.currentPalette.accentHex)
    }

    var body: some View {
        let zoom = libraryStore.libraryZoomScale
        let mode = libraryStore.presentationMode
        let minCol = mode.gridMinimumWidth(for: zoom)
        let gridColumns = [GridItem(.adaptive(minimum: minCol, maximum: minCol + 60), spacing: 14)]

        if let folder = selectedFolder,
           let liveFolder = libraryStore.flatFolders.first(where: { $0.id == folder.id }) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Button {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                            selectedFolder = nil
                        }
                    } label: {
                        Label("All Folders", systemImage: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Menu {
                        Button("New Playlist...") {
                            libraryStore.promptCreatePlaylist(with: liveFolder.tracks)
                        }
                        if !libraryStore.playlists.isEmpty {
                            Divider()
                            ForEach(libraryStore.playlists) { playlist in
                                Button(playlist.name) {
                                    libraryStore.addTracks(liveFolder.tracks, toPlaylist: playlist.id)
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
                        if let first = liveFolder.tracks.first {
                            playerStore.play(track: first, in: liveFolder.tracks)
                        }
                    } label: {
                        Label("Play Folder", systemImage: "play.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(accentColor, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .layoutPriority(2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider().opacity(0.35)

                ScrollView {
                    VStack(alignment: .leading, spacing: 4 * min(1.5, zoom)) {
                        HStack(spacing: 14) {
                            ArtworkImageView(artworkKey: liveFolder.artworkKey, cornerRadius: 12, thumbnail: false, fallbackSymbol: "folder.fill")
                                .frame(width: 72 * min(1.3, zoom), height: 72 * min(1.3, zoom))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(liveFolder.folderName)
                                    .font(.system(size: 18 * min(1.25, zoom), weight: .bold))
                                Text("\(liveFolder.parentHint)  •  \(liveFolder.tracks.count) tracks")
                                    .font(.system(size: 12 * min(1.2, zoom)))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.bottom, 10)

                        if mode.isGrid {
                            LazyVGrid(columns: gridColumns, spacing: 16) {
                                ForEach(liveFolder.tracks) { track in
                                    TrackGridCardView(
                                        track: track,
                                        isCurrent: playerStore.currentTrack?.filePath == track.filePath,
                                        isPlaying: playerStore.isPlaying,
                                        accentColor: accentColor,
                                        playlists: libraryStore.playlists,
                                        onPlay: { playerStore.play(track: track, in: liveFolder.tracks) },
                                        onPlayNext: { playerStore.enqueueNext(track) },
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
                            ForEach(liveFolder.tracks) { track in
                                TrackRowView(
                                    track: track,
                                    isCurrent: playerStore.currentTrack?.filePath == track.filePath,
                                    isPlaying: playerStore.isPlaying,
                                    showArtwork: false,
                                    accentColor: accentColor,
                                    zoomScale: zoom,
                                    playlists: libraryStore.playlists,
                                    onPlay: { playerStore.play(track: track, in: liveFolder.tracks) },
                                    onPlayNext: { playerStore.enqueueNext(track) },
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
                    .padding(14)
                }
            }
            .swipeBackGesture(enabled: true) {
                selectedFolder = nil
            }
        } else {
            ScrollView {
                if mode.isGrid {
                    LazyVGrid(columns: gridColumns, spacing: 16) {
                        ForEach(libraryStore.flatFolders) { group in
                            CollectionGridCardView(
                                title: group.folderName,
                                subtitle: "\(group.parentHint)  •  \(group.tracks.count) tracks",
                                artworkKey: group.artworkKey,
                                fallbackSymbol: "folder.fill",
                                accentColor: accentColor,
                                onOpen: {
                                    withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                                        selectedFolder = group
                                    }
                                },
                                onPlay: {
                                    if let first = group.tracks.first {
                                        playerStore.play(track: first, in: group.tracks)
                                    }
                                }
                            )
                        }
                    }
                    .padding(14)
                } else {
                    let s = min(1.65, zoom)
                    LazyVStack(spacing: 4 * s) {
                        ForEach(libraryStore.flatFolders) { group in
                            HStack(spacing: 12 * s) {
                                HStack(spacing: 12 * s) {
                                    ArtworkImageView(
                                        artworkKey: group.artworkKey,
                                        cornerRadius: min(14, 8 * s),
                                        thumbnail: true,
                                        fallbackSymbol: "folder.fill"
                                    )
                                    .frame(width: 42 * s, height: 42 * s)

                                    VStack(alignment: .leading, spacing: 2 * s) {
                                        Text(group.folderName)
                                            .font(.system(size: 13.5 * min(1.3, s), weight: .semibold))
                                            .lineLimit(1)
                                        Text("\(group.parentHint)  •  \(group.tracks.count) tracks")
                                            .font(.system(size: 11 * min(1.2, s)))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                                        selectedFolder = group
                                    }
                                }

                                Button {
                                    if let first = group.tracks.first {
                                        playerStore.play(track: first, in: group.tracks)
                                    }
                                } label: {
                                    Image(systemName: "play.circle.fill")
                                        .font(.system(size: 20 * min(1.3, s)))
                                        .foregroundStyle(accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7 * s)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.03)))
                        }
                    }
                    .padding(14)
                }
            }
        }
    }
}

// MARK: - Albums View (Smooth List ↔ Grid)

struct AlbumsGridView: View {
    @Bindable var libraryStore: LibraryStore
    @Bindable var playerStore: PlayerStore
    @State private var selectedAlbum: AlbumGroup?

    private var accentColor: Color {
        Color(hex: playerStore.currentPalette.accentHex)
    }

    var body: some View {
        let zoom = libraryStore.libraryZoomScale
        let mode = libraryStore.presentationMode
        // Albums naturally default to Grid at 1.0 unless user zooms down to Compact/Large List or picks List!
        let minCol = mode.isGrid ? mode.gridMinimumWidth(for: zoom) : 155 * min(1.3, zoom)
        let columns = [
            GridItem(.adaptive(minimum: minCol, maximum: minCol + 60), spacing: 16)
        ]

        if let album = selectedAlbum,
           let liveAlbum = libraryStore.albums.first(where: { $0.id == album.id }) {
            albumDetail(album: liveAlbum, zoom: zoom, mode: mode, gridColumns: columns)
                .swipeBackGesture(enabled: true) {
                    selectedAlbum = nil
                }
        } else {
            ScrollView {
                if mode == .compactList {
                    let s = min(1.65, zoom)
                    LazyVStack(spacing: 4 * s) {
                        ForEach(libraryStore.albums) { album in
                            albumListRow(album: album, scale: s)
                        }
                    }
                    .padding(14)
                } else {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(libraryStore.albums) { album in
                            CollectionGridCardView(
                                title: album.title,
                                subtitle: album.albumArtist,
                                artworkKey: album.artworkKey,
                                fallbackSymbol: "opticaldisc",
                                badgeText: album.bestFormatBadge,
                                isHiRes: album.isHiRes,
                                accentColor: accentColor,
                                onOpen: {
                                    withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                                        selectedAlbum = album
                                    }
                                },
                                onPlay: {
                                    if let first = album.tracks.first {
                                        playerStore.play(track: first, in: album.tracks)
                                    }
                                }
                            )
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func albumListRow(album: AlbumGroup, scale s: CGFloat) -> some View {
        HStack(spacing: 12 * s) {
            HStack(spacing: 12 * s) {
                ArtworkImageView(artworkKey: album.artworkKey, cornerRadius: 8, thumbnail: true)
                    .frame(width: 44 * s, height: 44 * s)
                VStack(alignment: .leading, spacing: 2 * s) {
                    Text(album.title)
                        .font(.system(size: 13.5 * min(1.3, s), weight: .semibold))
                        .lineLimit(1)
                    Text("\(album.albumArtist)  •  \(album.tracks.count) tracks")
                        .font(.system(size: 11 * min(1.2, s)))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let badge = album.bestFormatBadge {
                    FormatBadgeView(text: badge, isHiRes: album.isHiRes, compact: true)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                    selectedAlbum = album
                }
            }

            Button {
                if let first = album.tracks.first {
                    playerStore.play(track: first, in: album.tracks)
                }
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 20 * min(1.3, s)))
                    .foregroundStyle(accentColor)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6 * s)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.03)))
    }

    private func albumDetail(album: AlbumGroup, zoom: CGFloat, mode: LibraryPresentationMode, gridColumns: [GridItem]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                        selectedAlbum = nil
                    }
                } label: {
                    Label("Albums", systemImage: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.plain)

                Spacer()

                Menu {
                    Button("New Playlist...") {
                        libraryStore.promptCreatePlaylist(with: album.tracks)
                    }
                    if !libraryStore.playlists.isEmpty {
                        Divider()
                        ForEach(libraryStore.playlists) { playlist in
                            Button(playlist.name) {
                                libraryStore.addTracks(album.tracks, toPlaylist: playlist.id)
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
                .help("Add album to playlist")

                Button {
                    if let first = album.tracks.first {
                        playerStore.play(track: first, in: album.tracks)
                    }
                } label: {
                    Label("Play Album", systemImage: "play.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(accentColor, in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider().opacity(0.35)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4 * min(1.5, zoom)) {
                    HStack(spacing: 16) {
                        ArtworkImageView(artworkKey: album.artworkKey, cornerRadius: 12, thumbnail: false)
                            .frame(width: 100 * min(1.3, zoom), height: 100 * min(1.3, zoom))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(album.title)
                                .font(.system(size: 19 * min(1.25, zoom), weight: .bold))
                            Text(album.albumArtist)
                                .font(.system(size: 13.5 * min(1.2, zoom)))
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                if album.year > 0 {
                                    Text("\(album.year)")
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Text("\(album.tracks.count) tracks")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                if let badge = album.bestFormatBadge {
                                    FormatBadgeView(text: badge, isHiRes: album.isHiRes, compact: true)
                                }
                            }
                            .padding(.top, 2)
                        }
                        Spacer()
                    }
                    .padding(.bottom, 12)

                    if mode.isGrid {
                        LazyVGrid(columns: gridColumns, spacing: 16) {
                            ForEach(album.tracks) { track in
                                TrackGridCardView(
                                    track: track,
                                    isCurrent: playerStore.currentTrack?.filePath == track.filePath,
                                    isPlaying: playerStore.isPlaying,
                                    accentColor: accentColor,
                                    playlists: libraryStore.playlists,
                                    onPlay: { playerStore.play(track: track, in: album.tracks) },
                                    onPlayNext: { playerStore.enqueueNext(track) },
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
                        ForEach(album.tracks) { track in
                            TrackRowView(
                                track: track,
                                isCurrent: playerStore.currentTrack?.filePath == track.filePath,
                                isPlaying: playerStore.isPlaying,
                                showArtwork: false,
                                accentColor: accentColor,
                                zoomScale: zoom,
                                playlists: libraryStore.playlists,
                                onPlay: { playerStore.play(track: track, in: album.tracks) },
                                onPlayNext: { playerStore.enqueueNext(track) },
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
                .padding(14)
            }
        }
    }
}

// MARK: - Artists List View

struct ArtistsListView: View {
    @Bindable var libraryStore: LibraryStore
    @Bindable var playerStore: PlayerStore
    @State private var selectedArtist: ArtistGroup?

    private var accentColor: Color {
        Color(hex: playerStore.currentPalette.accentHex)
    }

    var body: some View {
        let zoom = libraryStore.libraryZoomScale
        let mode = libraryStore.presentationMode
        let minCol = mode.gridMinimumWidth(for: zoom)
        let gridColumns = [GridItem(.adaptive(minimum: minCol, maximum: minCol + 60), spacing: 14)]

        if let artist = selectedArtist,
           let liveArtist = libraryStore.artists.first(where: { $0.id == artist.id }) {
            VStack(spacing: 0) {
                HStack {
                    Button {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                            selectedArtist = nil
                        }
                    } label: {
                        Label("Artists", systemImage: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        if let first = liveArtist.tracks.first {
                            playerStore.play(track: first, in: liveArtist.tracks)
                        }
                    } label: {
                        Label("Play All", systemImage: "play.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(accentColor, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .layoutPriority(2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                Divider().opacity(0.35)

                ScrollView {
                    VStack(alignment: .leading, spacing: 4 * min(1.5, zoom)) {
                        Text(liveArtist.name)
                            .font(.system(size: 20 * min(1.25, zoom), weight: .bold))
                            .padding(.bottom, 8)

                        if mode.isGrid {
                            LazyVGrid(columns: gridColumns, spacing: 16) {
                                ForEach(liveArtist.tracks) { track in
                                    TrackGridCardView(
                                        track: track,
                                        isCurrent: playerStore.currentTrack?.filePath == track.filePath,
                                        isPlaying: playerStore.isPlaying,
                                        accentColor: accentColor,
                                        playlists: libraryStore.playlists,
                                        onPlay: { playerStore.play(track: track, in: liveArtist.tracks) },
                                        onPlayNext: { playerStore.enqueueNext(track) },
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
                            ForEach(liveArtist.tracks) { track in
                                TrackRowView(
                                    track: track,
                                    isCurrent: playerStore.currentTrack?.filePath == track.filePath,
                                    isPlaying: playerStore.isPlaying,
                                    showArtwork: true,
                                    accentColor: accentColor,
                                    zoomScale: zoom,
                                    playlists: libraryStore.playlists,
                                    onPlay: { playerStore.play(track: track, in: liveArtist.tracks) },
                                    onPlayNext: { playerStore.enqueueNext(track) },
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
                    .padding(14)
                }
            }
            .swipeBackGesture(enabled: true) {
                selectedArtist = nil
            }
        } else {
            ScrollView {
                if mode.isGrid {
                    LazyVGrid(columns: gridColumns, spacing: 16) {
                        ForEach(libraryStore.artists) { artist in
                            CollectionGridCardView(
                                title: artist.name,
                                subtitle: "\(artist.albums.count) albums  •  \(artist.tracks.count) tracks",
                                artworkKey: artist.artworkKey,
                                fallbackSymbol: "music.mic",
                                accentColor: accentColor,
                                onOpen: {
                                    withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                                        selectedArtist = artist
                                    }
                                },
                                onPlay: {
                                    if let first = artist.tracks.first {
                                        playerStore.play(track: first, in: artist.tracks)
                                    }
                                }
                            )
                        }
                    }
                    .padding(14)
                } else {
                    let s = min(1.65, zoom)
                    LazyVStack(spacing: 4 * s) {
                        ForEach(libraryStore.artists) { artist in
                            Button {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                                    selectedArtist = artist
                                }
                            } label: {
                                HStack(spacing: 12 * s) {
                                    ArtworkImageView(
                                        artworkKey: artist.artworkKey,
                                        cornerRadius: 21 * s,
                                        thumbnail: true,
                                        fallbackSymbol: "music.mic"
                                    )
                                    .frame(width: 42 * s, height: 42 * s)

                                    VStack(alignment: .leading, spacing: 2 * s) {
                                        Text(artist.name)
                                            .font(.system(size: 13.5 * min(1.3, s), weight: .semibold))
                                            .lineLimit(1)
                                        Text("\(artist.albums.count) albums  •  \(artist.tracks.count) tracks")
                                            .font(.system(size: 11 * min(1.2, s)))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7 * s)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.03)))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                }
            }
        }
    }
}

// MARK: - All Songs View

struct AllSongsView: View {
    @Bindable var libraryStore: LibraryStore
    @Bindable var playerStore: PlayerStore

    private var accentColor: Color {
        Color(hex: playerStore.currentPalette.accentHex)
    }

    var body: some View {
        let zoom = libraryStore.libraryZoomScale
        let mode = libraryStore.presentationMode
        let minCol = mode.gridMinimumWidth(for: zoom)
        let gridColumns = [GridItem(.adaptive(minimum: minCol, maximum: minCol + 60), spacing: 14)]

        VStack(spacing: 0) {
            HStack {
                Text("\(libraryStore.filteredSongs.count) songs")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                if let first = libraryStore.filteredSongs.first {
                    Button {
                        playerStore.play(track: first, in: libraryStore.filteredSongs)
                    } label: {
                        Label("Play All", systemImage: "play.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(accentColor, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider().opacity(0.35)

            ScrollView {
                if mode.isGrid {
                    LazyVGrid(columns: gridColumns, spacing: 16) {
                        ForEach(libraryStore.filteredSongs) { track in
                            TrackGridCardView(
                                track: track,
                                isCurrent: playerStore.currentTrack?.filePath == track.filePath,
                                isPlaying: playerStore.isPlaying,
                                accentColor: accentColor,
                                playlists: libraryStore.playlists,
                                onPlay: {
                                    playerStore.play(track: track, in: libraryStore.filteredSongs)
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
                    .padding(14)
                } else {
                    LazyVStack(spacing: 3 * min(1.5, zoom)) {
                        ForEach(libraryStore.filteredSongs) { track in
                            TrackRowView(
                                track: track,
                                isCurrent: playerStore.currentTrack?.filePath == track.filePath,
                                isPlaying: playerStore.isPlaying,
                                showArtwork: true,
                                accentColor: accentColor,
                                zoomScale: zoom,
                                playlists: libraryStore.playlists,
                                onPlay: {
                                    playerStore.play(track: track, in: libraryStore.filteredSongs)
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
                    .padding(14)
                }
            }
        }
    }
}
