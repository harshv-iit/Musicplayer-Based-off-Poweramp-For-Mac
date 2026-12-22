//
//  SyncedLyricsView.swift
//  PowerampMac
//

import SwiftUI

struct SyncedLyricsView: View {
    let track: TrackItem
    let lyrics: [LyricLine]
    var lyricsSource: LyricsSource = .none
    var showSourceBadge: Bool = true
    let activeLineIndex: Int?
    let accentColor: Color
    @Binding var fontScale: CGFloat
    var lrclibCandidates: [LRCLIBRecord] = []
    var isSearchingLRCLIB: Bool = false
    var lrclibErrorMessage: String? = nil
    var hasActiveLRCLIBRecord: Bool = false
    var lastSavedLRCLIBPath: String? = nil
    var onSearchLRCLIB: ((String?) -> Void)? = nil
    var onSelectLRCLIBRecord: ((LRCLIBRecord) -> Void)? = nil
    var onSaveLRCLIBToSidecar: (() -> Void)? = nil
    var onInjectLRCLIBToContainer: (() -> Void)? = nil
    let onSeekToTime: (Double) -> Void
    let onDismiss: () -> Void

    @State private var userScrolledRecently = false
    @State private var autoScrollResumeTask: Task<Void, Never>?
    @State private var dismissDragOffset: CGFloat = 0
    @State private var manualQueryText = ""

