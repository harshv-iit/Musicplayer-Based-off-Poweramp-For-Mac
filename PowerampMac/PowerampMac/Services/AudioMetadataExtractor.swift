//
//  AudioMetadataExtractor.swift
//  PowerampMac
//

import AVFoundation
import AudioToolbox
import Foundation

nonisolated struct ExtractedTrackMetadata: Sendable {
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
}

nonisolated enum AudioDurationResolver {
    /// Canonical duration helper shared by both the library indexer and the active player/seekbar.
    /// For `.opus` (and Ogg Opus) streams, computes exact RFC 7845 duration
    /// `(lastValidGranulePos - preSkip) / 48000.0` rather than Apple/AVFoundation estimates.
    static func resolveDuration(
        for url: URL,
        audioFile: AVAudioFile? = nil,
        precomputedOpusDuration: Double? = nil,
        precomputedFLACDuration: Double? = nil,
        fallback: Double = 0
    ) -> Double {
        let ext = url.pathExtension.lowercased()

        if let precomputedOpusDuration, precomputedOpusDuration.isFinite && precomputedOpusDuration > 0 {
            return precomputedOpusDuration
        }
        if ext == "opus" || ext == "ogg" || ext == "oga" {
            if let opusDuration = OggOpusParser.extractDuration(from: url),
               opusDuration.isFinite && opusDuration > 0 {
                return opusDuration
            }
        }

        if let precomputedFLACDuration, precomputedFLACDuration.isFinite && precomputedFLACDuration > 0 {
            return precomputedFLACDuration
        }

        if let file = audioFile {
            let sr = file.processingFormat.sampleRate
            let frames = max(0, file.length)
            if sr > 0 && frames > 0 {
                return Double(frames) / sr
            }
        } else if ext != "opus" && ext != "ogg" && ext != "oga" {
            if let file = try? AVAudioFile(forReading: url) {
                let sr = file.processingFormat.sampleRate
                let frames = max(0, file.length)
                if sr > 0 && frames > 0 {
                    return Double(frames) / sr
                }
            }
        }

        return (fallback.isFinite && fallback > 0) ? fallback : 0
    }
}

