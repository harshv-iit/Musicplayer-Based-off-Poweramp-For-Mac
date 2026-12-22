//
//  PlaybackModels.swift
//  PowerampMac
//

import Foundation
import SwiftUI

nonisolated enum LibraryTab: String, CaseIterable, Identifiable, Sendable {
    case folderHierarchy = "Folder Hierarchy"
    case foldersFlat = "Folders"
    case albums = "Albums"
    case artists = "Artists"
    case allSongs = "All Songs"
    case playlists = "Playlists"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .folderHierarchy: return "folder.badge.gearshape"
        case .foldersFlat: return "folder.fill"
        case .albums: return "square.stack.fill"
        case .artists: return "music.mic"
        case .allSongs: return "music.note.list"
        case .playlists: return "list.bullet.rectangle.portrait.fill"
        }
    }
}

nonisolated enum RepeatMode: Int, CaseIterable, Sendable {
    case off = 0
    case all = 1
    case one = 2

    var next: RepeatMode {
        RepeatMode(rawValue: (rawValue + 1) % Self.allCases.count) ?? .off
    }

    var systemImage: String {
        switch self {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }

    var label: String {
        switch self {
        case .off: return "Repeat Off"
        case .all: return "Repeat All"
        case .one: return "Repeat Track"
        }
    }
}

nonisolated enum AutoAdvanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case gapless
    case noFade
    case fade
    case crossfade

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gapless: "Gapless"
        case .noFade: "Cut"
        case .fade: "Fade"
        case .crossfade: "Crossfade"
        }
    }
}

nonisolated enum ManualTrackChangeMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case noFade
    case fade
    case crossfade

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .noFade: "Cut"
        case .fade: "Fade"
        case .crossfade: "Crossfade"
        }
    }
}

nonisolated enum CrossfadeCurve: String, CaseIterable, Identifiable, Codable, Sendable {
    case equalPower
    case linear

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .equalPower: "Equal Power"
        case .linear: "Linear"
        }
    }

    /// Returns `(outgoingGain, incomingGain)` for normalized crossfade progress `t` in `[0, 1]`.
    func gains(at progress: Double) -> (outgoing: Float, incoming: Float) {
        let t = progress.isFinite ? min(1.0, max(0.0, progress)) : 1.0
        switch self {
        case .equalPower:
            let theta = t * (.pi / 2.0)
            return (Float(cos(theta)), Float(sin(theta)))
        case .linear:
            return (Float(1.0 - t), Float(t))
        }
    }
}

