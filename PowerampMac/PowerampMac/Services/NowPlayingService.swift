//
//  NowPlayingService.swift
//  PowerampMac
//

import AppKit
import Foundation
import MediaPlayer

@MainActor
final class NowPlayingService {
    var onPlay: (() -> Void)?
    var onPause: (() -> Void)?
    var onTogglePlayPause: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onSeek: ((Double) -> Void)?

    private var lastArtworkKey: String?
    private var cachedMPArtwork: MPMediaItemArtwork?

    init() {
        configureRemoteCommands()
    }

    private func configureRemoteCommands() {
        let commandCenter = MPRemoteCommandCenter.shared()

        commandCenter.playCommand.isEnabled = true
        commandCenter.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onPlay?()
            }
            return .success
        }

        commandCenter.pauseCommand.isEnabled = true
        commandCenter.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onPause?()
            }
            return .success
        }

        commandCenter.togglePlayPauseCommand.isEnabled = true
        commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onTogglePlayPause?()
            }
            return .success
        }

        commandCenter.nextTrackCommand.isEnabled = true
        commandCenter.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onNext?()
            }
            return .success
        }

        commandCenter.previousTrackCommand.isEnabled = true
        commandCenter.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onPrevious?()
            }
            return .success
        }

        commandCenter.changePlaybackPositionCommand.isEnabled = true
        commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let targetTime = posEvent.positionTime
            Task { @MainActor [weak self] in
                self?.onSeek?(targetTime)
            }
            return .success
        }
    }

    func updateNowPlaying(
        track: TrackItem?,
        elapsedTime: Double,
        duration: Double,
        isPlaying: Bool,
        artworkImage: NSImage?
    ) {
        let center = MPNowPlayingInfoCenter.default()

        guard let track else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            lastArtworkKey = nil
            cachedMPArtwork = nil
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.effectiveArtist,
            MPMediaItemPropertyAlbumTitle: track.effectiveAlbum,
            MPMediaItemPropertyPlaybackDuration: duration > 0 ? duration : track.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsedTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]

        if track.trackNumber > 0 {
            info[MPMediaItemPropertyAlbumTrackNumber] = track.trackNumber
        }

        if let artworkImage {
            if lastArtworkKey != track.artworkKey || cachedMPArtwork == nil {
                lastArtworkKey = track.artworkKey
                let size = artworkImage.size
                cachedMPArtwork = MPMediaItemArtwork(boundsSize: size) { _ in artworkImage }
            }
            if let mpArt = cachedMPArtwork {
                info[MPMediaItemPropertyArtwork] = mpArt
            }
        } else {
            lastArtworkKey = nil
            cachedMPArtwork = nil
        }

        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    func updateElapsedTimeOnly(_ elapsedTime: Double, isPlaying: Bool) {
        let center = MPNowPlayingInfoCenter.default()
        guard var info = center.nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsedTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }
}
