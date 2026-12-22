//
//  AudioMetadataEditor.swift
//  PowerampMac
//
//  Pure-Swift container metadata inspector, editor, and lyrics injector.
//  Supports atomic read/write on FLAC (VORBIS_COMMENT), Ogg Opus (OpusTags),
//  Ogg Vorbis, and MP3 (ID3v2.3 / v2.4). MP4/M4A/ALAC are inspected read-only
//  so container chunk offsets (stco/co64) are never put at risk.
//

import AVFoundation
import Foundation

nonisolated struct EditableMetadataField: Identifiable, Hashable, Sendable {
    var id: String { "\(key)::\(occurrenceIndex)" }
    var key: String
    var value: String
    var occurrenceIndex: Int
    var isBinarySummary: Bool

    init(key: String, value: String, occurrenceIndex: Int = 0, isBinarySummary: Bool = false) {
        self.key = key
        self.value = value
        self.occurrenceIndex = occurrenceIndex
        self.isBinarySummary = isBinarySummary
    }
}

nonisolated struct AudioTagDocument: Equatable, Sendable {
    var fileURL: URL
    var formatName: String
    var canWrite: Bool
    var readOnlyReason: String?

    var title: String = ""
    var artist: String = ""
    var album: String = ""
    var albumArtist: String = ""
    var genre: String = ""
    var composer: String = ""
    var year: String = ""
    var trackNumber: String = ""
    var discNumber: String = ""
    var comment: String = ""
    var lyrics: String = ""

    var embeddedArtworkSummary: String?
    var technicalSummary: String = ""
    var rawTags: [EditableMetadataField] = []

    /// Internal preservation payloads (never displayed verbatim in UI).
    var preservedVendor: String = ""
    var preservedPictureTagValues: [String] = []
}

nonisolated enum AudioMetadataEditorError: LocalizedError, Sendable {
    case unsupportedFormat(String)
    case readOnlyContainer(String)
    case malformedContainer(String)
    case ioFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            "Editing metadata for .\(ext) files isn't supported yet."
        case .readOnlyContainer(let reason):
            reason
        case .malformedContainer(let detail):
            "Could not safely rewrite file header: \(detail)"
        case .ioFailed(let detail):
            "File write error: \(detail)"
        }
    }
}