nonisolated struct FadeCrossfadeSettings: Equatable, Sendable, Codable {
    static let autoCrossfadeMsRange: ClosedRange<Double> = 500...15_000
    static let autoFadeMsRange: ClosedRange<Double> = 100...5_000
    static let manualDurationMsRange: ClosedRange<Double> = 50...5_000
    static let playPauseStopFadeMsRange: ClosedRange<Double> = 50...1_500
    static let seekFadeMsRange: ClosedRange<Double> = 20...500
    static let maxCrossfadeDurationFraction: Double = 0.40
    static let minEffectiveTransitionMs: Double = 50.0

    var autoAdvanceMode: AutoAdvanceMode = .gapless
    var manualChangeMode: ManualTrackChangeMode = .fade
    var keepSameAlbumGapless: Bool = true
    var playPauseStopFadeEnabled: Bool = true
    var playPauseStopFadeMs: Double = 200
    var seekFadeEnabled: Bool = true
    var seekFadeMs: Double = 100
    var crossfadeCurve: CrossfadeCurve = .equalPower
    var autoCrossfadeMs: Double = 5000
    var autoFadeMs: Double = 1000
    var manualDurationMs: Double = 500

    static let `default` = FadeCrossfadeSettings()

    static func clamped(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value.rounded()))
    }

    func sanitized() -> FadeCrossfadeSettings {
        FadeCrossfadeSettings(
            autoAdvanceMode: autoAdvanceMode,
            manualChangeMode: manualChangeMode,
            keepSameAlbumGapless: keepSameAlbumGapless,
            playPauseStopFadeEnabled: playPauseStopFadeEnabled,
            playPauseStopFadeMs: Self.clamped(playPauseStopFadeMs, to: Self.playPauseStopFadeMsRange, fallback: 200),
            seekFadeEnabled: seekFadeEnabled,
            seekFadeMs: Self.clamped(seekFadeMs, to: Self.seekFadeMsRange, fallback: 100),
            crossfadeCurve: crossfadeCurve,
            autoCrossfadeMs: Self.clamped(autoCrossfadeMs, to: Self.autoCrossfadeMsRange, fallback: 5000),
            autoFadeMs: Self.clamped(autoFadeMs, to: Self.autoFadeMsRange, fallback: 1000),
            manualDurationMs: Self.clamped(manualDurationMs, to: Self.manualDurationMsRange, fallback: 500)
        )
    }

    /// Returns true if both tracks belong to the same non-empty album (matching artist/albumArtist when present).
    static func isSameAlbum(_ outgoing: TrackItem, _ incoming: TrackItem) -> Bool {
        let outAlbum = outgoing.album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let inAlbum = incoming.album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !outAlbum.isEmpty, outAlbum == inAlbum else { return false }

        let outArtist = (outgoing.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? outgoing.artist
            : outgoing.albumArtist).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let inArtist = (incoming.albumArtist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? incoming.artist
            : incoming.albumArtist).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if !outArtist.isEmpty && !inArtist.isEmpty {
            return outArtist == inArtist
        }
        return true
    }

    /// Resolves the effective auto-advance mode, honoring the Poweramp `keepSameAlbumGapless` rule.
    func effectiveAutoAdvanceMode(from outgoing: TrackItem?, to incoming: TrackItem?) -> AutoAdvanceMode {
        if keepSameAlbumGapless,
           (autoAdvanceMode == .fade || autoAdvanceMode == .crossfade),
           let outgoing,
           let incoming,
           Self.isSameAlbum(outgoing, incoming) {
            return .gapless
        }
        return autoAdvanceMode
    }

    /// Pre-load / silence guard: clamps crossfade (or auto fade) duration to at most 40% of either track's duration.
    static func clampedCrossfadeDurationMs(
        requestedMs: Double,
        outgoingDurationSeconds: Double,
        incomingDurationSeconds: Double
    ) -> Double {
        guard requestedMs.isFinite, requestedMs > 0 else { return 0 }
        let outValid = outgoingDurationSeconds.isFinite && outgoingDurationSeconds > 0
        let inValid = incomingDurationSeconds.isFinite && incomingDurationSeconds > 0
        let limitingSeconds: Double
        switch (outValid, inValid) {
        case (true, true):
            limitingSeconds = min(outgoingDurationSeconds, incomingDurationSeconds)
        case (true, false):
            limitingSeconds = outgoingDurationSeconds
        case (false, true):
            limitingSeconds = incomingDurationSeconds
        case (false, false):
            return 0
        }
        let maxAllowedMs = limitingSeconds * 1000.0 * maxCrossfadeDurationFraction
        return max(0, min(requestedMs, maxAllowedMs))
    }

    func effectiveCrossfadeDurationMs(
        requestedMs: Double,
        outgoingDurationSeconds: Double,
        incomingDurationSeconds: Double
    ) -> Double {
        Self.clampedCrossfadeDurationMs(
            requestedMs: requestedMs,
            outgoingDurationSeconds: outgoingDurationSeconds,
            incomingDurationSeconds: incomingDurationSeconds
        )
    }

    private static let autoAdvanceModeKey = "PowerampMac.fade.autoAdvanceMode"
    private static let manualChangeModeKey = "PowerampMac.fade.manualChangeMode"
    private static let keepSameAlbumGaplessKey = "PowerampMac.fade.keepSameAlbumGapless"
    private static let playPauseStopFadeEnabledKey = "PowerampMac.fade.playPauseStopFadeEnabled"
    private static let playPauseStopFadeMsKey = "PowerampMac.fade.playPauseStopFadeMs"
    private static let seekFadeEnabledKey = "PowerampMac.fade.seekFadeEnabled"
    private static let seekFadeMsKey = "PowerampMac.fade.seekFadeMs"
    private static let crossfadeCurveKey = "PowerampMac.fade.crossfadeCurve"
    private static let autoCrossfadeMsKey = "PowerampMac.fade.autoCrossfadeMs"
    private static let autoFadeMsKey = "PowerampMac.fade.autoFadeMs"
    private static let manualDurationMsKey = "PowerampMac.fade.manualDurationMs"

    static func load(from defaults: UserDefaults = .standard) -> FadeCrossfadeSettings {
        var s = FadeCrossfadeSettings.default
        if let raw = defaults.string(forKey: autoAdvanceModeKey),
           let mode = AutoAdvanceMode(rawValue: raw) {
            s.autoAdvanceMode = mode
        }
        if let raw = defaults.string(forKey: manualChangeModeKey),
           let mode = ManualTrackChangeMode(rawValue: raw) {
            s.manualChangeMode = mode
        }
        if defaults.object(forKey: keepSameAlbumGaplessKey) != nil {
            s.keepSameAlbumGapless = defaults.bool(forKey: keepSameAlbumGaplessKey)
        }
        if defaults.object(forKey: playPauseStopFadeEnabledKey) != nil {
            s.playPauseStopFadeEnabled = defaults.bool(forKey: playPauseStopFadeEnabledKey)
        }
        if defaults.object(forKey: playPauseStopFadeMsKey) != nil {
            s.playPauseStopFadeMs = clamped(defaults.double(forKey: playPauseStopFadeMsKey), to: playPauseStopFadeMsRange, fallback: 200)
        }
        if defaults.object(forKey: seekFadeEnabledKey) != nil {
            s.seekFadeEnabled = defaults.bool(forKey: seekFadeEnabledKey)
        }
        if defaults.object(forKey: seekFadeMsKey) != nil {
            s.seekFadeMs = clamped(defaults.double(forKey: seekFadeMsKey), to: seekFadeMsRange, fallback: 100)
        }
        if let raw = defaults.string(forKey: crossfadeCurveKey),
           let curve = CrossfadeCurve(rawValue: raw) {
            s.crossfadeCurve = curve
        }
        if defaults.object(forKey: autoCrossfadeMsKey) != nil {
            s.autoCrossfadeMs = clamped(defaults.double(forKey: autoCrossfadeMsKey), to: autoCrossfadeMsRange, fallback: 5000)
        }
        if defaults.object(forKey: autoFadeMsKey) != nil {
            s.autoFadeMs = clamped(defaults.double(forKey: autoFadeMsKey), to: autoFadeMsRange, fallback: 1000)
        }
        if defaults.object(forKey: manualDurationMsKey) != nil {
            s.manualDurationMs = clamped(defaults.double(forKey: manualDurationMsKey), to: manualDurationMsRange, fallback: 500)
        }
        return s.sanitized()
    }

    func save(to defaults: UserDefaults = .standard) {
        let clean = sanitized()
        defaults.set(clean.autoAdvanceMode.rawValue, forKey: Self.autoAdvanceModeKey)
        defaults.set(clean.manualChangeMode.rawValue, forKey: Self.manualChangeModeKey)
        defaults.set(clean.keepSameAlbumGapless, forKey: Self.keepSameAlbumGaplessKey)
        defaults.set(clean.playPauseStopFadeEnabled, forKey: Self.playPauseStopFadeEnabledKey)
        defaults.set(clean.playPauseStopFadeMs, forKey: Self.playPauseStopFadeMsKey)
        defaults.set(clean.seekFadeEnabled, forKey: Self.seekFadeEnabledKey)
        defaults.set(clean.seekFadeMs, forKey: Self.seekFadeMsKey)
        defaults.set(clean.crossfadeCurve.rawValue, forKey: Self.crossfadeCurveKey)
        defaults.set(clean.autoCrossfadeMs, forKey: Self.autoCrossfadeMsKey)
        defaults.set(clean.autoFadeMs, forKey: Self.autoFadeMsKey)
        defaults.set(clean.manualDurationMs, forKey: Self.manualDurationMsKey)
    }
}

