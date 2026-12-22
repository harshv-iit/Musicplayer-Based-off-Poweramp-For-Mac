//
//  TrackRowView.swift
//  PowerampMac
//

import AppKit
import SwiftUI

struct TrackRowView: View {
    let track: TrackItem
    let isCurrent: Bool
    let isPlaying: Bool
    var showArtwork: Bool = true
    var accentColor: Color = .orange
    var zoomScale: CGFloat = 1.0
    var playlists: [PlaylistItem] = []
    let onPlay: () -> Void
    let onPlayNext: () -> Void
    var onAddToPlaylist: ((PlaylistItem) -> Void)? = nil
    var onCreatePlaylistWithTrack: (() -> Void)? = nil
    var onRemoveFromPlaylist: (() -> Void)? = nil

    @State private var isHovering = false

    var body: some View {
        let s = min(1.65, max(0.75, zoomScale))
        let artSize = 40 * s
        let corner = min(12, 7 * s)

        HStack(spacing: 12 * s) {
            if showArtwork {
                ZStack {
                    ArtworkImageView(artworkKey: track.artworkKey, cornerRadius: corner, thumbnail: true)
                        .frame(width: artSize, height: artSize)

                    if isCurrent {
                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                            .fill(Color.black.opacity(0.45))
                            .frame(width: artSize, height: artSize)
                        Image(systemName: isPlaying ? "waveform" : "pause.fill")
                            .font(.system(size: 13 * s, weight: .bold))
                            .foregroundStyle(accentColor)
                    } else if isHovering {
                        RoundedRectangle(cornerRadius: corner, style: .continuous)
                            .fill(Color.black.opacity(0.45))
                            .frame(width: artSize, height: artSize)
                        Image(systemName: "play.fill")
                            .font(.system(size: 12 * s, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
            } else {
                Group {
                    if isCurrent {
                        Image(systemName: isPlaying ? "speaker.wave.2.fill" : "pause.fill")
                            .font(.system(size: 11 * s, weight: .bold))
                            .foregroundStyle(accentColor)
                    } else if isHovering {
                        Image(systemName: "play.fill")
                            .font(.system(size: 11 * s, weight: .bold))
                            .foregroundStyle(.white)
                    } else {
                        Text(track.trackNumber > 0 ? "\(track.trackNumber)" : "—")
                            .font(.system(size: 12 * s, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 26 * s, alignment: .center)
            }

            VStack(alignment: .leading, spacing: 2 * s) {
                Text(track.title)
                    .font(.system(size: 13 * min(1.35, s), weight: isCurrent ? .semibold : .medium))
                    .foregroundStyle(isCurrent ? accentColor : .primary)
                    .lineLimit(1)

                Text("\(track.effectiveArtist)  •  \(track.effectiveAlbum)")
                    .font(.system(size: 11.5 * min(1.25, s)))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            FormatBadgeView(
                text: track.shortFormatBadge,
                isHiRes: track.isHiRes,
                compact: true
            )
            .scaleEffect(min(1.20, max(0.85, s)), anchor: .trailing)

            Text(track.formattedDuration)
                .font(.system(size: 11.5 * min(1.2, s), weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 46 * max(0.9, min(1.25, s)), alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6 * s)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isCurrent ? accentColor.opacity(0.12) : (isHovering ? Color.white.opacity(0.06) : Color.clear))
        )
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