nonisolated enum AudioMetadataEditor {
    private static let standardVorbisKeys: Set<String> = [
        "TITLE", "ARTIST", "ALBUM", "ALBUMARTIST", "ALBUM ARTIST",
        "GENRE", "COMPOSER", "DATE", "YEAR", "TRACKNUMBER", "DISCNUMBER",
        "COMMENT", "DESCRIPTION", "LYRICS", "SYNCEDLYRICS", "UNSYNCEDLYRICS"
    ]

    private static let standardID3FrameIDs: Set<String> = [
        "TIT2", "TPE1", "TALB", "TPE2", "TCON", "TCOM", "TDRC", "TYER",
        "TRCK", "TPOS", "COMM", "USLT", "SYLT", "APIC"
    ]

    // MARK: - Public API

    static func read(from url: URL, track: TrackItem? = nil) async -> AudioTagDocument {
        await Task.detached(priority: .userInitiated) {
            let ext = url.pathExtension.lowercased()
            let techSummary = buildTechnicalSummary(url: url, track: track)

            var doc: AudioTagDocument
            switch ext {
            case "flac":
                doc = readFLAC(from: url)
            case "opus":
                doc = readOgg(from: url, isOpus: true)
            case "ogg", "oga":
                doc = readOgg(from: url, isOpus: false)
            case "mp3":
                doc = readMP3(from: url)
            case "m4a", "alac", "mp4", "m4b":
                doc = await readMP4ReadOnly(from: url)
            default:
                doc = AudioTagDocument(
                    fileURL: url,
                    formatName: ext.uppercased(),
                    canWrite: false,
                    readOnlyReason: "Read-only inspection for .\(ext) files."
                )
            }
            doc.technicalSummary = techSummary
            return doc
        }.value
    }

    static func write(_ doc: AudioTagDocument, to url: URL) throws {
        guard doc.canWrite else {
            throw AudioMetadataEditorError.readOnlyContainer(
                doc.readOnlyReason ?? "This file format is currently read-only."
            )
        }
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "flac":
            try writeFLAC(doc, to: url)
        case "opus":
            try writeOgg(doc, to: url, isOpus: true)
        case "ogg", "oga":
            try writeOgg(doc, to: url, isOpus: false)
        case "mp3":
            try writeMP3(doc, to: url)
        default:
            throw AudioMetadataEditorError.unsupportedFormat(ext)
        }
    }

    static func injectLyrics(_ lyricsText: String, into url: URL) async throws {
        let trimmed = lyricsText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AudioMetadataEditorError.malformedContainer("Lyrics text is empty.")
        }
        var doc = await read(from: url)
        guard doc.canWrite else {
            throw AudioMetadataEditorError.readOnlyContainer(
                doc.readOnlyReason ?? "This container format doesn't support direct lyrics injection yet."
            )
        }
        doc.lyrics = trimmed
        try write(doc, to: url)
    }

    static func canInjectLyrics(for url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "flac", "opus", "ogg", "oga", "mp3":
            true
        default:
            false
        }
    }

    // MARK: - Technical Summary

    private static func buildTechnicalSummary(url: URL, track: TrackItem?) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attrs?[.size] as? Int64) ?? track?.fileSizeBytes ?? 0
        let sizeMB = Double(bytes) / (1024.0 * 1024.0)
        let sizeStr = bytes > 0 ? String(format: "%.1f MB", sizeMB) : ""

        var parts: [String] = []
        if let track {
            parts.append(track.formatBadgeText)
            if track.duration > 0 {
                parts.append(AudioFormatFormatter.durationString(seconds: track.duration))
            }
            if track.channelCount > 0 {
                parts.append(track.channelCount == 1 ? "Mono" : (track.channelCount == 2 ? "Stereo" : "\(track.channelCount) ch"))
            }
        }
        if !sizeStr.isEmpty {
            parts.append(sizeStr)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Vorbis Comment Codec Helpers (FLAC / Opus / Vorbis)

    private struct ParsedVorbisComments {
        var vendor: String = ""
        var pairs: [(String, String)] = []
    }

    private static func parseVorbisComments(_ data: Data) -> ParsedVorbisComments {
        var parsed = ParsedVorbisComments()
        var offset = 0
        guard let vendorLen = ReplayGainReader.readUInt32LE(data, offset: &offset),
              offset + Int(vendorLen) <= data.count else {
            return parsed
        }
        parsed.vendor = String(data: data[offset..<(offset + Int(vendorLen))], encoding: .utf8) ?? ""
        offset += Int(vendorLen)

        guard let count = ReplayGainReader.readUInt32LE(data, offset: &offset) else {
            return parsed
        }
        let safeCount = min(count, 4096)
        for _ in 0..<safeCount {
            guard let len = ReplayGainReader.readUInt32LE(data, offset: &offset),
                  len <= 20_000_000,
                  offset + Int(len) <= data.count else { break }
            let slice = data[offset..<(offset + Int(len))]
            offset += Int(len)
            guard let entry = String(data: slice, encoding: .utf8),
                  let eq = entry.firstIndex(of: "=") else { continue }
            let key = String(entry[..<eq]).uppercased()
            let val = String(entry[entry.index(after: eq)...])
            parsed.pairs.append((key, val))
        }
        return parsed
    }

    private static func populateDocument(
        _ doc: inout AudioTagDocument,
        from parsed: ParsedVorbisComments
    ) {
        doc.preservedVendor = parsed.vendor
        var occurrences: [String: Int] = [:]

        var syncedLyrics: String?
        var plainLyrics: String?

        for (key, value) in parsed.pairs {
            if key == "METADATA_BLOCK_PICTURE" {
                doc.preservedPictureTagValues.append(value)
                doc.embeddedArtworkSummary = "Embedded Picture (\(ByteCountFormatter.string(fromByteCount: Int64(value.utf8.count * 3 / 4), countStyle: .file)))"
                let occ = occurrences[key, default: 0]
                occurrences[key] = occ + 1
                doc.rawTags.append(EditableMetadataField(
                    key: key,
                    value: "[Embedded cover art · \(ByteCountFormatter.string(fromByteCount: Int64(value.utf8.count * 3 / 4), countStyle: .file))]",
                    occurrenceIndex: occ,
                    isBinarySummary: true
                ))
                continue
            }

            let occ = occurrences[key, default: 0]
            occurrences[key] = occ + 1
            doc.rawTags.append(EditableMetadataField(key: key, value: value, occurrenceIndex: occ))

            switch key {
            case "TITLE":
                doc.title = doc.title.isEmpty ? value : doc.title
            case "ARTIST":
                doc.artist = doc.artist.isEmpty ? value : "\(doc.artist), \(value)"
            case "ALBUM":
                doc.album = doc.album.isEmpty ? value : doc.album
            case "ALBUMARTIST", "ALBUM ARTIST":
                doc.albumArtist = doc.albumArtist.isEmpty ? value : doc.albumArtist
            case "GENRE":
                doc.genre = doc.genre.isEmpty ? value : "\(doc.genre), \(value)"
            case "COMPOSER":
                doc.composer = doc.composer.isEmpty ? value : "\(doc.composer), \(value)"
            case "DATE", "YEAR":
                doc.year = doc.year.isEmpty ? value : doc.year
            case "TRACKNUMBER":
                doc.trackNumber = doc.trackNumber.isEmpty ? value : doc.trackNumber
            case "DISCNUMBER":
                doc.discNumber = doc.discNumber.isEmpty ? value : doc.discNumber
            case "COMMENT", "DESCRIPTION":
                doc.comment = doc.comment.isEmpty ? value : doc.comment
            case "SYNCEDLYRICS":
                if syncedLyrics == nil { syncedLyrics = value }
            case "LYRICS":
                if plainLyrics == nil { plainLyrics = value }
            case "UNSYNCEDLYRICS":
                if plainLyrics == nil { plainLyrics = value }
            default:
                break
            }
        }
        doc.lyrics = syncedLyrics ?? plainLyrics ?? ""
    }

    private static func buildVorbisCommentsPayload(from doc: AudioTagDocument) -> Data {
        var pairs: [(String, String)] = []

        func appendIfNonEmpty(_ key: String, _ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            pairs.append((key, trimmed))
        }

        appendIfNonEmpty("TITLE", doc.title)
        appendIfNonEmpty("ARTIST", doc.artist)
        appendIfNonEmpty("ALBUM", doc.album)
        appendIfNonEmpty("ALBUMARTIST", doc.albumArtist)
        appendIfNonEmpty("GENRE", doc.genre)
        appendIfNonEmpty("COMPOSER", doc.composer)
        appendIfNonEmpty("DATE", doc.year)
        appendIfNonEmpty("TRACKNUMBER", doc.trackNumber)
        appendIfNonEmpty("DISCNUMBER", doc.discNumber)
        appendIfNonEmpty("COMMENT", doc.comment)
        appendIfNonEmpty("LYRICS", doc.lyrics)

        // Preserve any non-standard raw tags edited or kept by the user (e.g. REPLAYGAIN_*, R128_*, ISRC, ENCODER).
        for field in doc.rawTags {
            let upper = field.key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !upper.isEmpty,
                  !field.isBinarySummary,
                  upper != "METADATA_BLOCK_PICTURE",
                  !standardVorbisKeys.contains(upper) else {
                continue
            }
            pairs.append((upper, field.value))
        }

        // Preserve embedded artwork blocks byte-for-byte in Vorbis/Opus.
        for pic in doc.preservedPictureTagValues {
            pairs.append(("METADATA_BLOCK_PICTURE", pic))
        }

        var out = Data()
        let vendorData = Data(doc.preservedVendor.utf8)
        appendUInt32LE(&out, UInt32(vendorData.count))
        out.append(vendorData)
        appendUInt32LE(&out, UInt32(pairs.count))
        for (key, value) in pairs {
            let entry = Data("\(key)=\(value)".utf8)
            appendUInt32LE(&out, UInt32(entry.count))
            out.append(entry)
        }
        return out
    }

    // MARK: - FLAC Reader & Atomic Writer

    private static func readFLAC(from url: URL) -> AudioTagDocument {
        var doc = AudioTagDocument(fileURL: url, formatName: "FLAC", canWrite: true)
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            doc.canWrite = false
            doc.readOnlyReason = "Unable to open FLAC file for reading."
            return doc
        }
        defer { try? handle.close() }

        guard let magic = try? handle.read(upToCount: 4),
              String(bytes: magic, encoding: .ascii) == "fLaC" else {
            doc.canWrite = false
            doc.readOnlyReason = "Not a valid FLAC header."
            return doc
        }

        var isLast = false
        var blocksRead = 0
        while !isLast && blocksRead < 128 {
            blocksRead += 1
            guard let header = try? handle.read(upToCount: 4), header.count == 4 else { break }
            isLast = (header[0] & 0x80) != 0
            let blockType = header[0] & 0x7F
            let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
            guard length >= 0, length <= 64_000_000 else { break }

            if blockType == 4, let payload = try? handle.read(upToCount: length), payload.count == length {
                populateDocument(&doc, from: parseVorbisComments(payload))
            } else if blockType == 6 {
                doc.embeddedArtworkSummary = "FLAC Picture Block (\(ByteCountFormatter.string(fromByteCount: Int64(length), countStyle: .file)))"
                let offset = (try? handle.offset()) ?? 0
                try? handle.seek(toOffset: offset + UInt64(length))
            } else {
                let offset = (try? handle.offset()) ?? 0
                try? handle.seek(toOffset: offset + UInt64(length))
            }
        }
        return doc
    }

    private static func writeFLAC(_ doc: AudioTagDocument, to url: URL) throws {
        guard let reader = try? FileHandle(forReadingFrom: url) else {
            throw AudioMetadataEditorError.ioFailed("Could not open \(url.lastPathComponent) for reading.")
        }
        defer { try? reader.close() }

        guard let magic = try? reader.read(upToCount: 4),
              String(bytes: magic, encoding: .ascii) == "fLaC" else {
            throw AudioMetadataEditorError.malformedContainer("Missing fLaC signature.")
        }

        var preservedBlocks: [(type: UInt8, payload: Data)] = []
        var isLast = false
        var blocksRead = 0
        while !isLast && blocksRead < 128 {
            blocksRead += 1
            guard let header = try? reader.read(upToCount: 4), header.count == 4 else {
                throw AudioMetadataEditorError.malformedContainer("Truncated FLAC metadata block header.")
            }
            isLast = (header[0] & 0x80) != 0
            let blockType = header[0] & 0x7F
            let length = (Int(header[1]) << 16) | (Int(header[2]) << 8) | Int(header[3])
            guard length >= 0, length <= 64_000_000 else {
                throw AudioMetadataEditorError.malformedContainer("Invalid FLAC block length.")
            }
            guard let payload = try? reader.read(upToCount: length), payload.count == length else {
                throw AudioMetadataEditorError.malformedContainer("Truncated FLAC metadata block payload.")
            }
            if blockType != 4 {
                preservedBlocks.append((blockType, payload))
            }
        }

        let audioStartOffset = (try? reader.offset()) ?? 0
        let newVCPayload = buildVorbisCommentsPayload(from: doc)
        guard newVCPayload.count <= 0x00FF_FFFF else {
            throw AudioMetadataEditorError.malformedContainer("Metadata block exceeds 16 MB FLAC limit.")
        }
        preservedBlocks.append((4, newVCPayload))

        let (tempURL, writer) = try createTempWriter(beside: url)

        do {
            try writer.write(contentsOf: Data("fLaC".utf8))
            for (idx, block) in preservedBlocks.enumerated() {
                let lastFlag: UInt8 = (idx == preservedBlocks.count - 1) ? 0x80 : 0x00
                let len = block.payload.count
                var hdr = Data(capacity: 4)
                hdr.append(lastFlag | (block.type & 0x7F))
                hdr.append(UInt8((len >> 16) & 0xFF))
                hdr.append(UInt8((len >> 8) & 0xFF))
                hdr.append(UInt8(len & 0xFF))
                try writer.write(contentsOf: hdr)
                try writer.write(contentsOf: block.payload)
            }
            try streamCopy(from: reader, offset: audioStartOffset, to: writer)
            try writer.close()
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
        } catch {
            try? writer.close()
            try? FileManager.default.removeItem(at: tempURL)
            throw AudioMetadataEditorError.ioFailed(error.localizedDescription)
        }
    }

    // MARK: - Ogg Opus / Vorbis Reader & Atomic Writer (RFC 3533 / RFC 7845)

    private struct OggPageHeader {
        let version: UInt8
        let headerType: UInt8
        let granule: UInt64
        let serial: UInt32
        let seqNo: UInt32
        let segmentTable: [UInt8]
        let payloadOffset: UInt64
        let payloadLength: Int
        let nextPageOffset: UInt64
    }

    private static func readOgg(from url: URL, isOpus: Bool) -> AudioTagDocument {
        var doc = AudioTagDocument(
            fileURL: url,
            formatName: isOpus ? "Ogg Opus" : "Ogg Vorbis",
            canWrite: true
        )
        let payload: Data?
        if isOpus {
            payload = OggOpusParser.extractOpusTagsPayload(from: url)
        } else {
            payload = ReplayGainReader.extractOggVorbisCommentsPayload(from: url)
        }
        guard let payload else {
            doc.canWrite = false
            doc.readOnlyReason = "Could not locate comment header packet in Ogg container."
            return doc
        }
        populateDocument(&doc, from: parseVorbisComments(payload))
        return doc
    }

    private static func writeOgg(_ doc: AudioTagDocument, to url: URL, isOpus: Bool) throws {
        guard let reader = try? FileHandle(forReadingFrom: url) else {
            throw AudioMetadataEditorError.ioFailed("Could not open \(url.lastPathComponent) for reading.")
        }
        defer { try? reader.close() }

        let fileSize = (try? reader.seekToEnd()) ?? 0
        try? reader.seek(toOffset: 0)

        // Page 0: OpusHead or Vorbis ID header (kept byte-for-byte)
        guard let page0 = readOggPage(from: reader, at: 0, fileSize: fileSize) else {
            throw AudioMetadataEditorError.malformedContainer("Missing Ogg identification page.")
        }
        try reader.seek(toOffset: 0)
        guard let page0Raw = try? reader.read(upToCount: Int(page0.nextPageOffset)) else {
            throw AudioMetadataEditorError.malformedContainer("Could not read Ogg identification page.")
        }
        let streamSerial = page0.serial

        // Locate end of comment header packet (spanning 1+ pages starting at page0.nextPageOffset)
        var cursor = page0.nextPageOffset
        var commentPagesCount = 0
        var firstAudioOffset: UInt64 = cursor
        var finishedCommentPacket = false

        while cursor < fileSize && commentPagesCount < 4096 {
            guard let page = readOggPage(from: reader, at: cursor, fileSize: fileSize) else {
                throw AudioMetadataEditorError.malformedContainer("Malformed Ogg comment page.")
            }
            commentPagesCount += 1
            cursor = page.nextPageOffset
            if let lastSeg = page.segmentTable.last, lastSeg < 255 {
                finishedCommentPacket = true
                firstAudioOffset = cursor
                break
            }
        }
        guard finishedCommentPacket else {
            throw AudioMetadataEditorError.malformedContainer("Unterminated Ogg comment packet.")
        }

        // Build new comment packet with required magic prefix
        var packet = Data()
        if isOpus {
            packet.append(Data("OpusTags".utf8))
        } else {
            packet.append(0x03) // Vorbis comment packet type
            packet.append(Data("vorbis".utf8))
        }
        packet.append(buildVorbisCommentsPayload(from: doc))

        let (tempURL, writer) = try createTempWriter(beside: url)

        do {
            // Write Page 0 untouched
            try writer.write(contentsOf: page0Raw)

            // Paginate new comment packet in chunks of 255 * 255 = 65025 max or smaller 4080-byte pages
            var nextSeqNo: UInt32 = 1
            let maxChunk = 4080
            var offset = 0
            while offset < packet.count {
                let remaining = packet.count - offset
                let count = min(maxChunk, remaining)
                let slice = Data(packet[offset..<(offset + count)])
                let isFirst = (offset == 0)
                let isLast = (offset + count) >= packet.count
                let headerType: UInt8 = isFirst ? 0x00 : 0x01
                let granule: UInt64 = isLast ? 0 : UInt64.max
                let pageData = buildOggPage(
                    payload: slice,
                    terminated: isLast,
                    headerType: headerType,
                    granule: granule,
                    serial: streamSerial,
                    seqNo: nextSeqNo
                )
                try writer.write(contentsOf: pageData)
                nextSeqNo &+= 1
                offset += count
            }

            // Rewrite sequence numbers & CRC32 on every remaining audio page
            var audioCursor = firstAudioOffset
            while audioCursor < fileSize {
                guard let page = readOggPage(from: reader, at: audioCursor, fileSize: fileSize) else {
                    break
                }
                let pageLen = Int(page.nextPageOffset - audioCursor)
                try reader.seek(toOffset: audioCursor)
                guard var rawPage = try reader.read(upToCount: pageLen), rawPage.count == pageLen else {
                    break
                }
                // Update page_sequence_number (bytes 18..<22) and zero CRC (bytes 22..<26)
                rawPage[18] = UInt8(nextSeqNo & 0xFF)
                rawPage[19] = UInt8((nextSeqNo >> 8) & 0xFF)
                rawPage[20] = UInt8((nextSeqNo >> 16) & 0xFF)
                rawPage[21] = UInt8((nextSeqNo >> 24) & 0xFF)
                rawPage[22] = 0; rawPage[23] = 0; rawPage[24] = 0; rawPage[25] = 0
                let crc = oggCRC32(rawPage)
                rawPage[22] = UInt8(crc & 0xFF)
                rawPage[23] = UInt8((crc >> 8) & 0xFF)
                rawPage[24] = UInt8((crc >> 16) & 0xFF)
                rawPage[25] = UInt8((crc >> 24) & 0xFF)

                try writer.write(contentsOf: rawPage)
                nextSeqNo &+= 1
                audioCursor = page.nextPageOffset
            }

            try writer.close()
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
        } catch {
            try? writer.close()
            try? FileManager.default.removeItem(at: tempURL)
            throw AudioMetadataEditorError.ioFailed(error.localizedDescription)
        }
    }

    private static func readOggPage(from handle: FileHandle, at offset: UInt64, fileSize: UInt64) -> OggPageHeader? {
        guard offset + 27 <= fileSize else { return nil }
        try? handle.seek(toOffset: offset)
        guard let hdr = try? handle.read(upToCount: 27), hdr.count == 27,
              hdr[0] == 0x4F, hdr[1] == 0x67, hdr[2] == 0x67, hdr[3] == 0x53 else { // "OggS"
            return nil
        }
        let segCount = Int(hdr[26])
        guard offset + 27 + UInt64(segCount) <= fileSize else { return nil }
        guard let segData = try? handle.read(upToCount: segCount), segData.count == segCount else {
            return nil
        }
        let payloadLen = segData.reduce(0) { $0 + Int($1) }
        let payloadOffset = offset + 27 + UInt64(segCount)
        guard payloadOffset + UInt64(payloadLen) <= fileSize else { return nil }

        let serial = UInt32(hdr[14]) | (UInt32(hdr[15]) << 8) | (UInt32(hdr[16]) << 16) | (UInt32(hdr[17]) << 24)
        let seqNo = UInt32(hdr[18]) | (UInt32(hdr[19]) << 8) | (UInt32(hdr[20]) << 16) | (UInt32(hdr[21]) << 24)
        var granule: UInt64 = 0
        for i in 0..<8 {
            granule |= UInt64(hdr[6 + i]) << (i * 8)
        }
        return OggPageHeader(
            version: hdr[4],
            headerType: hdr[5],
            granule: granule,
            serial: serial,
            seqNo: seqNo,
            segmentTable: Array(segData),
            payloadOffset: payloadOffset,
            payloadLength: payloadLen,
            nextPageOffset: payloadOffset + UInt64(payloadLen)
        )
    }

    private static func buildOggPage(
        payload: Data,
        terminated: Bool,
        headerType: UInt8,
        granule: UInt64,
        serial: UInt32,
        seqNo: UInt32
    ) -> Data {
        var remaining = payload.count
        var segments: [UInt8] = []
        while remaining >= 255 {
            segments.append(255)
            remaining -= 255
        }
        if remaining > 0 || terminated {
            segments.append(UInt8(remaining))
        }

        var page = Data(capacity: 27 + segments.count + payload.count)
        page.append(contentsOf: [0x4F, 0x67, 0x67, 0x53, 0x00, headerType])
        for i in 0..<8 { page.append(UInt8((granule >> (i * 8)) & 0xFF)) }
        appendUInt32LE(&page, serial)
        appendUInt32LE(&page, seqNo)
        page.append(contentsOf: [0, 0, 0, 0]) // CRC placeholder
        page.append(UInt8(segments.count))
        page.append(contentsOf: segments)
        page.append(payload)

        let crc = oggCRC32(page)
        page[22] = UInt8(crc & 0xFF)
        page[23] = UInt8((crc >> 8) & 0xFF)
        page[24] = UInt8((crc >> 16) & 0xFF)
        page[25] = UInt8((crc >> 24) & 0xFF)
        return page
    }

    private static let oggCRCTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var r = UInt32(i) << 24
            for _ in 0..<8 {
                if (r & 0x8000_0000) != 0 {
                    r = (r << 1) ^ 0x04C1_1DB7
                } else {
                    r <<= 1
                }
            }
            return r
        }
    }()

    private static func oggCRC32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0
        for byte in data {
            let idx = Int(((crc >> 24) ^ UInt32(byte)) & 0xFF)
            crc = (crc << 8) ^ oggCRCTable[idx]
        }
        return crc
    }

    // MARK: - MP3 ID3v2 Reader & Atomic Writer

    private static func readMP3(from url: URL) -> AudioTagDocument {
        var doc = AudioTagDocument(fileURL: url, formatName: "MP3 (ID3v2)", canWrite: true)
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            doc.canWrite = false
            doc.readOnlyReason = "Unable to open MP3 file for reading."
            return doc
        }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 10),
              header.count == 10,
              header[0] == 0x49, header[1] == 0x44, header[2] == 0x33 else {
            return doc
        }
        let major = header[3]
        guard major == 3 || major == 4 else { return doc }
        let tagSize = Int(ReplayGainReader.readSynchsafeUInt32(header, at: 6))
        guard tagSize > 0, tagSize <= 32_000_000,
              let tagData = try? handle.read(upToCount: tagSize) else {
            return doc
        }

        var offset = 0
        var occurrences: [String: Int] = [:]
        while offset + 10 <= tagData.count {
            if tagData[offset] == 0 { break }
            let id = String(bytes: tagData[offset..<(offset + 4)], encoding: .ascii) ?? ""
            let size: Int = major == 4
                ? Int(ReplayGainReader.readSynchsafeUInt32(tagData, at: offset + 4))
                : Int(ReplayGainReader.readUInt32BE(tagData, at: offset + 4))
            offset += 10
            guard size > 0, offset + size <= tagData.count else { break }
            let payload = Data(tagData[offset..<(offset + size)])
            offset += size

            if id == "APIC" {
                doc.embeddedArtworkSummary = "ID3v2 APIC (\(ByteCountFormatter.string(fromByteCount: Int64(payload.count), countStyle: .file)))"
                continue
            }
            if id == "COMM" {
                if let text = LyricsService.parseUSLTPayload(payload) {
                    doc.comment = doc.comment.isEmpty ? text : doc.comment
                    let occ = occurrences[id, default: 0]
                    occurrences[id] = occ + 1
                    doc.rawTags.append(EditableMetadataField(key: id, value: text, occurrenceIndex: occ))
                }
                continue
            }
            if id == "USLT" {
                if let text = LyricsService.parseUSLTPayload(payload) {
                    doc.lyrics = doc.lyrics.isEmpty ? text : doc.lyrics
                    let occ = occurrences[id, default: 0]
                    occurrences[id] = occ + 1
                    doc.rawTags.append(EditableMetadataField(key: id, value: text, occurrenceIndex: occ))
                }
                continue
            }
            if id == "SYLT" {
                let sylt = LyricsService.parseSYLTPayload(payload)
                if !sylt.isEmpty && doc.lyrics.isEmpty {
                    doc.lyrics = sylt.map { line in
                        let mins = Int(line.startTime) / 60
                        let secs = line.startTime - Double(mins * 60)
                        return String(format: "[%02d:%05.2f]%@", mins, secs, line.text)
                    }.joined(separator: "\n")
                }
                continue
            }
            if id == "TXXX" {
                if let (k, v) = decodeID3TXXX(payload) {
                    let occ = occurrences["TXXX:\(k)", default: 0]
                    occurrences["TXXX:\(k)"] = occ + 1
                    doc.rawTags.append(EditableMetadataField(key: "TXXX:\(k)", value: v, occurrenceIndex: occ))
                }
                continue
            }
            if id.hasPrefix("T"), let text = decodeID3TextPayload(payload) {
                let occ = occurrences[id, default: 0]
                occurrences[id] = occ + 1
                doc.rawTags.append(EditableMetadataField(key: id, value: text, occurrenceIndex: occ))
                switch id {
                case "TIT2": doc.title = text
                case "TPE1": doc.artist = text
                case "TALB": doc.album = text
                case "TPE2": doc.albumArtist = text
                case "TCON": doc.genre = text
                case "TCOM": doc.composer = text
                case "TDRC", "TYER": doc.year = doc.year.isEmpty ? text : doc.year
                case "TRCK": doc.trackNumber = text
                case "TPOS": doc.discNumber = text
                default: break
                }
            } else {
                let occ = occurrences[id, default: 0]
                occurrences[id] = occ + 1
                doc.rawTags.append(EditableMetadataField(
                    key: id,
                    value: "[Binary frame · \(ByteCountFormatter.string(fromByteCount: Int64(payload.count), countStyle: .file))]",
                    occurrenceIndex: occ,
                    isBinarySummary: true
                ))
            }
        }
        return doc
    }

    private static func writeMP3(_ doc: AudioTagDocument, to url: URL) throws {
        guard let reader = try? FileHandle(forReadingFrom: url) else {
            throw AudioMetadataEditorError.ioFailed("Could not open \(url.lastPathComponent) for reading.")
        }
        defer { try? reader.close() }

        let fileSize = (try? reader.seekToEnd()) ?? 0
        try? reader.seek(toOffset: 0)

        var audioStartOffset: UInt64 = 0
        var preservedFrames = Data()

        if let header = try? reader.read(upToCount: 10),
           header.count == 10,
           header[0] == 0x49, header[1] == 0x44, header[2] == 0x33 {
            let major = header[3]
            let oldTagSize = Int(ReplayGainReader.readSynchsafeUInt32(header, at: 6))
            if (major == 3 || major == 4) && oldTagSize > 0 && UInt64(10 + oldTagSize) <= fileSize {
                audioStartOffset = UInt64(10 + oldTagSize)
                if let tagData = try? reader.read(upToCount: oldTagSize) {
                    var offset = 0
                    while offset + 10 <= tagData.count {
                        if tagData[offset] == 0 { break }
                        let id = String(bytes: tagData[offset..<(offset + 4)], encoding: .ascii) ?? ""
                        let size: Int = major == 4
                            ? Int(ReplayGainReader.readSynchsafeUInt32(tagData, at: offset + 4))
                            : Int(ReplayGainReader.readUInt32BE(tagData, at: offset + 4))
                        let frameEnd = offset + 10 + size
                        guard size > 0, frameEnd <= tagData.count else { break }
                        let payload = Data(tagData[(offset + 10)..<frameEnd])
                        offset = frameEnd

                        // Keep APIC (artwork), SYLT (binary synced), TXXX, and any non-standard frames untouched.
                        if id == "APIC" || id == "SYLT" || id == "TXXX" || !standardID3FrameIDs.contains(id) {
                            preservedFrames.append(encodeID3v24Frame(id: id, payload: payload))
                        }
                    }
                }
            }
        }

        var body = Data()
        func addTextFrame(_ id: String, _ value: String) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            var payload = Data([0x03]) // UTF-8
            payload.append(Data(trimmed.utf8))
            body.append(encodeID3v24Frame(id: id, payload: payload))
        }

        addTextFrame("TIT2", doc.title)
        addTextFrame("TPE1", doc.artist)
        addTextFrame("TALB", doc.album)
        addTextFrame("TPE2", doc.albumArtist)
        addTextFrame("TCON", doc.genre)
        addTextFrame("TCOM", doc.composer)
        addTextFrame("TDRC", doc.year)
        addTextFrame("TRCK", doc.trackNumber)
        addTextFrame("TPOS", doc.discNumber)

        let trimmedComment = doc.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedComment.isEmpty {
            var payload = Data([0x03])
            payload.append(Data("eng".utf8))
            payload.append(0x00)
            payload.append(Data(trimmedComment.utf8))
            body.append(encodeID3v24Frame(id: "COMM", payload: payload))
        }

        let trimmedLyrics = doc.lyrics.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedLyrics.isEmpty {
            var payload = Data([0x03])
            payload.append(Data("eng".utf8))
            payload.append(0x00)
            payload.append(Data(trimmedLyrics.utf8))
            body.append(encodeID3v24Frame(id: "USLT", payload: payload))
        }

        body.append(preservedFrames)

        var newHeader = Data("ID3".utf8)
        newHeader.append(contentsOf: [0x04, 0x00, 0x00])
        newHeader.append(contentsOf: synchsafeBytes(UInt32(body.count)))

        let (tempURL, writer) = try createTempWriter(beside: url)

        do {
            try writer.write(contentsOf: newHeader)
            try writer.write(contentsOf: body)
            try streamCopy(from: reader, offset: audioStartOffset, to: writer)
            try writer.close()
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
        } catch {
            try? writer.close()
            try? FileManager.default.removeItem(at: tempURL)
            throw AudioMetadataEditorError.ioFailed(error.localizedDescription)
        }
    }

    private static func encodeID3v24Frame(id: String, payload: Data) -> Data {
        var frame = Data(id.prefix(4).utf8)
        while frame.count < 4 { frame.append(0x20) }
        frame.append(contentsOf: synchsafeBytes(UInt32(payload.count)))
        frame.append(contentsOf: [0x00, 0x00])
        frame.append(payload)
        return frame
    }

    private static func synchsafeBytes(_ val: UInt32) -> [UInt8] {
        [
            UInt8((val >> 21) & 0x7F),
            UInt8((val >> 14) & 0x7F),
            UInt8((val >> 7) & 0x7F),
            UInt8(val & 0x7F)
        ]
    }

    private static func decodeID3TextPayload(_ payload: Data) -> String? {
        guard payload.count >= 2 else { return nil }
        let enc = payload[0]
        let slice = Data(payload.dropFirst())
        let decoded: String? = switch enc {
        case 0: String(data: slice, encoding: .isoLatin1)
        case 1: ReplayGainReader.decodeUTF16(slice, defaultEncoding: .utf16)
        case 2: ReplayGainReader.decodeUTF16(slice, defaultEncoding: .utf16BigEndian)
        case 3: String(data: slice, encoding: .utf8)
        default: nil
        }
        return decoded?.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeID3TXXX(_ payload: Data) -> (String, String)? {
        guard payload.count >= 2 else { return nil }
        let enc = payload[0]
        let body = Data(payload.dropFirst())
        return switch enc {
        case 0: ReplayGainReader.splitNullTerminatedSingleByte(body, encoding: .isoLatin1)
        case 1: ReplayGainReader.splitNullTerminatedUTF16(body, defaultEncoding: .utf16)
        case 2: ReplayGainReader.splitNullTerminatedUTF16(body, defaultEncoding: .utf16BigEndian)
        case 3: ReplayGainReader.splitNullTerminatedSingleByte(body, encoding: .utf8)
        default: nil
        }
    }

    // MARK: - MP4 / M4A / ALAC Read-Only Inspection

    private static func readMP4ReadOnly(from url: URL) async -> AudioTagDocument {
        var doc = AudioTagDocument(
            fileURL: url,
            formatName: "MP4 / M4A",
            canWrite: false,
            readOnlyReason: "MP4/M4A/ALAC inspection is read-only in pure Swift to protect chunk offsets. FLAC, Opus, Ogg, and MP3 are fully editable."
        )
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return doc }

        var occurrences: [String: Int] = [:]
        for item in items {
            let key = (item.identifier?.rawValue ?? item.commonKey?.rawValue ?? "ATOM")
            if let str = try? await item.load(.stringValue) {
                let occ = occurrences[key, default: 0]
                occurrences[key] = occ + 1
                doc.rawTags.append(EditableMetadataField(key: key, value: str, occurrenceIndex: occ))

                switch item.commonKey {
                case .commonKeyTitle: doc.title = str
                case .commonKeyArtist: doc.artist = str
                case .commonKeyAlbumName: doc.album = str
                case .commonKeyType: doc.genre = str
                case .commonKeyCreator: doc.composer = str
                case .commonKeyCreationDate: doc.year = str
                case .commonKeyDescription: doc.comment = str
                default:
                    if item.identifier == .iTunesMetadataLyrics || (item.key as? String) == "\u{00A9}lyr" {
                        doc.lyrics = str
                    }
                }
            }
        }
        return doc
    }

    // MARK: - Shared Binary Helpers

    private static func createTempWriter(beside url: URL) throws -> (tempURL: URL, writer: FileHandle) {
        let dir = url.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        do {
            try Data().write(to: tempURL, options: [])
            let writer = try FileHandle(forWritingTo: tempURL)
            return (tempURL, writer)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            let nsErr = error as NSError
            throw AudioMetadataEditorError.ioFailed(
                "\(nsErr.localizedDescription) (domain: \(nsErr.domain), code: \(nsErr.code), writable: \(FileManager.default.isWritableFile(atPath: dir.path)))"
            )
        }
    }

    private static func streamCopy(from reader: FileHandle, offset: UInt64, to writer: FileHandle) throws {
        try reader.seek(toOffset: offset)
        let chunkSize = 1024 * 1024
        while let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty {
            try writer.write(contentsOf: chunk)
        }
    }

    private static func appendUInt32LE(_ data: inout Data, _ val: UInt32) {
        data.append(UInt8(val & 0xFF))
        data.append(UInt8((val >> 8) & 0xFF))
        data.append(UInt8((val >> 16) & 0xFF))
        data.append(UInt8((val >> 24) & 0xFF))
    }
}
