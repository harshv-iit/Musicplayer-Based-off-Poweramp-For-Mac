//
//  ReplayGainReader.swift
//  PowerampMac
//
//  Stage 1 ReplayGain 2.0 (-18 LUFS) and RFC 7845 Opus R128_* (-23 LUFS -> -18 LUFS)
//  container tag reader and gain multiplier resolver.
//

import Foundation

nonisolated enum ReplayGainMode: String, CaseIterable, Sendable, Codable, Identifiable {
    case track
    case album
    case trackFallbackAlbum
    case albumFallbackTrack

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .track: "Track"
        case .album: "Album"
        case .trackFallbackAlbum: "Track (fallback Album)"
        case .albumFallbackTrack: "Album (fallback Track)"
        }
    }

    var shortName: String {
        switch self {
        case .track: "TRK"
        case .album: "ALB"
        case .trackFallbackAlbum: "T→A"
        case .albumFallbackTrack: "A→T"
        }
    }
}

nonisolated struct ReplayGainSettings: Equatable, Sendable, Codable {
    static let minPreampDB: Double = -16.0
    static let maxPreampDB: Double = 16.0

    var enabled: Bool = true
    var mode: ReplayGainMode = .trackFallbackAlbum
    var rgPreampDB: Double = 0.0
    var untaggedPreampDB: Double = 0.0
    var preventClipping: Bool = true

    static let `default` = ReplayGainSettings()

    static func clampedPreampDB(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(maxPreampDB, max(minPreampDB, value))
    }

    func sanitized() -> ReplayGainSettings {
        ReplayGainSettings(
            enabled: enabled,
            mode: mode,
            rgPreampDB: Self.clampedPreampDB(rgPreampDB),
            untaggedPreampDB: Self.clampedPreampDB(untaggedPreampDB),
            preventClipping: preventClipping
        )
    }

    private static let enabledKey = "PowerampMac.rg.enabled"
    private static let modeKey = "PowerampMac.rg.mode"
    private static let rgPreampKey = "PowerampMac.rg.rgPreampDB"
    private static let untaggedPreampKey = "PowerampMac.rg.untaggedPreampDB"
    private static let preventClippingKey = "PowerampMac.rg.preventClipping"

    static func load(from defaults: UserDefaults = .standard) -> ReplayGainSettings {
        var s = ReplayGainSettings.default
        if defaults.object(forKey: enabledKey) != nil {
            s.enabled = defaults.bool(forKey: enabledKey)
        }
        if let rawMode = defaults.string(forKey: modeKey),
           let parsedMode = ReplayGainMode(rawValue: rawMode) {
            s.mode = parsedMode
        }
        if defaults.object(forKey: rgPreampKey) != nil {
            s.rgPreampDB = clampedPreampDB(defaults.double(forKey: rgPreampKey))
        }
        if defaults.object(forKey: untaggedPreampKey) != nil {
            s.untaggedPreampDB = clampedPreampDB(defaults.double(forKey: untaggedPreampKey))
        }
        if defaults.object(forKey: preventClippingKey) != nil {
            s.preventClipping = defaults.bool(forKey: preventClippingKey)
        }
        return s
    }

    func save(to defaults: UserDefaults = .standard) {
        let clean = sanitized()
        defaults.set(clean.enabled, forKey: Self.enabledKey)
        defaults.set(clean.mode.rawValue, forKey: Self.modeKey)
        defaults.set(clean.rgPreampDB, forKey: Self.rgPreampKey)
        defaults.set(clean.untaggedPreampDB, forKey: Self.untaggedPreampKey)
        defaults.set(clean.preventClipping, forKey: Self.preventClippingKey)
    }
}

nonisolated struct ReplayGainBreakdown: Equatable, Sendable {
    let isEnabled: Bool
    let hasUsableTag: Bool
    let selectedTagSource: String
    let rawTagGainDB: Double?
    let peak: Double?
    let isOpusR128: Bool
    let opusHeaderOutputGainDB: Double
    let userPreampDB: Double
    let unclampedGainDB: Double
    let clippingClampDB: Double
    let wasClipped: Bool
    let finalGainDB: Double
    let linearGain: Float

    static let off = ReplayGainBreakdown(
        isEnabled: false,
        hasUsableTag: false,
        selectedTagSource: "Off",
        rawTagGainDB: nil,
        peak: nil,
        isOpusR128: false,
        opusHeaderOutputGainDB: 0.0,
        userPreampDB: 0.0,
        unclampedGainDB: 0.0,
        clippingClampDB: 0.0,
        wasClipped: false,
        finalGainDB: 0.0,
        linearGain: 1.0
    )
}