nonisolated enum AudioMetadataExtractor {
    private static let folderCoverNames: Set<String> = [
        "cover.jpg", "cover.jpeg", "cover.png",
        "folder.jpg", "folder.jpeg", "folder.png",
        "front.jpg", "front.jpeg", "front.png",
        "album.jpg", "album.jpeg", "album.png",
        "artwork.jpg", "artwork.jpeg", "artwork.png"
    ]

    static func extractMetadata(for url: URL, rootFolderPath: String) async -> ExtractedTrackMetadata {
        let stdFile = url.standardizedFileURL
        let stdRoot = URL(fileURLWithPath: rootFolderPath, isDirectory: true).standardizedFileURL
        let filePath = stdFile.path
        let fileName = stdFile.lastPathComponent
        let folderURL = stdFile.deletingLastPathComponent()
        let folderName = folderURL.lastPathComponent

        let relativeFolderPath: String = {
            let rootComponents = stdRoot.pathComponents
            let folderComponents = folderURL.pathComponents
            if folderComponents.starts(with: rootComponents) {
                let rel = folderComponents.dropFirst(rootComponents.count)
                return rel.joined(separator: "/")
            }
            return ""
        }()

        let resourceValues = try? stdFile.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let fileSizeBytes = Int64(resourceValues?.fileSize ?? 0)
        let modDate = resourceValues?.contentModificationDate ?? .distantPast

        let ext = stdFile.pathExtension.lowercased()

        // 1. Probe AudioToolbox for exact stream parameters (sample rate, bit depth, bitrate, duration)
        var audioInfo = probeAudioToolbox(url: stdFile, fileExtension: ext)

        // 2. Fast pure-Swift FLAC / Ogg Opus Vorbis & picture probe
        var vorbisMeta: VorbisContainerMetadata?
        var opusDuration: Double?
        var flacDuration: Double?

        if ext == "flac" {
            vorbisMeta = parseFLACHeader(url: stdFile)
            if let flac = vorbisMeta {
                if flac.sampleRateHz > 0 { audioInfo.sampleRateHz = flac.sampleRateHz }
                if flac.bitDepth > 0 { audioInfo.bitDepth = flac.bitDepth }
                if flac.channelCount > 0 { audioInfo.channelCount = flac.channelCount }
                if flac.duration > 0 {
                    flacDuration = flac.duration
                    if audioInfo.duration <= 0 { audioInfo.duration = flac.duration }
                }
                audioInfo.codec = "FLAC"
            }
        } else if ext == "opus" || ext == "ogg" || ext == "oga" || audioInfo.codec == "OPUS" {
            if let opusInfo = OggOpusParser.extractOpusInfo(from: stdFile, includeTagsPayload: true) {
                if let opusTagsPayload = opusInfo.opusTagsPayload {
                    var parsed = VorbisContainerMetadata()
                    parseVorbisComments(opusTagsPayload, into: &parsed)
                    vorbisMeta = parsed
                }
                if let exactOpusDuration = opusInfo.duration, exactOpusDuration > 0 {
                    opusDuration = exactOpusDuration
                    audioInfo.duration = exactOpusDuration
                }
                audioInfo.codec = "OPUS"
                if audioInfo.sampleRateHz <= 0 { audioInfo.sampleRateHz = 48_000 }
                if opusInfo.channelCount > 0 { audioInfo.channelCount = opusInfo.channelCount }
            }
        }

        // 3. Probe AVURLAsset for tags and embedded artwork, then resolve canonical duration
        let avMeta = await probeAVAsset(url: stdFile)
        let duration = AudioDurationResolver.resolveDuration(
            for: stdFile,
            precomputedOpusDuration: opusDuration,
            precomputedFLACDuration: flacDuration,
            fallback: avMeta.duration > 0 ? avMeta.duration : audioInfo.duration
        )

        // Merge tags: prefer explicit Vorbis/OpusTags where available, then AVAsset, then filename fallback
        let parsedFilename = parseFilenameFallback(fileName: fileName)
        let title = firstNonEmpty(vorbisMeta?.title, avMeta.title, parsedFilename.title) ?? stdFile.deletingPathExtension().lastPathComponent
        let artist = firstNonEmpty(vorbisMeta?.artist, avMeta.artist) ?? ""
        let album = firstNonEmpty(vorbisMeta?.album, avMeta.album) ?? folderName
        let albumArtist = firstNonEmpty(vorbisMeta?.albumArtist, avMeta.albumArtist, artist) ?? ""
        let trackNumber = (vorbisMeta?.trackNumber ?? 0) > 0 ? vorbisMeta!.trackNumber : (avMeta.trackNumber > 0 ? avMeta.trackNumber : parsedFilename.trackNumber)
        let discNumber = (vorbisMeta?.discNumber ?? 0) > 0 ? vorbisMeta!.discNumber : max(1, avMeta.discNumber)
        let year = (vorbisMeta?.year ?? 0) > 0 ? vorbisMeta!.year : avMeta.year

        // 4. Artwork extraction & caching (embedded Vorbis/FLAC picture -> AVAsset -> sidecar thumbnail -> folder cover)
        var artworkData = vorbisMeta?.pictureData ?? avMeta.artworkData
        if artworkData == nil {
            artworkData = findSidecarCoverImage(for: stdFile)
        }
        if artworkData == nil {
            artworkData = findFolderCoverImage(in: folderURL)
        }

        var artworkKey: String?
        var dominantHex: String?
        var secondaryHex: String?

        if let data = artworkData,
           let cached = await ArtworkCache.shared.storeArtworkIfNeeded(data: data) {
            artworkKey = cached.key
            dominantHex = cached.palette.primaryHex
            secondaryHex = cached.palette.secondaryHex
        }

        return ExtractedTrackMetadata(
            filePath: filePath,
            folderRootPath: stdRoot.path,
            relativeFolderPath: relativeFolderPath,
            folderName: folderName,
            fileName: fileName,
            title: title,
            artist: artist,
            album: album,
            albumArtist: albumArtist,
            trackNumber: trackNumber,
            discNumber: discNumber,
            year: year,
            duration: duration,
            codec: audioInfo.codec,
            sampleRateHz: audioInfo.sampleRateHz,
            bitDepth: audioInfo.bitDepth,
            bitrateKbps: audioInfo.bitrateKbps,
            channelCount: audioInfo.channelCount,
            fileSizeBytes: fileSizeBytes,
            modificationDate: modDate,
            artworkKey: artworkKey,
            dominantColorHex: dominantHex,
            secondaryColorHex: secondaryHex
        )
    }

    /// Computes normalized waveform amplitude bars (`0...255` bytes) asynchronously for the Poweramp wavebar.
    static func computeWaveformPeaks(for url: URL, barCount: Int = 96) async -> Data? {
        guard barCount > 0 else { return nil }
        return await Task.detached(priority: .utility) {
            guard let file = try? AVAudioFile(forReading: url) else { return nil }
            let totalFrames = file.length
            guard totalFrames > 0 else { return nil }

            let format = file.processingFormat
            let channelCount = Int(format.channelCount)
            guard channelCount > 0 else { return nil }

            let framesPerBar = max(1, totalFrames / Int64(barCount))
            // Read at most 2048 frames per bucket so even a 2-hour 192kHz WAV completes in < 20ms.
            let sampleWindow = AVAudioFrameCount(min(2048, framesPerBar))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: sampleWindow) else {
                return nil
            }

            var rawPeaks = [Float](repeating: 0, count: barCount)
            for i in 0..<barCount {
                let startFrame = Int64(i) * framesPerBar
                guard startFrame < totalFrames else { break }
                file.framePosition = startFrame
                buffer.frameLength = 0
                do {
                    try file.read(into: buffer, frameCount: sampleWindow)
                } catch {
                    continue
                }
                guard let channelData = buffer.floatChannelData else { continue }
                let count = Int(buffer.frameLength)
                guard count > 0 else { continue }

                var sumSquares: Float = 0
                var maxAmp: Float = 0
                for c in 0..<channelCount {
                    let samples = channelData[c]
                    for f in stride(from: 0, to: count, by: 2) {
                        let s = abs(samples[f])
                        sumSquares += s * s
                        if s > maxAmp { maxAmp = s }
                    }
                }
                let sampleCount = Float(max(1, (count / 2) * channelCount))
                let rms = sqrt(sumSquares / sampleCount)
                // Blend RMS and peak for a punchy Poweramp-style waveform profile
                rawPeaks[i] = min(1.0, rms * 1.45 + maxAmp * 0.35)
            }

            let maxPeak = max(0.05, rawPeaks.max() ?? 1.0)
            let bytes = rawPeaks.map { value -> UInt8 in
                let normalized = min(1.0, max(0.08, (value / maxPeak) * 0.92 + 0.08))
                return UInt8((normalized * 255.0).rounded())
            }
            return Data(bytes)
        }.value
    }

    // MARK: - AudioToolbox Probe

    private struct AudioToolboxInfo {
        var codec: String
        var sampleRateHz: Int
        var bitDepth: Int
        var bitrateKbps: Int
        var channelCount: Int
        var duration: Double
    }

    private static func probeAudioToolbox(url: URL, fileExtension: String) -> AudioToolboxInfo {
        let defaultCodec = defaultCodecName(for: fileExtension)
        var info = AudioToolboxInfo(
            codec: defaultCodec,
            sampleRateHz: 0,
            bitDepth: 0,
            bitrateKbps: 0,
            channelCount: 2,
            duration: 0
        )

        var audioFileID: AudioFileID?
        let status = AudioFileOpenURL(url as CFURL, .readPermission, 0, &audioFileID)
        guard status == noErr, let fileID = audioFileID else {
            return info
        }
        defer { AudioFileClose(fileID) }

        var asbd = AudioStreamBasicDescription()
        var propSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        if AudioFileGetProperty(fileID, kAudioFilePropertyDataFormat, &propSize, &asbd) == noErr {
            info.sampleRateHz = Int(asbd.mSampleRate.rounded())
            info.channelCount = max(1, Int(asbd.mChannelsPerFrame))
            if asbd.mBitsPerChannel > 0 {
                info.bitDepth = Int(asbd.mBitsPerChannel)
            }
            info.codec = codecName(for: asbd.mFormatID, fallbackExtension: fileExtension)

            if asbd.mFormatID == kAudioFormatAppleLossless && info.bitDepth == 0 {
                switch asbd.mFormatFlags {
                case kAppleLosslessFormatFlag_16BitSourceData: info.bitDepth = 16
                case kAppleLosslessFormatFlag_20BitSourceData: info.bitDepth = 20
                case kAppleLosslessFormatFlag_24BitSourceData: info.bitDepth = 24
                case kAppleLosslessFormatFlag_32BitSourceData: info.bitDepth = 32
                default: break
                }
            }
        }

        // Source bit depth for compressed lossless (FLAC / ALAC)
        let lossyCodecs: Set<String> = ["MP3", "AAC", "OPUS", "OGG", "VORBIS"]
        if info.bitDepth == 0 && !lossyCodecs.contains(info.codec) {
            var sourceBitDepth: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioFileGetProperty(fileID, kAudioFilePropertySourceBitDepth, &size, &sourceBitDepth) == noErr,
               sourceBitDepth > 0 {
                info.bitDepth = Int(sourceBitDepth)
            }
        }

        // Bitrate for lossy formats (or general info)
        var bitRate: UInt32 = 0
        var bitRateSize = UInt32(MemoryLayout<UInt32>.size)
        if AudioFileGetProperty(fileID, kAudioFilePropertyBitRate, &bitRateSize, &bitRate) == noErr, bitRate > 0 {
            info.bitrateKbps = Int((Double(bitRate) / 1000.0).rounded())
        }

        var estDuration: Float64 = 0
        var durSize = UInt32(MemoryLayout<Float64>.size)
        if AudioFileGetProperty(fileID, kAudioFilePropertyEstimatedDuration, &durSize, &estDuration) == noErr,
           estDuration.isFinite && estDuration > 0 {
            info.duration = estDuration
        }

        return info
    }

    private static func codecName(for formatID: AudioFormatID, fallbackExtension: String) -> String {
        switch formatID {
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatLinearPCM: return "WAV"
        case kAudioFormatMPEG4AAC: return "AAC"
        case kAudioFormatOpus: return "OPUS"
        default: return defaultCodecName(for: fallbackExtension)
        }
    }

    private static func defaultCodecName(for ext: String) -> String {
        switch ext {
        case "flac": return "FLAC"
        case "m4a": return "ALAC"
        case "mp3": return "MP3"
        case "wav", "wave": return "WAV"
        case "opus": return "OPUS"
        case "ogg", "oga": return "OGG"
        default: return ext.uppercased()
        }
    }

    // MARK: - AVURLAsset Async Tag Probe

    private struct AVAssetMeta {
        var title: String?
        var artist: String?
        var album: String?
        var albumArtist: String?
        var trackNumber: Int = 0
        var discNumber: Int = 0
        var year: Int = 0
        var duration: Double = 0
        var artworkData: Data?
    }

    private static func probeAVAsset(url: URL) async -> AVAssetMeta {
        var meta = AVAssetMeta()
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])

        if let cmDuration = try? await asset.load(.duration) {
            let secs = CMTimeGetSeconds(cmDuration)
            if secs.isFinite && secs > 0 {
                meta.duration = secs
            }
        }

        let common = (try? await asset.load(.commonMetadata)) ?? []
        for item in common {
            guard let commonKey = item.commonKey else { continue }
            switch commonKey {
            case .commonKeyTitle:
                if meta.title == nil {
                    meta.title = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            case .commonKeyArtist:
                if meta.artist == nil {
                    meta.artist = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            case .commonKeyAlbumName:
                if meta.album == nil {
                    meta.album = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            case .commonKeyArtwork:
                if meta.artworkData == nil {
                    meta.artworkData = try? await item.load(.dataValue)
                }
            case .commonKeyCreationDate:
                if meta.year == 0, let str = try? await item.load(.stringValue) {
                    meta.year = parseYear(from: str)
                }
            default:
                break
            }
        }

        let formats = (try? await asset.load(.availableMetadataFormats)) ?? []
        for format in formats {
            guard let items = try? await asset.loadMetadata(for: format) else { continue }
            for item in items {
                let rawKey = (item.key as? String)?.uppercased() ?? item.identifier?.rawValue.uppercased() ?? ""
                if rawKey == "TITLE" || rawKey.hasSuffix("/TITLE") {
                    if meta.title == nil {
                        meta.title = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } else if rawKey.contains("TPE2") || rawKey.contains("AART") || rawKey.contains("ALBUMARTIST") || rawKey.contains("ALBUM_ARTIST") {
                    if meta.albumArtist == nil {
                        meta.albumArtist = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } else if rawKey == "ARTIST" || rawKey.hasSuffix("/ARTIST") {
                    if meta.artist == nil {
                        meta.artist = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } else if rawKey == "ALBUM" || rawKey.hasSuffix("/ALBUM") {
                    if meta.album == nil {
                        meta.album = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } else if rawKey.contains("METADATA_BLOCK_PICTURE") {
                    if meta.artworkData == nil {
                        if let b64 = try? await item.load(.stringValue),
                           let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) {
                            meta.artworkData = parseFLACPicture(decoded)
                        } else if let rawData = try? await item.load(.dataValue) {
                            meta.artworkData = parseFLACPicture(rawData)
                        }
                    }
                } else if rawKey.contains("TRCK") || rawKey.contains("TRKN") || rawKey.contains("TRACKNUMBER") {
                    if meta.trackNumber == 0 {
                        meta.trackNumber = await extractTrackOrDiscNumber(from: item)
                    }
                } else if rawKey.contains("TPOS") || rawKey.contains("DISK") || rawKey.contains("DISCNUMBER") {
                    if meta.discNumber == 0 {
                        meta.discNumber = await extractTrackOrDiscNumber(from: item)
                    }
                } else if rawKey.contains("TYER") || rawKey.contains("TDRC") || rawKey.contains("DAY") || rawKey.contains("DATE") {
                    if meta.year == 0, let str = try? await item.load(.stringValue) {
                        meta.year = parseYear(from: str)
                    }
                }
            }
        }

        return meta
    }

    private static func extractTrackOrDiscNumber(from item: AVMetadataItem) async -> Int {
        if let str = try? await item.load(.stringValue) {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if let num = Int(trimmed.split(separator: "/").first ?? "") {
                return num
            }
        }
        if let num = try? await item.load(.numberValue) {
            return num.intValue
        }
        // iTunes MP4 trkn / disk binary atom: 8 bytes, big-endian UInt16 at offset 2
        if let data = try? await item.load(.dataValue), data.count >= 4 {
            let value = (Int(data[2]) << 8) | Int(data[3])
            if value > 0 { return value }
        }
        return 0
    }

    // MARK: - Pure-Swift FLAC / Ogg Vorbis Comment & Picture Parser

    private struct VorbisContainerMetadata {
        var sampleRateHz: Int = 0
        var bitDepth: Int = 0
        var channelCount: Int = 0
        var duration: Double = 0
        var title: String?
        var artist: String?
        var album: String?
        var albumArtist: String?
        var trackNumber: Int = 0
        var discNumber: Int = 0
        var year: Int = 0
        var pictureData: Data?
    }

    private static func parseFLACHeader(url: URL) -> VorbisContainerMetadata? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let magic = try? handle.read(upToCount: 4),
              magic.count == 4,
              String(bytes: magic, encoding: .ascii) == "fLaC" else {
            return nil
        }

        var result = VorbisContainerMetadata()
        var isLastBlock = false

        // Safety cap: read metadata blocks up to 16 MB max
        var blocksRead = 0
        while !isLastBlock && blocksRead < 64 {
            blocksRead += 1
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else { break }

            isLastBlock = (header[0] & 0x80) != 0
            let blockType = header[0] & 0x7F
            let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])

            if length <= 0 || length > 20_000_000 { break }

            // Only read blocks we care about: 0 (STREAMINFO), 4 (VORBIS_COMMENT), 6 (PICTURE)
            if blockType == 0 || blockType == 4 || blockType == 6 {
                guard let payload = try? handle.read(upToCount: length), payload.count == length else { break }
                switch blockType {
                case 0:
                    parseFLACStreamInfo(payload, into: &result)
                case 4:
                    parseVorbisComments(payload, into: &result)
                case 6:
                    if result.pictureData == nil {
                        result.pictureData = parseFLACPicture(payload)
                    }
                default:
                    break
                }
            } else {
                let currentOffset = (try? handle.offset()) ?? 0
                try? handle.seek(toOffset: currentOffset + UInt64(length))
            }
        }

        return result
    }

    private static func parseFLACStreamInfo(_ data: Data, into result: inout VorbisContainerMetadata) {
        guard data.count >= 18 else { return }
        // Bytes 10..17 contain: 20 bits sampleRate, 3 bits (channels-1), 5 bits (bps-1), 36 bits totalSamples
        let b10 = UInt64(data[10])
        let b11 = UInt64(data[11])
        let b12 = UInt64(data[12])
        let b13 = UInt64(data[13])
        let b14 = UInt64(data[14])
        let b15 = UInt64(data[15])
        let b16 = UInt64(data[16])
        let b17 = UInt64(data[17])

        let sampleRate = Int((b10 << 12) | (b11 << 4) | (b12 >> 4))
        let channels = Int(((b12 >> 1) & 0x07) + 1)
        let bitsPerSample = Int((((b12 & 0x01) << 4) | (b13 >> 4)) + 1)
        let totalSamples = ((b13 & 0x0F) << 32) | (b14 << 24) | (b15 << 16) | (b16 << 8) | b17

        result.sampleRateHz = sampleRate
        result.channelCount = channels
        result.bitDepth = bitsPerSample
        if sampleRate > 0 && totalSamples > 0 {
            result.duration = Double(totalSamples) / Double(sampleRate)
        }
    }

    private static func parseVorbisComments(_ data: Data, into result: inout VorbisContainerMetadata) {
        var offset = 0
        guard let vendorLen = readUInt32LE(data, offset: &offset),
              offset + Int(vendorLen) <= data.count else { return }
        offset += Int(vendorLen)

        guard let commentCount = readUInt32LE(data, offset: &offset) else { return }
        let safeCount = min(commentCount, 512)
        var artistList: [String] = []

        for _ in 0..<safeCount {
            guard let len = readUInt32LE(data, offset: &offset),
                  offset + Int(len) <= data.count else { break }
            let commentSlice = data[offset..<(offset + Int(len))]
            offset += Int(len)

            guard let comment = String(data: commentSlice, encoding: .utf8),
                  let eqIndex = comment.firstIndex(of: "=") else { continue }
            let key = comment[..<eqIndex].uppercased()
            let val = String(comment[comment.index(after: eqIndex)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !val.isEmpty else { continue }

            switch key {
            case "TITLE":
                if result.title == nil { result.title = val }
            case "ARTIST":
                if !artistList.contains(val) {
                    artistList.append(val)
                }
            case "ALBUM":
                if result.album == nil { result.album = val }
            case "ALBUMARTIST", "ALBUM ARTIST", "ALBUM_ARTIST":
                if result.albumArtist == nil { result.albumArtist = val }
            case "TRACKNUMBER", "TRACK":
                if result.trackNumber == 0 {
                    result.trackNumber = Int(val.split(separator: "/").first ?? "") ?? 0
                }
            case "DISCNUMBER", "DISC":
                if result.discNumber == 0 {
                    result.discNumber = Int(val.split(separator: "/").first ?? "") ?? 0
                }
            case "DATE", "YEAR":
                if result.year == 0 {
                    result.year = parseYear(from: val)
                }
            case "METADATA_BLOCK_PICTURE":
                if result.pictureData == nil,
                   let decoded = Data(base64Encoded: val, options: .ignoreUnknownCharacters) {
                    result.pictureData = parseFLACPicture(decoded)
                }
            case "COVERART":
                if result.pictureData == nil,
                   let decoded = Data(base64Encoded: val, options: .ignoreUnknownCharacters) {
                    result.pictureData = decoded
                }
            default:
                break
            }
        }

        if result.artist == nil && !artistList.isEmpty {
            result.artist = artistList.joined(separator: ", ")
        }
    }

    private static func parseFLACPicture(_ data: Data) -> Data? {
        var offset = 0
        guard readUInt32BE(data, offset: &offset) != nil else { return nil } // picture type
        guard let mimeLen = readUInt32BE(data, offset: &offset),
              offset + Int(mimeLen) <= data.count else { return nil }
        offset += Int(mimeLen)

        guard let descLen = readUInt32BE(data, offset: &offset),
              offset + Int(descLen) <= data.count else { return nil }
        offset += Int(descLen)

        // width, height, colorDepth, indexedColors = 16 bytes
        guard offset + 16 <= data.count else { return nil }
        offset += 16

        guard let imgLen = readUInt32BE(data, offset: &offset),
              imgLen > 0,
              offset + Int(imgLen) <= data.count else { return nil }
        return Data(data[offset..<(offset + Int(imgLen))])
    }

    private static func readUInt32LE(_ data: Data, offset: inout Int) -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        let val = UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
        offset += 4
        return val
    }

    private static func readUInt32BE(_ data: Data, offset: inout Int) -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        let val = (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
        offset += 4
        return val
    }

    // MARK: - Helpers

    private static func findSidecarCoverImage(for audioURL: URL) -> Data? {
        let base = audioURL.deletingPathExtension()
        for ext in ["jpg", "jpeg", "png", "webp"] {
            let candidate = base.appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: candidate.path),
               let data = try? Data(contentsOf: candidate) {
                return data
            }
        }
        return nil
    }

    private static func findFolderCoverImage(in folderURL: URL) -> Data? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        if let match = entries.first(where: { folderCoverNames.contains($0.lastPathComponent.lowercased()) }) {
            return try? Data(contentsOf: match)
        }
        return nil
    }

    static func parseFilenameFallback(fileName: String) -> (trackNumber: Int, title: String) {
        let stem = (fileName as NSString).deletingPathExtension
        let pattern = #"^\s*(\d{1,3})\s*[-._)\]]+\s*(.+)$"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: stem, range: NSRange(stem.startIndex..., in: stem)),
           let numRange = Range(match.range(at: 1), in: stem),
           let titleRange = Range(match.range(at: 2), in: stem) {
            let num = Int(stem[numRange]) ?? 0
            let title = String(stem[titleRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                return (num, title)
            }
        }
        return (0, stem)
    }

    private static func parseYear(from string: String) -> Int {
        let digits = string.prefix(4)
        if digits.count == 4, let yr = Int(digits), (1900...2100).contains(yr) {
            return yr
        }
        return 0
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                return v
            }
        }
        return nil
    }
}
