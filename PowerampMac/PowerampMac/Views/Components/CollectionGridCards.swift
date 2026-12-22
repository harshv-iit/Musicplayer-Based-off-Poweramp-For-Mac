//
//  CollectionGridCards.swift
//  PowerampMac
//

import AppKit
import SwiftUI

struct TrackGridCardView: View {
    let track: TrackItem
    let isCurrent: Bool
    let isPlaying: Bool
    let accentColor: Color
    var playlists: [PlaylistItem] = []
    let onPlay: () -> Void
    let onPlayNext: () -> Void
    var onAddToPlaylist: ((PlaylistItem) -> Void)? = nil
    var onCreatePlaylistWithTrack: (() -> Void)? = nil
    var onRemoveFromPlaylist: (() -> Void)? = nil

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                ArtworkImageView(artworkKey: track.artworkKey, cornerRadius: 12, thumbnail: true)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(isCurrent ? accentColor : Color.clear, lineWidth: 2)
                    )

                if isCurrent || isHovering {
                    Button(action: onPlay) {
                        Image(systemName: (isCurrent && isPlaying) ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(.white, accentColor)
                            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                }
            }

            Text(track.title)
                .font(.system(size: 13, weight: isCurrent ? .bold : .semibold))
                .foregroundStyle(isCurrent ? accentColor : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Text("\(track.effectiveArtist)  •  \(track.formattedDuration)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                FormatBadgeView(text: track.shortFormatBadge, isHiRes: track.isHiRes, compact: true)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(perform: onPlay)
        .onHover { hovering in
            isHovering = hovering
        }
        .contextMenu {
            Button("Play Now", action: onPlay)
            Button("Play Next", action: onPlayNext)

            if onAddToPlaylist != nil || onCreatePlaylistWithTrack != nil {
                Menu("Add to Playlist") {
                    if let onCreatePlaylistWithTrack {
                        Button("New Playlist...", action: onCreatePlaylistWithTrack)
                    }
                    if !playlists.isEmpty {
                        Divider()
                        ForEach(playlists) { playlist in
                            Button(playlist.name) {
                                onAddToPlaylist?(playlist)
                            }
                        }
                    }
                }
            }

            if let onRemoveFromPlaylist {
                Divider()
                Button("Remove from Playlist", role: .destructive, action: onRemoveFromPlaylist)
            }

            Divider()
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([track.url])
            }
        }
    }
}

struct CollectionGridCardView: View {
    let title: String
    let subtitle: String
    let artworkKey: String?
    var fallbackSymbol: String = "folder.fill"
    var badgeText: String? = nil
    var isHiRes: Bool = false
    let accentColor: Color
    var canPlay: Bool = true
    let onOpen: () -> Void
    let onPlay: () -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .bottomTrailing) {
                ArtworkImageView(
                    artworkKey: artworkKey,
                    cornerRadius: 12,
                    thumbnail: true,
                    fallbackSymbol: fallbackSymbol
                )
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpen)

                if isHovering && canPlay {
                    Button(action: onPlay) {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(.white, accentColor)
                            .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let badgeText {
                        FormatBadgeView(text: badgeText, isHiRes: isHiRes, compact: true)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