nonisolated struct ReplayGainMetadata: Equatable, Sendable {
    var trackGainDB: Double?
    var albumGainDB: Double?
    var trackPeak: Double?
    var albumPeak: Double?
    var isOpusR128: Bool = false
    var opusHeaderOutputGainDB: Double = 0.0

    var hasAnyGainTag: Bool {
        trackGainDB != nil || albumGainDB != nil
    }
}

nonisolated enum ReplayGainReader {
    /// Empirically verified against `AVAudioFile` / CoreAudio Opus decoder on macOS:
    /// `AVAudioFile` ignores `OpusHead.output_gain` and outputs unity gain regardless of header `output_gain`.
    /// Per RFC 7845 §5.1–5.2, when the decoder does not apply `output_gain`, the player must apply
    /// `output_gain` + `R128_*_GAIN` (never double-applying if a decoder already applies `output_gain`).
    static let opusDecoderAppliesHeaderOutputGain = false

    static let opusToReplayGainShiftDB: Double = 5.0 // -23 LUFS (EBU R128) -> -18 LUFS (ReplayGain)

    static func readMetadata(
        from url: URL,
        decoderAppliesOpusHeaderOutputGain: Bool = opusDecoderAppliesHeaderOutputGain
    ) -> ReplayGainMetadata {
        let ext = url.pathExtension.lowercased()

        if ext == "opus" || ext == "ogg" || ext == "oga" {
            if let opusInfo = OggOpusParser.extractOpusInfo(from: url, includeTagsPayload: true) {
                return parseOpusMetadata(
                    opusInfo: opusInfo,
                    decoderAppliesHeaderOutputGain: decoderAppliesOpusHeaderOutputGain
                )
            }
            if ext == "ogg" || ext == "oga",
               let vorbisPayload = extractOggVorbisCommentsPayload(from: url) {
                var meta = ReplayGainMetadata()
                parseVorbisComments(vorbisPayload, into: &meta, isOpus: false, opusOutputGainDB: 0, decoderAppliesHeaderOutputGain: false)
                return meta
            }
            return ReplayGainMetadata()
        }

        if ext == "flac" {
            return parseFLACReplayGain(from: url)
        }

        if ext == "mp3" || ext == "wav" || ext == "wave" || ext == "aif" || ext == "aiff" {
            return parseID3v2ReplayGain(from: url)
        }

        if ext == "m4a" || ext == "mp4" || ext == "m4b" || ext == "aac" {
            return parseMP4ReplayGain(from: url)
        }

        return ReplayGainMetadata()
    }

    /// Resolves the full Stage 1 ReplayGain math breakdown and linear float gain multiplier.
    static func resolveBreakdown(metadata: ReplayGainMetadata?, settings: ReplayGainSettings) -> ReplayGainBreakdown {
        let clean = settings.sanitized()
        let isOpusR128 = metadata?.isOpusR128 ?? false
        let opusHeaderDB = metadata?.opusHeaderOutputGainDB ?? 0.0

        guard clean.enabled else {
            return ReplayGainBreakdown(
                isEnabled: false,
                hasUsableTag: metadata?.hasAnyGainTag ?? false,
                selectedTagSource: "Off",
                rawTagGainDB: metadata?.trackGainDB ?? metadata?.albumGainDB,
                peak: metadata?.trackPeak ?? metadata?.albumPeak,
                isOpusR128: isOpusR128,
                opusHeaderOutputGainDB: opusHeaderDB,
                userPreampDB: 0.0,
                unclampedGainDB: 0.0,
                clippingClampDB: 0.0,
                wasClipped: false,
                finalGainDB: 0.0,
                linearGain: 1.0
            )
        }

        let selectedGainDB: Double?
        let selectedPeak: Double?
        let baseLabel: String

        if let meta = metadata {
            switch clean.mode {
            case .track:
                selectedGainDB = meta.trackGainDB
                selectedPeak = meta.trackPeak
                baseLabel = "Track"
            case .album:
                selectedGainDB = meta.albumGainDB
                selectedPeak = meta.albumPeak ?? meta.trackPeak
                baseLabel = "Album"
            case .trackFallbackAlbum:
                if let trackGain = meta.trackGainDB {
                    selectedGainDB = trackGain
                    selectedPeak = meta.trackPeak
                    baseLabel = "Track"
                } else if let albumGain = meta.albumGainDB {
                    selectedGainDB = albumGain
                    selectedPeak = meta.albumPeak ?? meta.trackPeak
                    baseLabel = "Album (fallback)"
                } else {
                    selectedGainDB = nil
                    selectedPeak = nil
                    baseLabel = "Untagged"
                }
            case .albumFallbackTrack:
                if let albumGain = meta.albumGainDB {
                    selectedGainDB = albumGain
                    selectedPeak = meta.albumPeak ?? meta.trackPeak
                    baseLabel = "Album"
                } else if let trackGain = meta.trackGainDB {
                    selectedGainDB = trackGain
                    selectedPeak = meta.trackPeak
                    baseLabel = "Track (fallback)"
                } else {
                    selectedGainDB = nil
                    selectedPeak = nil
                    baseLabel = "Untagged"
                }
            }
        } else {
            selectedGainDB = nil
            selectedPeak = nil
            baseLabel = "Untagged"
        }

        guard let gainDB = selectedGainDB, gainDB.isFinite else {
            let preamp = clean.untaggedPreampDB
            return ReplayGainBreakdown(
                isEnabled: true,
                hasUsableTag: false,
                selectedTagSource: "Untagged",
                rawTagGainDB: nil,
                peak: nil,
                isOpusR128: isOpusR128,
                opusHeaderOutputGainDB: opusHeaderDB,
                userPreampDB: preamp,
                unclampedGainDB: preamp,
                clippingClampDB: 0.0,
                wasClipped: false,
                finalGainDB: preamp,
                linearGain: dbToLinearFloat(preamp)
            )
        }

        let tagLabel = isOpusR128 ? "R128 \(baseLabel)" : baseLabel
        let preamp = clean.rgPreampDB
        let unclampedDB = gainDB + preamp
        var finalDB = unclampedDB
        var clampDB = 0.0
        var wasClipped = false

        if clean.preventClipping,
           let peak = selectedPeak,
           peak.isFinite,
           peak > 0 {
            let ceilingDB = -20.0 * log10(peak)
            if ceilingDB.isFinite && finalDB > ceilingDB {
                clampDB = ceilingDB - finalDB
                finalDB = ceilingDB
                wasClipped = true
            }
        }

        return ReplayGainBreakdown(
            isEnabled: true,
            hasUsableTag: true,
            selectedTagSource: tagLabel,
            rawTagGainDB: gainDB,
            peak: selectedPeak,
            isOpusR128: isOpusR128,
            opusHeaderOutputGainDB: opusHeaderDB,
            userPreampDB: preamp,
            unclampedGainDB: unclampedDB,
            clippingClampDB: clampDB,
            wasClipped: wasClipped,
            finalGainDB: finalDB,
            linearGain: dbToLinearFloat(finalDB)
        )
    }

    /// Resolves the linear float gain multiplier to apply right before DSP processing.
    static func resolveLinearGain(metadata: ReplayGainMetadata?, settings: ReplayGainSettings) -> Float {
        resolveBreakdown(metadata: metadata, settings: settings).linearGain
    }

    // MARK: - Tag Value Parsers

    /// Parses `"REPLAYGAIN_*_GAIN"` strings such as `"-6.42 dB"`, `"+1.50dB"`, `"-3.2"`.
    static func parseGainDB(_ raw: String) -> Double? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasSuffix("db") {
            cleaned = String(cleaned.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let value = Double(cleaned), value.isFinite else { return nil }
        return value
    }

    /// Parses `"REPLAYGAIN_*_PEAK"` positive float values such as `"0.988123"`.
    static func parsePeak(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(cleaned), value.isFinite, value > 0 else { return nil }
        return value
    }

    /// Parses RFC 7845 `R128_*_GAIN` Q7.8 integer strings (e.g. `"-1536"` -> `-6.0 dB` at -23 LUFS).
    /// Returns raw dB relative to -23 LUFS (before the +5.0 dB ReplayGain shift).
    static func parseR128Q78(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let intVal = Int(cleaned), intVal >= Int(Int16.min), intVal <= Int(Int16.max) else {
            return nil
        }
        return Double(intVal) / 256.0
    }

    static func dbToLinearFloat(_ db: Double) -> Float {
        guard db.isFinite else { return 1.0 }
        let linear = pow(10.0, db / 20.0)
        return linear.isFinite && linear >= 0 ? Float(linear) : 1.0
    }

    // MARK: - Opus & Vorbis Comments

    static func parseOpusMetadata(
        opusInfo: OpusFileInfo,
        decoderAppliesHeaderOutputGain: Bool = opusDecoderAppliesHeaderOutputGain
    ) -> ReplayGainMetadata {
        let outputGainDB = opusInfo.outputGainDB
        var meta = ReplayGainMetadata(opusHeaderOutputGainDB: outputGainDB)
        if let payload = opusInfo.opusTagsPayload {
            parseVorbisComments(
                payload,
                into: &meta,
                isOpus: true,
                opusOutputGainDB: outputGainDB,
                decoderAppliesHeaderOutputGain: decoderAppliesHeaderOutputGain
            )
        }
        return meta
    }

    private static func parseVorbisComments(
        _ data: Data,
        into meta: inout ReplayGainMetadata,
        isOpus: Bool,
        opusOutputGainDB: Double,
        decoderAppliesHeaderOutputGain: Bool
    ) {
        var offset = 0
        guard let vendorLen = readUInt32LE(data, offset: &offset),
              offset + Int(vendorLen) <= data.count else { return }
        offset += Int(vendorLen)

        guard let commentCount = readUInt32LE(data, offset: &offset) else { return }
        let safeCount = min(commentCount, 1024)

        var r128TrackRawDB: Double?
        var r128AlbumRawDB: Double?
        var strayRGTrackDB: Double?
        var strayRGAlbumDB: Double?

        for _ in 0..<safeCount {
            guard let len = readUInt32LE(data, offset: &offset),
                  offset + Int(len) <= data.count else { break }
            let slice = data[offset..<(offset + Int(len))]
            offset += Int(len)

            guard let comment = String(data: slice, encoding: .utf8),
                  let eqIdx = comment.firstIndex(of: "=") else { continue }
            let key = comment[..<eqIdx].uppercased()
            let val = String(comment[comment.index(after: eqIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !val.isEmpty else { continue }

            switch key {
            case "R128_TRACK_GAIN":
                if r128TrackRawDB == nil { r128TrackRawDB = parseR128Q78(val) }
            case "R128_ALBUM_GAIN":
                if r128AlbumRawDB == nil { r128AlbumRawDB = parseR128Q78(val) }
            case "REPLAYGAIN_TRACK_GAIN":
                if strayRGTrackDB == nil { strayRGTrackDB = parseGainDB(val) }
            case "REPLAYGAIN_ALBUM_GAIN":
                if strayRGAlbumDB == nil { strayRGAlbumDB = parseGainDB(val) }
            case "REPLAYGAIN_TRACK_PEAK":
                if meta.trackPeak == nil { meta.trackPeak = parsePeak(val) }
            case "REPLAYGAIN_ALBUM_PEAK":
                if meta.albumPeak == nil { meta.albumPeak = parsePeak(val) }
            default:
                break
            }
        }

        let headerCompensation = decoderAppliesHeaderOutputGain ? 0.0 : opusOutputGainDB

        if isOpus {
            // Prefer RFC 7845 R128_* over stray REPLAYGAIN_* on .opus files.
            if let r128Track = r128TrackRawDB {
                meta.trackGainDB = r128Track + opusToReplayGainShiftDB + headerCompensation
                meta.isOpusR128 = true
            } else if let rgTrack = strayRGTrackDB {
                meta.trackGainDB = rgTrack + headerCompensation
            }

            if let r128Album = r128AlbumRawDB {
                meta.albumGainDB = r128Album + opusToReplayGainShiftDB + headerCompensation
                meta.isOpusR128 = true
            } else if let rgAlbum = strayRGAlbumDB {
                meta.albumGainDB = rgAlbum + headerCompensation
            }
        } else {
            meta.trackGainDB = strayRGTrackDB
            meta.albumGainDB = strayRGAlbumDB
        }
    }

    // MARK: - FLAC Reader

    private static func parseFLACReplayGain(from url: URL) -> ReplayGainMetadata {
        var meta = ReplayGainMetadata()
        guard let handle = try? FileHandle(forReadingFrom: url) else { return meta }
        defer { try? handle.close() }

        guard let magic = try? handle.read(upToCount: 4),
              magic.count == 4,
              String(bytes: magic, encoding: .ascii) == "fLaC" else {
            return meta
        }

        var isLastBlock = false
        var blocksRead = 0
        while !isLastBlock && blocksRead < 64 {
            blocksRead += 1
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else { break }
            isLastBlock = (header[0] & 0x80) != 0
            let blockType = header[0] & 0x7F
            let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
            guard length > 0, length <= 20_000_000 else { break }

            if blockType == 4 {
                guard let payload = try? handle.read(upToCount: length), payload.count == length else { break }
                parseVorbisComments(payload, into: &meta, isOpus: false, opusOutputGainDB: 0, decoderAppliesHeaderOutputGain: false)
                break
            } else {
                let offset = (try? handle.offset()) ?? 0
                try? handle.seek(toOffset: offset + UInt64(length))
            }
        }

        return meta
    }

    // MARK: - Ogg Vorbis Comment Packet Reader

    static func extractOggVorbisCommentsPayload(from url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let oggMagic = Data("OggS".utf8)
        let vorbisCommentMagic = Data([0x03]) + Data("vorbis".utf8)
        var packetIndex = 0
        var currentPacket = Data()
        var pagesRead = 0

        while pagesRead < 8192 {
            pagesRead += 1
            guard let header = try? handle.read(upToCount: 27), header.count == 27,
                  header.prefix(4) == oggMagic, header[4] == 0 else {
                break
            }
            let segCount = Int(header[26])
            guard let segTable = try? handle.read(upToCount: segCount), segTable.count == segCount else {
                break
            }
            let payloadSize = segTable.reduce(0) { $0 + Int($1) }
            guard payloadSize >= 0, payloadSize <= 100_000 else { break }

            let payload: Data
            if payloadSize > 0 {
                guard let read = try? handle.read(upToCount: payloadSize), read.count == payloadSize else { break }
                payload = read
            } else {
                payload = Data()
            }

            var payloadOffset = 0
            for segByte in segTable {
                let segLen = Int(segByte)
                if segLen > 0 {
                    let end = min(payloadOffset + segLen, payload.count)
                    if packetIndex == 1 {
                        currentPacket.append(payload[payloadOffset..<end])
                    }
                    payloadOffset = end
                }
                if segLen < 255 {
                    if packetIndex == 1 {
                        guard currentPacket.starts(with: vorbisCommentMagic) else { return nil }
                        return Data(currentPacket.dropFirst(vorbisCommentMagic.count))
                    }
                    packetIndex += 1
                    currentPacket.removeAll(keepingCapacity: true)
                    if packetIndex > 1 { return nil }
                }
            }

            if currentPacket.count > 20_000_000 {
                break
            }
        }
        return nil
    }

    // MARK: - ID3v2 (MP3 / WAV / AIFF) TXXX Reader

    private static func parseID3v2ReplayGain(from url: URL) -> ReplayGainMetadata {
        var meta = ReplayGainMetadata()
        guard let handle = try? FileHandle(forReadingFrom: url) else { return meta }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 10),
              header.count == 10,
              header[0] == 0x49, header[1] == 0x44, header[2] == 0x33 else { // "ID3"
            return meta
        }

        let majorVersion = header[3]
        guard majorVersion >= 2 && majorVersion <= 4 else { return meta }
        let flags = header[5]
        let tagSize = readSynchsafeUInt32(header, at: 6)
        guard tagSize > 0, tagSize <= 32_000_000 else { return meta }

        guard let rawTagData = try? handle.read(upToCount: Int(tagSize)), !rawTagData.isEmpty else {
            return meta
        }

        // Handle tag-level unsynchronisation flag (0x80) for v2.3 if needed
        let tagData: Data
        if majorVersion == 3 && (flags & 0x80) != 0 {
            tagData = removeUnsynchronisation(rawTagData)
        } else {
            tagData = rawTagData
        }

        var offset = 0
        // Skip optional extended header (flag 0x40 in v2.3/v2.4)
        if (majorVersion == 3 || majorVersion == 4) && (flags & 0x40) != 0 {
            guard offset + 4 <= tagData.count else { return meta }
            if majorVersion == 4 {
                let extSize = Int(readSynchsafeUInt32(tagData, at: offset))
                offset += max(4, extSize)
            } else {
                let extSize = Int(readUInt32BE(tagData, at: offset))
                offset += 4 + extSize
            }
        }

        while offset < tagData.count {
            if tagData[offset] == 0 { break } // padding

            if majorVersion == 2 {
                guard offset + 6 <= tagData.count else { break }
                let frameID = String(bytes: tagData[offset..<(offset + 3)], encoding: .ascii) ?? ""
                let frameSize = (Int(tagData[offset + 3]) << 16)
                    | (Int(tagData[offset + 4]) << 8)
                    | Int(tagData[offset + 5])
                offset += 6
                guard frameSize > 0, offset + frameSize <= tagData.count else { break }
                if frameID == "TXX" {
                    let payload = Data(tagData[offset..<(offset + frameSize)])
                    applyID3TXXXPayload(payload, into: &meta)
                }
                offset += frameSize
            } else {
                guard offset + 10 <= tagData.count else { break }
                let frameID = String(bytes: tagData[offset..<(offset + 4)], encoding: .ascii) ?? ""
                let frameSize: Int
                if majorVersion == 4 {
                    frameSize = Int(readSynchsafeUInt32(tagData, at: offset + 4))
                } else {
                    frameSize = Int(readUInt32BE(tagData, at: offset + 4))
                }
                let frameFlags = UInt16(tagData[offset + 8]) << 8 | UInt16(tagData[offset + 9])
                offset += 10
                guard frameSize > 0, offset + frameSize <= tagData.count else { break }
                if frameID == "TXXX" {
                    var payload = Data(tagData[offset..<(offset + frameSize)])
                    if majorVersion == 4 && (frameFlags & 0x0002) != 0 {
                        payload = removeUnsynchronisation(payload)
                    }
                    applyID3TXXXPayload(payload, into: &meta)
                }
                offset += frameSize
            }
        }

        return meta
    }

    private static func applyID3TXXXPayload(_ payload: Data, into meta: inout ReplayGainMetadata) {
        guard payload.count >= 2 else { return }
        let encodingByte = payload[0]
        let body = Data(payload.dropFirst())

        let parts: (String, String)?
        switch encodingByte {
        case 0: // ISO-8859-1
            parts = splitNullTerminatedSingleByte(body, encoding: .isoLatin1)
        case 1: // UTF-16 with BOM
            parts = splitNullTerminatedUTF16(body, defaultEncoding: .utf16)
        case 2: // UTF-16BE without BOM
            parts = splitNullTerminatedUTF16(body, defaultEncoding: .utf16BigEndian)
        case 3: // UTF-8
            parts = splitNullTerminatedSingleByte(body, encoding: .utf8)
        default:
            parts = nil
        }

        guard let (rawKey, rawVal) = parts else { return }
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let val = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !val.isEmpty else { return }

        applyStandardReplayGainTag(key: key, value: val, into: &meta)
    }

    static func splitNullTerminatedSingleByte(_ data: Data, encoding: String.Encoding) -> (String, String)? {
        guard let nulIdx = data.firstIndex(of: 0) else { return nil }
        let keyData = data[..<nulIdx]
        let valStart = data.index(after: nulIdx)
        let valSlice = valStart < data.endIndex ? data[valStart...] : Data()
        let trimmedValData = valSlice.prefix(while: { $0 != 0 })
        guard let key = String(data: keyData, encoding: encoding),
              let val = String(data: Data(trimmedValData), encoding: encoding) else {
            return nil
        }
        return (key, val)
    }

    static func splitNullTerminatedUTF16(_ data: Data, defaultEncoding: String.Encoding) -> (String, String)? {
        var splitIndex: Int?
        var idx = 0
        while idx + 1 < data.count {
            if data[idx] == 0 && data[idx + 1] == 0 {
                splitIndex = idx
                break
            }
            idx += 2
        }
        guard let nulIdx = splitIndex else { return nil }
        let keyData = Data(data[..<nulIdx])
        let valStart = nulIdx + 2
        var valEnd = valStart
        while valEnd + 1 < data.count {
            if data[valEnd] == 0 && data[valEnd + 1] == 0 { break }
            valEnd += 2
        }
        let valData = valStart < data.count ? Data(data[valStart..<valEnd]) : Data()
        guard let key = decodeUTF16(keyData, defaultEncoding: defaultEncoding),
              let val = decodeUTF16(valData, defaultEncoding: defaultEncoding) else {
            return nil
        }
        return (key, val)
    }

    static func decodeUTF16(_ data: Data, defaultEncoding: String.Encoding) -> String? {
        guard !data.isEmpty else { return "" }
        if data.count >= 2 {
            if data[0] == 0xFF && data[1] == 0xFE {
                return String(data: data.dropFirst(2), encoding: .utf16LittleEndian)
            }
            if data[0] == 0xFE && data[1] == 0xFF {
                return String(data: data.dropFirst(2), encoding: .utf16BigEndian)
            }
        }
        return String(data: data, encoding: defaultEncoding)
    }

    static func removeUnsynchronisation(_ data: Data) -> Data {
        var out = Data()
        out.reserveCapacity(data.count)
        var i = 0
        while i < data.count {
            out.append(data[i])
            if data[i] == 0xFF && i + 1 < data.count && data[i + 1] == 0x00 {
                i += 2
            } else {
                i += 1
            }
        }
        return out
    }

    // MARK: - MP4 / M4A iTunes Freeform (`----`) Atom Reader

    private static func parseMP4ReplayGain(from url: URL) -> ReplayGainMetadata {
        var meta = ReplayGainMetadata()
        guard let handle = try? FileHandle(forReadingFrom: url),
              let fileSize = try? handle.seekToEnd() else {
            return meta
        }
        defer { try? handle.close() }

        guard let moov = findMP4Box(named: "moov", handle: handle, start: 0, end: fileSize) else {
            return meta
        }
        let metaBox: (payloadStart: UInt64, end: UInt64)?
        if let udta = findMP4Box(named: "udta", handle: handle, start: moov.payloadStart, end: moov.end) {
            metaBox = findMP4Box(named: "meta", handle: handle, start: udta.payloadStart, end: udta.end)
        } else {
            metaBox = findMP4Box(named: "meta", handle: handle, start: moov.payloadStart, end: moov.end)
        }
        guard let metaBox,
              metaBox.payloadStart + 4 <= metaBox.end,
              let ilst = findMP4Box(named: "ilst", handle: handle, start: metaBox.payloadStart + 4, end: metaBox.end) else {
            return meta
        }

        let ilstLength = Int(min(ilst.end - ilst.payloadStart, 16_000_000))
        guard ilstLength > 8 else { return meta }
        try? handle.seek(toOffset: ilst.payloadStart)
        guard let ilstData = try? handle.read(upToCount: ilstLength), ilstData.count == ilstLength else {
            return meta
        }

        var cursor = 0
        while cursor + 8 <= ilstData.count {
            let boxSize = Int(readUInt32BE(ilstData, at: cursor))
            guard boxSize >= 8, cursor + boxSize <= ilstData.count else { break }
            let boxType = String(bytes: ilstData[(cursor + 4)..<(cursor + 8)], encoding: .ascii) ?? ""

            if boxType == "----" {
                parseMP4FreeformAtom(ilstData[(cursor + 8)..<(cursor + boxSize)], into: &meta)
            }
            cursor += boxSize
        }

        return meta
    }

    private static func parseMP4FreeformAtom(_ data: Data.SubSequence, into meta: inout ReplayGainMetadata) {
        var cursor = data.startIndex
        var nameStr: String?
        var valueStr: String?

        while cursor + 8 <= data.endIndex {
            let boxSize = Int(readUInt32BE(Data(data[cursor..<(cursor + 4)]), at: 0))
            guard boxSize >= 8, cursor + boxSize <= data.endIndex else { break }
            let type = String(bytes: data[(cursor + 4)..<(cursor + 8)], encoding: .ascii) ?? ""
            let payloadStart = cursor + 8
            let boxEnd = cursor + boxSize

            if type == "name", payloadStart + 4 <= boxEnd {
                nameStr = String(data: data[(payloadStart + 4)..<boxEnd], encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .uppercased()
            } else if type == "data", payloadStart + 8 <= boxEnd {
                valueStr = String(data: data[(payloadStart + 8)..<boxEnd], encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            cursor += boxSize
        }

        if let nameStr, let valueStr, !valueStr.isEmpty {
            applyStandardReplayGainTag(key: nameStr, value: valueStr, into: &meta)
        }
    }

    private static func findMP4Box(
        named target: String,
        handle: FileHandle,
        start: UInt64,
        end: UInt64
    ) -> (payloadStart: UInt64, end: UInt64)? {
        var offset = start
        while offset + 8 <= end {
            try? handle.seek(toOffset: offset)
            guard let hdr = try? handle.read(upToCount: 8), hdr.count == 8 else { break }
            let size32 = UInt64(readUInt32BE(hdr, at: 0))
            let type = String(bytes: hdr[4..<8], encoding: .ascii) ?? ""

            var headerSize: UInt64 = 8
            var boxSize = size32
            if size32 == 1 {
                guard offset + 16 <= end,
                      let ext = try? handle.read(upToCount: 8), ext.count == 8 else { break }
                boxSize = readUInt64BE(ext, at: 0)
                headerSize = 16
            } else if size32 == 0 {
                boxSize = end - offset
            }

            guard boxSize >= headerSize, offset + boxSize <= end else { break }
            let boxEnd = offset + boxSize
            if type == target {
                return (offset + headerSize, boxEnd)
            }
            offset = boxEnd
        }
        return nil
    }

    // MARK: - Shared Tag Assignment & Binary Helpers

    private static func applyStandardReplayGainTag(key: String, value: String, into meta: inout ReplayGainMetadata) {
        switch key {
        case "REPLAYGAIN_TRACK_GAIN":
            if meta.trackGainDB == nil { meta.trackGainDB = parseGainDB(value) }
        case "REPLAYGAIN_ALBUM_GAIN":
            if meta.albumGainDB == nil { meta.albumGainDB = parseGainDB(value) }
        case "REPLAYGAIN_TRACK_PEAK":
            if meta.trackPeak == nil { meta.trackPeak = parsePeak(value) }
        case "REPLAYGAIN_ALBUM_PEAK":
            if meta.albumPeak == nil { meta.albumPeak = parsePeak(value) }
        default:
            break
        }
    }

    static func readUInt32LE(_ data: Data, offset: inout Int) -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        let val = UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
        offset += 4
        return val
    }

    static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        (UInt32(data[offset]) << 24)
            | (UInt32(data[offset + 1]) << 16)
            | (UInt32(data[offset + 2]) << 8)
            | UInt32(data[offset + 3])
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        var val: UInt64 = 0
        for i in 0..<8 {
            val = (val << 8) | UInt64(data[offset + i])
        }
        return val
    }

    static func readSynchsafeUInt32(_ data: Data, at offset: Int) -> UInt32 {
        ((UInt32(data[offset]) & 0x7F) << 21)
            | ((UInt32(data[offset + 1]) & 0x7F) << 14)
            | ((UInt32(data[offset + 2]) & 0x7F) << 7)
            | (UInt32(data[offset + 3]) & 0x7F)
    }
}
