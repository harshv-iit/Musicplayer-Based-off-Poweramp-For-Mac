//
//  TrackRecord.swift
//  PowerampMac
//

import Foundation
import SwiftData

@Model
nonisolated final class TrackRecord {
    @Attribute(.unique) var filePath: String
    var folderRootPath: String
    var relativeFolderPath: String
    var folderName: String
    var fileName: String

    var title: String
    var artist: String
    var album: String
    var albumArtist: String
    var trackNumber: Int
    var discNumber: Int
    var year: Int
    var duration: Double

    var codec: String
    var sampleRateHz: Int
    var bitDepth: Int
    var bitrateKbps: Int
    var channelCount: Int
    var fileSizeBytes: Int64
    var modificationDate: Date

    var artworkKey: String?
    var dominantColorHex: String?
    var secondaryColorHex: String?
    var waveformPeaksData: Data?

    init(
        filePath: String,
        folderRootPath: String,
        relativeFolderPath: String,
        folderName: String,
        fileName: String,
        title: String,
        artist: String,
        album: String,
        albumArtist: String,
        trackNumber: Int,
        discNumber: Int,
        year: Int,
        duration: Double,
        codec: String,
        sampleRateHz: Int,
        bitDepth: Int,
        bitrateKbps: Int,
        channelCount: Int,
        fileSizeBytes: Int64,
        modificationDate: Date,
        artworkKey: String? = nil,
        dominantColorHex: String? = nil,
        secondaryColorHex: String? = nil,
        waveformPeaksData: Data? = nil
    ) {
        self.filePath = filePath
        self.folderRootPath = folderRootPath
        self.relativeFolderPath = relativeFolderPath
        self.folderName = folderName
        self.fileName = fileName
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.year = year
        self.duration = duration
        self.codec = codec
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.bitrateKbps = bitrateKbps
        self.channelCount = channelCount
        self.fileSizeBytes = fileSizeBytes
        self.modificationDate = modificationDate
        self.artworkKey = artworkKey
        self.dominantColorHex = dominantColorHex
        self.secondaryColorHex = secondaryColorHex
        self.waveformPeaksData = waveformPeaksData
    }
}