nonisolated enum TrackSortOrder: String, CaseIterable, Identifiable, Sendable {
    case trackNumber = "Track #"
    case title = "Title"
    case fileName = "Filename"
    case artist = "Artist"
    case album = "Album"
    case duration = "Duration"
    case dateModified = "Date Modified"
    case sampleRate = "Quality"

    var id: String { rawValue }
}

nonisolated enum CollectionSortOrder: String, CaseIterable, Identifiable, Sendable {
    case name = "Name"
    case trackCount = "Track Count"
    case dateModified = "Date Modified"

    var id: String { rawValue }
}

nonisolated enum LibraryPresentationMode: String, CaseIterable, Identifiable, Sendable {
    case compactList = "Compact List"
    case largeList = "Large List"
    case gridSmall = "Grid"
    case gridLarge = "Large Grid"

    var id: String { rawValue }

    var isGrid: Bool {
        self == .gridSmall || self == .gridLarge
    }

    var systemImage: String {
        switch self {
        case .compactList: return "list.bullet"
        case .largeList: return "rectangle.grid.1x2"
        case .gridSmall: return "square.grid.3x3"
        case .gridLarge: return "square.grid.2x2"
        }
    }

    static func fromZoomScale(_ scale: CGFloat) -> LibraryPresentationMode {
        if scale < 1.30 { return .compactList }
        if scale < 1.75 { return .largeList }
        if scale < 2.25 { return .gridSmall }
        return .gridLarge
    }

    var defaultZoomScale: CGFloat {
        switch self {
        case .compactList: return 1.0
        case .largeList: return 1.48
        case .gridSmall: return 1.92
        case .gridLarge: return 2.45
        }
    }

    func gridMinimumWidth(for zoomScale: CGFloat) -> CGFloat {
        let clamped = max(1.75, min(2.75, zoomScale))
        let t = (clamped - 1.75) / 1.0
        return 135 + t * 90 // smoothly scales 135pt (3-4 col) -> 225pt (2 col)
    }
}

