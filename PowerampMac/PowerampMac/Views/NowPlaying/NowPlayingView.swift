//
//  NowPlayingView.swift
//  PowerampMac
//

import SwiftUI

struct NowPlayingView: View {
    @Bindable var playerStore: PlayerStore
    @Bindable var libraryStore: LibraryStore
    let isLibraryVisible: Bool
    let onToggleLibrary: () -> Void
    let onSelectFolderContext: ((String) -> Void)?

    @State private var showQueuePopover = false
    @State private var showLyrics = false
    @State private var showDSPConsole = false
    @State private var showMetadataEditor = false
    @State private var selectedDSPTab: DSPConsoleTab = .stereoOutput

    private var accentColor: Color {
        Color(hex: playerStore.currentPalette.accentHex)
    }

    var body: some View {
        GeometryReader { geo in
            Group {
                if let track = playerStore.currentTrack {
                    if showDSPConsole {
                        PowerampDSPConsoleView(
                            playerStore: playerStore,
                            track: track,
                            isLibraryVisible: isLibraryVisible,
                            accentColor: accentColor,
                            selectedTab: $selectedDSPTab,
                            onReturnToAlbumArt: {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                    showLyrics = false
                                    showDSPConsole = false
                                }
                            }
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.985)))
                    } else {
                        playerContent(for: track, size: geo.size)
                            .transition(.opacity)
                    }
                } else {
                    emptyState(size: geo.size)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: showDSPConsole)
        }
        .background {
            if showDSPConsole && playerStore.currentTrack != nil {
                PowerampConsolePalette.consoleBackground
            } else {
                DynamicArtworkBackground(
                    artwork: playerStore.currentArtwork,
                    palette: playerStore.currentPalette
                )
            }
        }
        .clipped()
    }

    // MARK: - Active Player Content

    private func playerContent(for track: TrackItem, size: CGSize) -> some View {
        let isCompactHeight = size.height < 600
        let isUltraCompactHeight = size.height < 470
        let isCompactWidth = size.width < 390
        let horizontalPad: CGFloat = isCompactWidth ? 16 : 24

        let showVolumeStrip = size.height >= 420
        let waveBarHeight: CGFloat = min(96, max(48, size.height * 0.11))
        let reservedHeight: CGFloat = (isUltraCompactHeight ? 245 : (isCompactHeight ? 285 : 340)) + (showVolumeStrip ? 36 : 0) + max(0, waveBarHeight - 44)
        let maxArtHeight = max(84, size.height - reservedHeight)
        let maxArtWidth = max(84, size.width - (horizontalPad * 2))
        let artworkSide = min(380, min(maxArtWidth, maxArtHeight))
        let playButtonSize: CGFloat = isUltraCompactHeight ? 48 : (isCompactHeight ? 54 : 62)

        return VStack(spacing: 0) {
            // Top bar: sidebar toggle + folder pill + M/S DSP pill + playlist + lyrics + queue
            HStack(spacing: 8) {
                Button(action: onToggleLibrary) {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.10), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .layoutPriority(2)
                .help(isLibraryVisible ? "Hide Library (Focus Player)" : "Show Library")

                Button {
                    let folderPath = (track.filePath as NSString).deletingLastPathComponent
                    onSelectFolderContext?(folderPath)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(accentColor)
                            .fixedSize()
                        Text(track.folderName)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.10), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .frame(maxWidth: isCompactWidth ? 140 : 185, alignment: .leading)
                .layoutPriority(0)
                .help("Open folder in library")

                Spacer(minLength: 4)

                Button {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                        showDSPConsole = true
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.vertical.3")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(playerStore.isAnyDSPActive ? accentColor : .white.opacity(0.75))
                        if !isCompactWidth {
                            Text("DSP")
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .tracking(0.4)
                        }
                        if playerStore.isAnyDSPActive {
                            Circle()
                                .fill(accentColor)
                                .frame(width: 5, height: 5)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        playerStore.isAnyDSPActive ? accentColor.opacity(0.22) : Color.white.opacity(0.10),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            playerStore.isAnyDSPActive ? accentColor.opacity(0.50) : Color.white.opacity(0.14),
                            lineWidth: 0.75
                        )
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .layoutPriority(2)
                .onRightClick {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        playerStore.stereoWidthBypassed.toggle()
                    }
                }
                .help("Open Poweramp DSP Console · Right-click to toggle M/S Bypass")

                Menu {
                    Button("New Playlist...") {
                        libraryStore.promptCreatePlaylist(with: [track])
                    }
                    if !libraryStore.playlists.isEmpty {
                        Divider()
                        ForEach(libraryStore.playlists) { playlist in
                            Button(playlist.name) {
                                libraryStore.addTracks([track], toPlaylist: playlist.id)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "text.badge.plus")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.10), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .layoutPriority(2)
                .help("Add current track to playlist")

                Button {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
                        showLyrics.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "text.quote")
                            .font(.system(size: 12, weight: .semibold))
                        if !playerStore.currentLyrics.isEmpty && !isCompactWidth {
                            Circle()
                                .fill(accentColor)
                                .frame(width: 5, height: 5)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        (showLyrics ? accentColor.opacity(0.28) : Color.white.opacity(0.10)),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            showLyrics ? accentColor.opacity(0.55) : Color.white.opacity(0.14),
                            lineWidth: 0.75
                        )
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .layoutPriority(2)
                .keyboardShortcut("l", modifiers: .command)
                .help(showLyrics ? "Show Album Art (⌘L)" : "Show Synced Lyrics (⌘L or Swipe ↑ on Art)")

                Button {
                    showQueuePopover.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 12, weight: .semibold))
                        if let idx = playerStore.currentIndex {
                            Text("\(idx + 1)/\(playerStore.queue.count)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.10), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .fixedSize()
                .layoutPriority(2)
                .popover(isPresented: $showQueuePopover, arrowEdge: .bottom) {
                    QueuePopoverView(playerStore: playerStore)
                }
            }
            .foregroundStyle(.white)
            .padding(.leading, isLibraryVisible ? horizontalPad : 82)
            .padding(.trailing, horizontalPad)
            .padding(.top, isCompactHeight ? 10 : 14)

            if showLyrics {
                SyncedLyricsView(
                    track: track,
                    lyrics: playerStore.currentLyrics,
                    lyricsSource: playerStore.currentLyricsSource,
                    showSourceBadge: playerStore.showLyricsSourceBadge,
                    activeLineIndex: playerStore.activeLyricIndex,
                    accentColor: accentColor,
                    fontScale: $playerStore.lyricsFontScale,
                    lrclibCandidates: playerStore.lrclibCandidates,
                    isSearchingLRCLIB: playerStore.isSearchingLRCLIB,
                    lrclibErrorMessage: playerStore.lrclibErrorMessage,
                    hasActiveLRCLIBRecord: playerStore.activeLRCLIBRecord != nil,
                    lastSavedLRCLIBPath: playerStore.lastSavedLRCLIBPath,
                    onSearchLRCLIB: { manualQuery in
                        playerStore.searchOnlineLyrics(for: track, manualQuery: manualQuery)
                    },
                    onSelectLRCLIBRecord: { record in
                        playerStore.applyLRCLIBRecord(record)
                    },
                    onSaveLRCLIBToSidecar: {
                        playerStore.saveActiveLRCLIBToSidecar()
                    },
                    onInjectLRCLIBToContainer: {
                        playerStore.injectActiveLRCLIBIntoContainer()
                    },
                    onSeekToTime: { target in
                        playerStore.seek(to: target)
                    },
                    onDismiss: {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
                            showLyrics = false
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, 6)
                .transition(.asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .move(edge: .bottom).combined(with: .opacity)
                ))
            } else {
                Spacer(minLength: isCompactHeight ? 6 : 12)

                // Center Swipeable Artwork Deck (←/→ skip track, ↑ open lyrics, double right-click for Metadata Editor)
                SwipeableArtworkDeck(
                    currentArtwork: playerStore.currentArtwork,
                    previousArtwork: playerStore.previousArtwork,
                    nextArtwork: playerStore.nextArtwork,
                    trackID: track.filePath,
                    isPlaying: playerStore.isPlaying,
                    accentHex: playerStore.currentPalette.accentHex,
                    canGoPrevious: playerStore.previousTrack != nil || playerStore.currentTime > 3.0,
                    canGoNext: playerStore.nextTrack != nil,
                    hasSyncedLyrics: !playerStore.currentLyrics.isEmpty,
                    onSkipNext: { playerStore.skipToNext() },
                    onSkipPrevious: { playerStore.skipToPrevious(forcePrevious: true) },
                    onSwipeUpForLyrics: {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.84)) {
                            showLyrics = true
                        }
                    }
                )
                .frame(width: artworkSide, height: artworkSide)
                .onDoubleRightClick {
                    showMetadataEditor = true
                }
                .help("Double right-click to view/edit file metadata & inject lyrics")
                .transition(.scale(scale: 0.94).combined(with: .opacity))
                .sheet(isPresented: $showMetadataEditor) {
                    MetadataEditorSheet(
                        track: track,
                        loadedLyricsText: playerStore.loadedLyricsTextForInjection,
                        onSaved: {
                            playerStore.reloadLyricsForCurrentTrack()
                        }
                    )
                }

                Spacer(minLength: isCompactHeight ? 8 : 16)

                // Track Metadata & Audiophile Format Badge
                VStack(spacing: isCompactHeight ? 3 : 6) {
                    MarqueeTitleText(
                        text: track.title,
                        font: .system(size: isCompactHeight ? 18 : 22, weight: .bold, design: .rounded)
                    )

                    Text("\(track.effectiveArtist)  •  \(track.effectiveAlbum)")
                        .font(.system(size: isCompactHeight ? 12.5 : 13.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.74))
                        .lineLimit(1)
                        .truncationMode(.tail)

                    HStack(spacing: 8) {
                        FormatBadgeView(text: track.formatBadgeText, isHiRes: track.isHiRes)

                        if track.trackNumber > 0 {
                            Text("Track \(track.trackNumber)")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                    .padding(.top, isCompactHeight ? 2 : 4)
                }
                .padding(.horizontal, horizontalPad)
                .transition(.opacity)
            }

            // Poweramp Interactive Wave Seekbar
            PowerampWaveSeekbar(
                peaks: playerStore.currentWaveformPeaks,
                currentTime: playerStore.currentTime,
                duration: playerStore.duration,
                accentColor: accentColor,
                isEnabled: true,
                barHeight: waveBarHeight,
                isScrubbing: $playerStore.isScrubbing,
                scrubbingPreviewTime: $playerStore.scrubbingPreviewTime,
                onSeek: { target in
                    playerStore.seek(to: target)
                }
            )
            .padding(.horizontal, horizontalPad)
            .padding(.top, isCompactHeight ? 4 : 8)

            // Transport Controls
            HStack(spacing: isCompactWidth ? 16 : 24) {
                Button {
                    playerStore.toggleShuffle()
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(playerStore.isShuffled ? accentColor : .white.opacity(0.58))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .help("Shuffle")

                Button {
                    playerStore.skipToPrevious()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: isCompactHeight ? 19 : 22, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.leftArrow, modifiers: .command)

                Button {
                    playerStore.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(accentColor)
                            .frame(width: playButtonSize, height: playButtonSize)
                            .shadow(color: accentColor.opacity(0.48), radius: 14, y: 5)

                        Image(systemName: playerStore.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: playButtonSize * 0.39, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: playerStore.isPlaying ? 0 : 2)
                    }
                }
                .buttonStyle(.plain)

                Button {
                    playerStore.skipToNext()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: isCompactHeight ? 19 : 22, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.rightArrow, modifiers: .command)

                Button {
                    playerStore.cycleRepeatMode()
                } label: {
                    Image(systemName: playerStore.repeatMode.systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(playerStore.repeatMode == .off ? .white.opacity(0.58) : accentColor)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .help(playerStore.repeatMode.label)
            }
            .padding(.top, isCompactHeight ? 8 : 14)

            // Volume Strip
            if showVolumeStrip {
                HStack(spacing: 10) {
                    Button {
                        playerStore.volume = playerStore.volume > 0 ? 0 : 1.0
                    } label: {
                        Image(systemName: playerStore.volume == 0 ? "speaker.slash.fill" : (playerStore.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill"))
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.68))
                            .frame(width: 20)
                    }
                    .buttonStyle(.plain)

                    Slider(
                        value: Binding(
                            get: { Double(playerStore.volume) },
                            set: { playerStore.volume = Float($0) }
                        ),
                        in: 0...1
                    )
                    .tint(accentColor)
                    .frame(maxWidth: 180)

                    Text("\(Int((playerStore.volume * 100).rounded()))%")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.52))
                        .frame(width: 36, alignment: .trailing)
                }
                .padding(.top, isCompactHeight ? 8 : 12)
                .padding(.bottom, isCompactHeight ? 12 : 20)
            } else {
                Spacer(minLength: 10)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: - Empty State

    private func emptyState(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.08))
                        .frame(width: min(110, max(64, size.height * 0.18)), height: min(110, max(64, size.height * 0.18)))
                    Image(systemName: "waveform")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(.white.opacity(0.55))
                }

                Text("Ready to Play")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)

                Text("Pick any folder, album, or track from the library.\nSwipe horizontally on the album art to skip, or swipe up for synced lyrics.")
                    .font(.system(size: 13))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.horizontal, 28)
            }
            .frame(width: size.width, height: size.height)

            Button(action: onToggleLibrary) {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.10), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .padding(.leading, isLibraryVisible ? 20 : 82)
            .padding(.top, 14)
            .help(isLibraryVisible ? "Hide Library (Focus Player)" : "Show Library")
        }
    }
}