    var body: some View {
        VStack(spacing: 0) {
            // Drag / swipe-down handle header to smoothly return to Album Art
            VStack(spacing: 6) {
                Capsule()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 38, height: 4)
                    .padding(.top, 6)

                HStack(spacing: 12) {
                    ArtworkImageView(artworkKey: track.artworkKey, cornerRadius: 8, thumbnail: true)
                        .frame(width: 44, height: 44)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.system(size: 15, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Text(track.effectiveArtist)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.white.opacity(0.72))
                                .lineLimit(1)

                            FormatBadgeView(text: track.shortFormatBadge, isHiRes: track.isHiRes, compact: true)

                            if showSourceBadge, let badge = lyricsSource.badgeText, !lyrics.isEmpty {
                                let badgeColor: Color = switch lyricsSource {
                                case .embedded: accentColor
                                case .online: PowerampConsolePalette.arcCyan
                                default: .white
                                }
                                Text(badge)
                                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.white.opacity(lyricsSource == .embedded || lyricsSource == .online ? 0.88 : 0.62))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule().fill(
                                            lyricsSource == .embedded || lyricsSource == .online
                                                ? badgeColor.opacity(0.24)
                                                : Color.white.opacity(0.10)
                                        )
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            lyricsSource == .embedded || lyricsSource == .online
                                                ? badgeColor.opacity(0.48)
                                                : Color.white.opacity(0.16),
                                            lineWidth: 0.6
                                        )
                                    )
                            }
                        }
                    }

                    Spacer()

                    if lyricsSource == .online && hasActiveLRCLIBRecord {
                        if AudioMetadataEditor.canInjectLyrics(for: track.url), let onInject = onInjectLRCLIBToContainer {
                            Button(action: onInject) {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.down.circle")
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text("Inject")
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(PowerampConsolePalette.arcGreen.opacity(0.24), in: Capsule())
                                .overlay(Capsule().strokeBorder(PowerampConsolePalette.arcGreen.opacity(0.5), lineWidth: 0.75))
                            }
                            .buttonStyle(.plain)
                            .help("Embed these lyrics directly inside the audio file container")
                        }
                        if let onSave = onSaveLRCLIBToSidecar {
                            Button(action: onSave) {
                                HStack(spacing: 4) {
                                    Image(systemName: "square.and.arrow.down")
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text("Save .lrc")
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(PowerampConsolePalette.arcCyan.opacity(0.24), in: Capsule())
                                .overlay(Capsule().strokeBorder(PowerampConsolePalette.arcCyan.opacity(0.5), lineWidth: 0.75))
                            }
                            .buttonStyle(.plain)
                            .help("Save these synced lyrics as a sidecar .lrc file next to the audio file")
                        }
                    } else if let savedName = lastSavedLRCLIBPath {
                        Text("Saved \(savedName)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(PowerampConsolePalette.arcGreen)
                            .lineLimit(1)
                    }

                    if userScrolledRecently && activeLineIndex != nil {
                        Button("Re-sync") {
                            userScrolledRecently = false
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(accentColor.opacity(0.28), in: Capsule())
                        .overlay(Capsule().strokeBorder(accentColor.opacity(0.5), lineWidth: 0.75))
                        .foregroundStyle(.white)
                        .buttonStyle(.plain)
                    }

                    Button(action: onDismiss) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11, weight: .bold))
                            Text("Art")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.white.opacity(0.10), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .help("Return to album art (Swipe down or ⌘L)")
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }
            .contentShape(Rectangle())
            .overlay {
                TrackpadSwipeRepresentable(
                    onVerticalChanged: { deltaY in
                        if deltaY > 0 {
                            dismissDragOffset = min(140, deltaY)
                        }
                    },
                    onVerticalEnded: { totalY, velocity in
                        if totalY > 55 || totalY + velocity * 0.14 > 95 {
                            dismissDragOffset = 0
                            onDismiss()
                        } else {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                                dismissDragOffset = 0
                            }
                        }
                    }
                )
            }
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        if value.translation.height > 0 {
                            dismissDragOffset = min(140, value.translation.height)
                        }
                    }
                    .onEnded { value in
                        let projected = value.translation.height + (value.predictedEndTranslation.height - value.translation.height) * 0.14
                        if value.translation.height > 55 || projected > 95 {
                            dismissDragOffset = 0
                            onDismiss()
                        } else {
                            withAnimation(.spring(response: 0.32, dampingFraction: 0.8)) {
                                dismissDragOffset = 0
                            }
                        }
                    }
            )

            Divider().opacity(0.18)

            if lyrics.isEmpty {
                emptyLyricsView
            } else {
                lyricsScrollView
                    .overlay {
                        TrackpadSwipeRepresentable(
                            onMagnifyChanged: { delta in
                                withAnimation(.interactiveSpring(response: 0.15, dampingFraction: 0.9)) {
                                    fontScale = min(1.85, max(0.75, fontScale * (1.0 + delta)))
                                }
                            }
                        )
                    }
            }
        }
        .offset(y: dismissDragOffset * 0.45)
        .opacity(Double(1.0 - min(0.45, dismissDragOffset / 240.0)))
    }

    private var lyricsScrollView: some View {
        GeometryReader { geo in
            let verticalBuffer = max(40, geo.size.height * 0.36)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 14 * fontScale) {
                        Color.clear.frame(height: verticalBuffer * 0.65)

                        ForEach(lyrics) { line in
                            let isActive = line.id == activeLineIndex
                            LyricRowButton(
                                line: line,
                                isActive: isActive,
                                isPast: activeLineIndex.map { line.id < $0 } ?? false,
                                fontScale: fontScale,
                                accentColor: accentColor,
                                onTap: {
                                    guard line.isSynced else { return }
                                    userScrolledRecently = false
                                    onSeekToTime(line.startTime)
                                }
                            )
                            .id(line.id)
                        }

                        Color.clear.frame(height: verticalBuffer)
                    }
                    .padding(.horizontal, 26)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 4).onChanged { _ in
                        pauseAutoScrollTemporarily()
                    }
                )
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: 0.10),
                            .init(color: .black, location: 0.88),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .onAppear {
                    if let activeLineIndex {
                        proxy.scrollTo(activeLineIndex, anchor: .center)
                    }
                }
                .onChange(of: activeLineIndex) { _, newIndex in
                    guard let newIndex, !userScrolledRecently else { return }
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                        proxy.scrollTo(newIndex, anchor: .center)
                    }
                }
                .onChange(of: userScrolledRecently) { _, paused in
                    if !paused, let activeLineIndex {
                        withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                            proxy.scrollTo(activeLineIndex, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var emptyLyricsView: some View {
        VStack(spacing: 12) {
            Image(systemName: "text.quote")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.white.opacity(0.40))

            Text("No Local Lyrics Found")
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.90))

            let stem = track.url.deletingPathExtension().lastPathComponent
            Text("Search LRCLIB online, embed tags, or place \(stem).lrc / .srt next to this track.")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)

            // Manual search bar + Search LRCLIB trigger
            if let onSearch = onSearchLRCLIB {
                HStack(spacing: 8) {
                    TextField("Artist – Title", text: $manualQueryText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                        )
                        .frame(maxWidth: 260)
                        .onSubmit {
                            onSearch(manualQueryText)
                        }

                    Button {
                        let trimmed = manualQueryText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let defaultSeed = defaultLRCLIBQuery()
                        let isUnmodified = trimmed.isEmpty || trimmed == defaultSeed
                        onSearch(isUnmodified ? nil : trimmed)
                    } label: {
                        HStack(spacing: 5) {
                            if isSearchingLRCLIB {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                            } else {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            Text(isSearchingLRCLIB ? "Searching..." : "Search LRCLIB")
                                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(PowerampConsolePalette.arcCyan.opacity(0.28), in: Capsule())
                        .overlay(Capsule().strokeBorder(PowerampConsolePalette.arcCyan.opacity(0.55), lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .disabled(isSearchingLRCLIB)
                }
                .padding(.top, 2)
            }

            if let errorMsg = lrclibErrorMessage {
                Text(errorMsg)
                    .font(.system(size: 11))
                    .foregroundStyle(PowerampConsolePalette.arcOrange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            }

            if !lrclibCandidates.isEmpty {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 6) {
                        ForEach(lrclibCandidates) { candidate in
                            Button {
                                onSelectLRCLIBRecord?(candidate)
                            } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(candidate.trackName)
                                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text([candidate.artistName, candidate.albumName].compactMap { $0 }.joined(separator: " · "))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.white.opacity(0.58))
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    if let dur = candidate.formattedDuration {
                                        Text(dur)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.50))
                                    }

                                    Text(candidate.hasSyncedLyrics ? "SYNCED" : "PLAIN")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundStyle(candidate.hasSyncedLyrics ? PowerampConsolePalette.arcGreen : .white.opacity(0.55))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule().fill(
                                                candidate.hasSyncedLyrics
                                                    ? PowerampConsolePalette.arcGreen.opacity(0.16)
                                                    : Color.white.opacity(0.08)
                                            )
                                        )
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(Color.white.opacity(0.07))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.7)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 24)
                }
                .frame(maxHeight: 190)
            }

            Button("Return to Artwork", action: onDismiss)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if manualQueryText.isEmpty {
                manualQueryText = defaultLRCLIBQuery()
            }
        }
        .onChange(of: track.filePath) { _, _ in
            manualQueryText = defaultLRCLIBQuery()
        }
    }

    private func defaultLRCLIBQuery() -> String {
        let primary = LRCLIBClient.primaryArtist(from: track.artist)
        let title = LRCLIBClient.cleanTitle(from: track.title)
        return [primary, title]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private func pauseAutoScrollTemporarily() {
        userScrolledRecently = true
        autoScrollResumeTask?.cancel()
        autoScrollResumeTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            userScrolledRecently = false
        }
    }
}

private struct LyricRowButton: View {
    let line: LyricLine
    let isActive: Bool
    let isPast: Bool
    let fontScale: CGFloat
    let accentColor: Color
    let onTap: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: onTap) {
            Text(line.text)
                .font(.system(size: (isActive ? 20.0 : 17.0) * fontScale, weight: isActive ? .bold : .medium, design: .rounded))
                .foregroundStyle(isActive ? .white : .white.opacity(isHovering ? 0.82 : (isPast ? 0.34 : 0.48)))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .shadow(color: isActive ? accentColor.opacity(0.40) : .clear, radius: 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 5 * fontScale)
                .padding(.horizontal, 10)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(isActive ? Color.white.opacity(0.08) : (isHovering ? Color.white.opacity(0.04) : Color.clear))
                )
                .scaleEffect(isActive ? 1.02 : 1.0, anchor: .leading)
                .animation(.spring(response: 0.32, dampingFraction: 0.82), value: isActive)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