/// Thread-safe, value-type snapshot of a `TrackRecord` used across UI, Queue, and AudioEngine.
nonisolated struct TrackItem: Identifiable, Hashable, Sendable {
    var id: String { filePath }
    let filePath: String
    let folderRootPath: String
    let relativeFolderPath: String
    let folderName: String
    let fileName: String

    let title: String
    let artist: String
    let album: String
    let albumArtist: String
    let trackNumber: Int
    let discNumber: Int
    let year: Int
    let duration: Double

    let codec: String
    let sampleRateHz: Int
    let bitDepth: Int
    let bitrateKbps: Int
    let channelCount: Int
    let fileSizeBytes: Int64
    let modificationDate: Date

    let artworkKey: String?
    let dominantColorHex: String?
    let secondaryColorHex: String?
    let waveformPeaksData: Data?

    init(record: TrackRecord) {
        self.filePath = record.filePath
        self.folderRootPath = record.folderRootPath
        self.relativeFolderPath = record.relativeFolderPath
        self.folderName = record.folderName
        self.fileName = record.fileName
        self.title = record.title
        self.artist = record.artist
        self.album = record.album
        self.albumArtist = record.albumArtist
        self.trackNumber = record.trackNumber
        self.discNumber = record.discNumber
        self.year = record.year
        self.duration = record.duration
        self.codec = record.codec
        self.sampleRateHz = record.sampleRateHz
        self.bitDepth = record.bitDepth
        self.bitrateKbps = record.bitrateKbps
        self.channelCount = record.channelCount
        self.fileSizeBytes = record.fileSizeBytes
        self.modificationDate = record.modificationDate
        self.artworkKey = record.artworkKey
        self.dominantColorHex = record.dominantColorHex
        self.secondaryColorHex = record.secondaryColorHex
        self.waveformPeaksData = record.waveformPeaksData
    }

    init(
        filePath: String,
        folderRootPath: String,
        relativeFolderPath: String,
        folderName: String,
        fileName: String,
        title: String,
        artist: String,
        album: String,
        albumArtist: String,
        trackNumber: Int,
        discNumber: Int,
        year: Int,
        duration: Double,
        codec: String,
        sampleRateHz: Int,
        bitDepth: Int,
        bitrateKbps: Int,
        channelCount: Int,
        fileSizeBytes: Int64,
        modificationDate: Date,
        artworkKey: String? = nil,
        dominantColorHex: String? = nil,
        secondaryColorHex: String? = nil,
        waveformPeaksData: Data? = nil
    ) {
        self.filePath = filePath
        self.folderRootPath = folderRootPath
        self.relativeFolderPath = relativeFolderPath
        self.folderName = folderName
        self.fileName = fileName
        self.title = title
        self.artist = artist
        self.album = album
        self.albumArtist = albumArtist
        self.trackNumber = trackNumber
        self.discNumber = discNumber
        self.year = year
        self.duration = duration
        self.codec = codec
        self.sampleRateHz = sampleRateHz
        self.bitDepth = bitDepth
        self.bitrateKbps = bitrateKbps
        self.channelCount = channelCount
        self.fileSizeBytes = fileSizeBytes
        self.modificationDate = modificationDate
        self.artworkKey = artworkKey
        self.dominantColorHex = dominantColorHex
        self.secondaryColorHex = secondaryColorHex
        self.waveformPeaksData = waveformPeaksData
    }

    var url: URL {
        URL(fileURLWithPath: filePath)
    }

    var isHiRes: Bool {
        bitDepth >= 24 || sampleRateHz > 48_000
    }

    var formattedSampleRate: String {
        AudioFormatFormatter.sampleRateString(hz: sampleRateHz)
    }

    /// e.g. "FLAC 24-bit/96kHz" or "MP3 320kbps/44.1kHz"
    var formatBadgeText: String {
        AudioFormatFormatter.badgeText(
            codec: codec,
            bitDepth: bitDepth,
            sampleRateHz: sampleRateHz,
            bitrateKbps: bitrateKbps
        )
    }

    var shortFormatBadge: String {
        AudioFormatFormatter.shortBadgeText(
            codec: codec,
            bitDepth: bitDepth,
            sampleRateHz: sampleRateHz,
            bitrateKbps: bitrateKbps
        )
    }

    var formattedDuration: String {
        AudioFormatFormatter.durationString(seconds: duration)
    }

    var effectiveArtist: String {
        artist.isEmpty ? "Unknown Artist" : artist
    }

    var effectiveAlbum: String {
        album.isEmpty ? folderName : album
    }

    var effectiveAlbumArtist: String {
        if !albumArtist.isEmpty { return albumArtist }
        if !artist.isEmpty { return artist }
        return "Unknown Artist"
    }

    var decodedWaveformPeaks: [Float]? {
        guard let data = waveformPeaksData, !data.isEmpty else { return nil }
        return data.map { Float($0) / 255.0 }
    }
}

nonisolated enum AudioFormatFormatter {
    static let supportedExtensions: Set<String> = ["flac", "m4a", "mp3", "wav", "wave", "opus", "ogg", "oga"]

    static func sampleRateString(hz: Int) -> String {
        guard hz > 0 else { return "—" }
        if hz % 1000 == 0 {
            return "\(hz / 1000)kHz"
        }
        let khz = Double(hz) / 1000.0
        let formatted = String(format: "%.1f", khz)
        if formatted.hasSuffix(".0") {
            return "\(Int(khz))kHz"
        }
        return "\(formatted)kHz"
    }

    static func badgeText(codec: String, bitDepth: Int, sampleRateHz: Int, bitrateKbps: Int) -> String {
        let sr = sampleRateString(hz: sampleRateHz)
        if bitDepth > 0 {
            return "\(codec) \(bitDepth)-bit/\(sr)"
        } else if bitrateKbps > 0 {
            return "\(codec) \(bitrateKbps)kbps/\(sr)"
        } else if sampleRateHz > 0 {
            return "\(codec) \(sr)"
        }
        return codec
    }

    static func shortBadgeText(codec: String, bitDepth: Int, sampleRateHz: Int, bitrateKbps: Int) -> String {
        if bitDepth > 0 && sampleRateHz > 0 {
            let sr = sampleRateHz % 1000 == 0 ? "\(sampleRateHz / 1000)" : String(format: "%.1f", Double(sampleRateHz) / 1000.0)
            return "\(codec) \(bitDepth)/\(sr)"
        } else if bitrateKbps > 0 {
            return "\(codec) \(bitrateKbps)"
        }
        return codec
    }

    static func durationString(seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }
}