nonisolated struct FolderNode: Identifiable, Hashable, Sendable {
    let id: String // full path
    let name: String
    let fullPath: String
    let rootPath: String
    let relativePath: String
    var subfolders: [FolderNode]
    var directTracks: [TrackItem]
    var totalTrackCount: Int
    var representativeArtworkKey: String?
    var latestModificationDate: Date
}

nonisolated struct FlatFolderGroup: Identifiable, Hashable, Sendable {
    var id: String { folderPath }
    let folderPath: String
    let folderName: String
    let parentHint: String
    let tracks: [TrackItem]
    let artworkKey: String?
    let latestModificationDate: Date
}

nonisolated struct AlbumGroup: Identifiable, Hashable, Sendable {
    var id: String { "\(albumArtist.lowercased())::\(title.lowercased())" }
    let title: String
    let albumArtist: String
    let year: Int
    let tracks: [TrackItem]
    let artworkKey: String?
    let dominantColorHex: String?

    var bestFormatBadge: String? {
        tracks.max(by: { ($0.sampleRateHz * max(1, $0.bitDepth)) < ($1.sampleRateHz * max(1, $1.bitDepth)) })?.shortFormatBadge
    }

    var isHiRes: Bool {
        tracks.contains(where: \.isHiRes)
    }
}

nonisolated struct ArtistGroup: Identifiable, Hashable, Sendable {
    var id: String { name.lowercased() }
    let name: String
    let albums: [AlbumGroup]
    let tracks: [TrackItem]
    let artworkKey: String?
}

nonisolated struct FolderSummary: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let displayName: String
    let trackCount: Int
    let lastScanned: Date?
    let isAccessible: Bool
}

nonisolated struct ScanProgress: Sendable {
    let totalFilesFound: Int
    let processedFiles: Int
    let currentFileName: String
    let isScanning: Bool

    static let idle = ScanProgress(totalFilesFound: 0, processedFiles: 0, currentFileName: "", isScanning: false)

    var fractionCompleted: Double {
        guard totalFilesFound > 0 else { return 0 }
        return min(1.0, Double(processedFiles) / Double(totalFilesFound))
    }
}

nonisolated struct ArtworkPalette: Equatable, Sendable {
    let primaryHex: String
    let secondaryHex: String
    let accentHex: String

    static let defaultDark = ArtworkPalette(
        primaryHex: "#1C2438",
        secondaryHex: "#0E1118",
        accentHex: "#FF6B35"
    )
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: Double
        if cleaned.count == 6 {
            r = Double((int >> 16) & 0xFF) / 255.0
            g = Double((int >> 8) & 0xFF) / 255.0
            b = Double(int & 0xFF) / 255.0
        } else {
            r = 0.12
            g = 0.14
            b = 0.22
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }
}