private struct QueuePopoverView: View {
    @Bindable var playerStore: PlayerStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Up Next")
                    .font(.headline)
                Spacer()
                Text("\(playerStore.queue.count) tracks")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ScrollViewReader { proxy in
                List {
                    ForEach(Array(playerStore.queue.enumerated()), id: \.offset) { index, item in
                        let isCurrent = index == playerStore.currentIndex
                        Button {
                            playerStore.playAtQueueIndex(index)
                        } label: {
                            HStack(spacing: 10) {
                                ArtworkImageView(artworkKey: item.artworkKey, cornerRadius: 6, thumbnail: true)
                                    .frame(width: 34, height: 34)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.system(size: 12.5, weight: isCurrent ? .bold : .medium))
                                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                                        .lineLimit(1)
                                    Text(item.effectiveArtist)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                if isCurrent {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color.accentColor)
                                } else {
                                    Text(item.formattedDuration)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(index)
                    }
                }
                .listStyle(.plain)
                .onAppear {
                    if let idx = playerStore.currentIndex {
                        proxy.scrollTo(idx, anchor: .center)
                    }
                }
            }
        }
        .frame(width: 340, height: 400)
    }
}

private struct MarqueeTitleText: View {
    let text: String
    let font: Font

    @State private var containerWidth: CGFloat = 0
    @State private var textWidth: CGFloat = 0
    @State private var scrollOffset: CGFloat = 0

    private var overflow: CGFloat {
        max(0, textWidth - containerWidth)
    }

    var body: some View {
        let shouldScroll = containerWidth > 0 && overflow > 2

        GeometryReader { geo in
            let viewWidth = geo.size.width

            Group {
                if shouldScroll {
                    Text(text)
                        .font(font)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .offset(x: scrollOffset)
                        .frame(width: viewWidth, height: geo.size.height, alignment: .leading)
                        .clipped()
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.0),
                                    .init(color: .black, location: 0.03),
                                    .init(color: .black, location: 0.97),
                                    .init(color: .clear, location: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                } else {
                    Text(text)
                        .font(font)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(width: viewWidth, height: geo.size.height, alignment: .center)
                }
            }
            .onAppear { containerWidth = viewWidth }
            .onChange(of: viewWidth) { _, newWidth in
                containerWidth = newWidth
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 28)
        .clipped()
        .background(
            Text(text)
                .font(font)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .hidden()
                .background(
                    GeometryReader { measureGeo in
                        Color.clear
                            .onAppear { textWidth = measureGeo.size.width }
                            .onChange(of: measureGeo.size.width) { _, newWidth in
                                textWidth = newWidth
                            }
                            .onChange(of: text) { _, _ in
                                scrollOffset = 0
                            }
                    }
                )
        )
        .task(id: "\(text)|\(Int(containerWidth.rounded()))|\(Int(textWidth.rounded()))") {
            scrollOffset = 0
            guard containerWidth > 0 && overflow > 2 else { return }

            let targetOffset = -overflow - 2
            let scrollDuration = max(2.2, min(7.0, Double(overflow) / 36.0))

            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(6.0))
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: scrollDuration)) {
                    scrollOffset = targetOffset
                }
                try? await Task.sleep(for: .seconds(scrollDuration + 2.5))
                guard !Task.isCancelled else { break }

                withAnimation(.easeInOut(duration: scrollDuration)) {
                    scrollOffset = 0
                }
                try? await Task.sleep(for: .seconds(scrollDuration))
            }
        }
    }
}
