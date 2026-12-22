//
//  LyricsService.swift
//  PowerampMac
//

import AVFoundation
import Foundation

nonisolated enum LyricsSource: String, Equatable, Sendable {
    case none
    case embedded
    case lrc
    case srt
    case online

    var badgeText: String? {
        switch self {
        case .none: nil
        case .embedded: "Embedded"
        case .lrc: ".lrc"
        case .srt: ".srt"
        case .online: "LRCLIB"
        }
    }
}

nonisolated struct LyricsLoadResult: Equatable, Sendable {
    let lines: [LyricLine]
    let source: LyricsSource

    static let empty = LyricsLoadResult(lines: [], source: .none)
}

nonisolated struct LyricLine: Identifiable, Hashable, Sendable {
    let id: Int
    let startTime: Double
    let endTime: Double
    let text: String
    let isSynced: Bool

    init(id: Int, startTime: Double, endTime: Double, text: String, isSynced: Bool = true) {
        self.id = id
        self.startTime = startTime
        self.endTime = endTime
        self.text = text
        self.isSynced = isSynced
    }
}

nonisolated enum LyricsService {
    /// Loads lyrics with strict priority:
    /// 1. Non-empty embedded lyrics inside the audio file (`.opus`, `.ogg`, `.flac`, `.mp3`, `.m4a`/`.alac`/`.mp4`)
    /// 2. Matching sidecar `.srt` / `.lrc` file in the same directory
    static func loadLyrics(for trackURL: URL, trackTitle: String? = nil) async -> LyricsLoadResult {
        await Task.detached(priority: .userInitiated) {
            if Task.isCancelled { return .empty }

            let embedded = await extractEmbeddedLyrics(from: trackURL)
            if Task.isCancelled { return .empty }
            if !embedded.isEmpty {
                return LyricsLoadResult(lines: embedded, source: .embedded)
            }

            guard let lyricURL = findMatchingLyricFile(for: trackURL, trackTitle: trackTitle),
                  !Task.isCancelled,
                  let content = readTextFile(at: lyricURL),
                  !Task.isCancelled else {
                return .empty
            }

            let ext = lyricURL.pathExtension.lowercased()
            if ext == "lrc" {
                let parsed = parseLRC(content)
                let lines = parsed.isEmpty ? parseSRT(content) : parsed
                if !lines.isEmpty {
                    return LyricsLoadResult(lines: lines, source: .lrc)
                }
            } else {
                let parsed = parseSRT(content)
                let lines = parsed.isEmpty ? parseLRC(content) : parsed
                if !lines.isEmpty {
                    return LyricsLoadResult(lines: lines, source: .srt)
                }
            }
            return .empty
        }.value
    }

    /// Finds and parses lyrics (embedded first, then sidecar `.lrc` or `.srt`).
    static func loadSyncedLyrics(for trackURL: URL, trackTitle: String? = nil) async -> [LyricLine] {
        await loadLyrics(for: trackURL, trackTitle: trackTitle).lines
    }

    // MARK: - Embedded Lyrics Reader (Pure Swift)

    static func extractEmbeddedLyrics(from url: URL) async -> [LyricLine] {
        let ext = url.pathExtension.lowercased()

        switch ext {
        case "opus":
            guard let payload = OggOpusParser.extractOpusTagsPayload(from: url) else { return [] }
            return parseLyricsTextOrEmpty(extractLyricsFromVorbisComments(payload))

        case "ogg", "oga":
            if let opusPayload = OggOpusParser.extractOpusTagsPayload(from: url) {
                let lines = parseLyricsTextOrEmpty(extractLyricsFromVorbisComments(opusPayload))
                if !lines.isEmpty { return lines }
            }
            guard let vorbisPayload = ReplayGainReader.extractOggVorbisCommentsPayload(from: url) else { return [] }
            return parseLyricsTextOrEmpty(extractLyricsFromVorbisComments(vorbisPayload))

        case "flac":
            guard let payload = extractFLACVorbisCommentsPayload(from: url) else { return [] }
            return parseLyricsTextOrEmpty(extractLyricsFromVorbisComments(payload))

        case "mp3", "wav", "wave", "aif", "aiff":
            return extractID3v2Lyrics(from: url)

        case "m4a", "alac", "mp4", "m4b":
            let text = await extractMP4Lyrics(from: url)
            return parseLyricsTextOrEmpty(text)

        default:
            return []
        }
    }

    /// Feeds extracted embedded text through LRC parser (then SRT, then plain unsynced text).
    static func parseEmbeddedLyricsText(_ raw: String) -> [LyricLine] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let lrcLines = parseLRC(raw)
        if !lrcLines.isEmpty { return lrcLines }

        let srtLines = parseSRT(raw)
        if !srtLines.isEmpty { return srtLines }

        return parsePlainText(raw)
    }

    static func parsePlainText(_ raw: String) -> [LyricLine] {
        let normalized = normalizeNewlines(raw)
        let rawLines = normalized.components(separatedBy: "\n")
        var result: [LyricLine] = []
        result.reserveCapacity(rawLines.count)

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            result.append(LyricLine(
                id: result.count,
                startTime: 0,
                endTime: 0,
                text: trimmed,
                isSynced: false
            ))
        }
        return result
    }

    private static func parseLyricsTextOrEmpty(_ raw: String?) -> [LyricLine] {
        guard let raw else { return [] }
        return parseEmbeddedLyricsText(raw)
    }

    // MARK: - Vorbis Comment Lyrics (Opus / Ogg Vorbis / FLAC)

    static func extractLyricsFromVorbisComments(_ data: Data) -> String? {
        var offset = 0
        guard let vendorLen = ReplayGainReader.readUInt32LE(data, offset: &offset),
              offset + Int(vendorLen) <= data.count else { return nil }
        offset += Int(vendorLen)

        guard let commentCount = ReplayGainReader.readUInt32LE(data, offset: &offset) else { return nil }
        let safeCount = min(commentCount, 2048)

        var syncedLyrics: String?
        var lyrics: String?
        var unsyncedLyrics: String?

        for _ in 0..<safeCount {
            guard let len = ReplayGainReader.readUInt32LE(data, offset: &offset),
                  len <= 10_000_000,
                  offset + Int(len) <= data.count else { break }
            let slice = data[offset..<(offset + Int(len))]
            offset += Int(len)

            guard let comment = String(data: slice, encoding: .utf8),
                  let eqIdx = comment.firstIndex(of: "=") else { continue }
            let key = comment[..<eqIdx].uppercased()
            let val = String(comment[comment.index(after: eqIdx)...])
            guard !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

            switch key {
            case "SYNCEDLYRICS":
                if syncedLyrics == nil { syncedLyrics = val }
            case "LYRICS":
                if lyrics == nil { lyrics = val }
            case "UNSYNCEDLYRICS":
                if unsyncedLyrics == nil { unsyncedLyrics = val }
            default:
                break
            }
        }

        // Prefer synced LRC if present, otherwise standard LYRICS, then UNSYNCEDLYRICS.
        if let syncedLyrics { return syncedLyrics }
        if let lyrics { return lyrics }
        return unsyncedLyrics
    }

    /// Streams FLAC header metadata blocks only and stops before audio frames.
    static func extractFLACVorbisCommentsPayload(from url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let magic = try? handle.read(upToCount: 4),
              magic.count == 4,
              String(bytes: magic, encoding: .ascii) == "fLaC" else {
            return nil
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
                return payload
            } else {
                let offset = (try? handle.offset()) ?? 0
                try? handle.seek(toOffset: offset + UInt64(length))
            }
        }
        return nil
    }

    // MARK: - ID3v2.3 / v2.4 Lyrics (SYLT, USLT, TXXX)

    static func extractID3v2Lyrics(from url: URL) -> [LyricLine] {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 10),
              header.count == 10,
              header[0] == 0x49, header[1] == 0x44, header[2] == 0x33 else { // "ID3"
            return []
        }

        let majorVersion = header[3]
        guard majorVersion == 3 || majorVersion == 4 else { return [] }
        let flags = header[5]
        let tagSize = ReplayGainReader.readSynchsafeUInt32(header, at: 6)
        guard tagSize > 0, tagSize <= 32_000_000 else { return [] }

        guard let rawTagData = try? handle.read(upToCount: Int(tagSize)), !rawTagData.isEmpty else {
            return []
        }

        let tagData: Data
        if majorVersion == 3 && (flags & 0x80) != 0 {
            tagData = ReplayGainReader.removeUnsynchronisation(rawTagData)
        } else {
            tagData = rawTagData
        }

        var offset = 0
        if (flags & 0x40) != 0 {
            guard offset + 4 <= tagData.count else { return [] }
            if majorVersion == 4 {
                let extSize = Int(ReplayGainReader.readSynchsafeUInt32(tagData, at: offset))
                guard extSize >= 4, offset + extSize <= tagData.count else { return [] }
                offset += extSize
            } else {
                let extSize = Int(ReplayGainReader.readUInt32BE(tagData, at: offset))
                guard extSize >= 0, offset + 4 + extSize <= tagData.count else { return [] }
                offset += 4 + extSize
            }
        }

        var syltLines: [LyricLine] = []
        var usltCandidates: [String] = []
        var txxxSynced: [String] = []
        var txxxLyrics: [String] = []
        var txxxUnsynced: [String] = []

        while offset + 10 <= tagData.count {
            if tagData[offset] == 0 { break }

            let frameID = String(bytes: tagData[offset..<(offset + 4)], encoding: .ascii) ?? ""
            let frameSize: Int
            if majorVersion == 4 {
                frameSize = Int(ReplayGainReader.readSynchsafeUInt32(tagData, at: offset + 4))
            } else {
                frameSize = Int(ReplayGainReader.readUInt32BE(tagData, at: offset + 4))
            }
            let frameFlags = (UInt16(tagData[offset + 8]) << 8) | UInt16(tagData[offset + 9])
            offset += 10
            guard frameSize > 0, offset + frameSize <= tagData.count else { break }

            let rawPayload = Data(tagData[offset..<(offset + frameSize)])
            offset += frameSize

            if frameID == "SYLT" || frameID == "USLT" || frameID == "TXXX" {
                var payload = rawPayload
                if majorVersion == 4 && (frameFlags & 0x0002) != 0 {
                    payload = ReplayGainReader.removeUnsynchronisation(payload)
                }
                // Skip optional v2.4 data length indicator (flag 0x0001)
                if majorVersion == 4 && (frameFlags & 0x0001) != 0 {
                    guard payload.count > 4 else { continue }
                    payload = Data(payload.dropFirst(4))
                }

                switch frameID {
                case "SYLT":
                    if syltLines.isEmpty {
                        syltLines = parseSYLTPayload(payload)
                    }
                case "USLT":
                    if let text = parseUSLTPayload(payload),
                       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        usltCandidates.append(text)
                    }
                case "TXXX":
                    if let (key, val) = parseTXXXLyricsPayload(payload),
                       !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        switch key {
                        case "SYNCEDLYRICS":
                            txxxSynced.append(val)
                        case "LYRICS":
                            txxxLyrics.append(val)
                        case "UNSYNCEDLYRICS":
                            txxxUnsynced.append(val)
                        default:
                            break
                        }
                    }
                default:
                    break
                }
            }
        }

        if !syltLines.isEmpty {
            return syltLines
        }

        // Prefer any candidate containing valid synced timestamps (LRC/SRT) over plain unsynced text.
        let orderedCandidates = txxxSynced + usltCandidates + txxxLyrics + txxxUnsynced
        for text in orderedCandidates {
            let lrc = parseLRC(text)
            if !lrc.isEmpty { return lrc }
            let srt = parseSRT(text)
            if !srt.isEmpty { return srt }
        }
        for text in orderedCandidates {
            let plain = parsePlainText(text)
            if !plain.isEmpty { return plain }
        }
        return []
    }

    static func parseSYLTPayload(_ payload: Data) -> [LyricLine] {
        // Header: 1 byte encoding, 3 bytes language, 1 byte timestamp format, 1 byte content type
        guard payload.count > 6 else { return [] }
        let encodingByte = payload[0]
        let timestampFormat = payload[4]
        guard timestampFormat == 2 else { return [] } // 2 = milliseconds

        var cursor = 6
        // Skip null-terminated content descriptor
        guard let descriptorEnd = findNullTerminator(in: payload, from: cursor, encodingByte: encodingByte) else {
            return []
        }
        cursor = descriptorEnd

        var entries: [(startTime: Double, text: String)] = []
        while cursor < payload.count {
            guard let textResult = readNullTerminatedString(in: payload, from: cursor, encodingByte: encodingByte) else {
                break
            }
            cursor = textResult.nextOffset
            guard cursor + 4 <= payload.count else { break }
            let ms = ReplayGainReader.readUInt32BE(payload, at: cursor)
            cursor += 4

            let trimmed = textResult.string
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                entries.append((Double(ms) / 1000.0, trimmed))
            }
        }

        guard !entries.isEmpty else { return [] }
        let sorted = entries.sorted { $0.startTime < $1.startTime }
        return sorted.enumerated().map { idx, entry in
            let nextStart = idx + 1 < sorted.count ? sorted[idx + 1].startTime : entry.startTime + 6.0
            return LyricLine(
                id: idx,
                startTime: entry.startTime,
                endTime: max(entry.startTime, nextStart),
                text: entry.text,
                isSynced: true
            )
        }
    }

    static func parseUSLTPayload(_ payload: Data) -> String? {
        // Header: 1 byte encoding, 3 bytes language, then null-terminated content descriptor + lyrics text
        guard payload.count >= 5 else { return nil }
        let encodingByte = payload[0]
        let body = Data(payload.dropFirst(4))

        let parts: (String, String)? = switch encodingByte {
        case 0:
            ReplayGainReader.splitNullTerminatedSingleByte(body, encoding: .isoLatin1)
        case 1:
            ReplayGainReader.splitNullTerminatedUTF16(body, defaultEncoding: .utf16)
        case 2:
            ReplayGainReader.splitNullTerminatedUTF16(body, defaultEncoding: .utf16BigEndian)
        case 3:
            ReplayGainReader.splitNullTerminatedSingleByte(body, encoding: .utf8)
        default:
            nil
        }

        return parts?.1
    }

    private static func parseTXXXLyricsPayload(_ payload: Data) -> (String, String)? {
        guard payload.count >= 2 else { return nil }
        let encodingByte = payload[0]
        let body = Data(payload.dropFirst())

        let parts: (String, String)? = switch encodingByte {
        case 0:
            ReplayGainReader.splitNullTerminatedSingleByte(body, encoding: .isoLatin1)
        case 1:
            ReplayGainReader.splitNullTerminatedUTF16(body, defaultEncoding: .utf16)
        case 2:
            ReplayGainReader.splitNullTerminatedUTF16(body, defaultEncoding: .utf16BigEndian)
        case 3:
            ReplayGainReader.splitNullTerminatedSingleByte(body, encoding: .utf8)
        default:
            nil
        }

        guard let (rawKey, rawVal) = parts else { return nil }
        return (rawKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), rawVal)
    }

    private static func findNullTerminator(in data: Data, from start: Int, encodingByte: UInt8) -> Int? {
        let isUTF16 = (encodingByte == 1 || encodingByte == 2)
        if isUTF16 {
            var idx = start
            while idx + 1 < data.count {
                if data[idx] == 0 && data[idx + 1] == 0 {
                    return idx + 2
                }
                idx += 2
            }
            return nil
        } else {
            guard start < data.count, let idx = data[start...].firstIndex(of: 0) else { return nil }
            return idx + 1
        }
    }

    private static func readNullTerminatedString(
        in data: Data,
        from start: Int,
        encodingByte: UInt8
    ) -> (string: String, nextOffset: Int)? {
        guard let nextOffset = findNullTerminator(in: data, from: start, encodingByte: encodingByte) else {
            return nil
        }
        let isUTF16 = (encodingByte == 1 || encodingByte == 2)
        let termLen = isUTF16 ? 2 : 1
        let sliceEnd = max(start, nextOffset - termLen)
        let slice = Data(data[start..<sliceEnd])

        let decoded: String? = switch encodingByte {
        case 0: String(data: slice, encoding: .isoLatin1)
        case 1: ReplayGainReader.decodeUTF16(slice, defaultEncoding: .utf16)
        case 2: ReplayGainReader.decodeUTF16(slice, defaultEncoding: .utf16BigEndian)
        case 3: String(data: slice, encoding: .utf8)
        default: nil
        }
        guard let decoded else { return nil }
        return (decoded, nextOffset)
    }

    // MARK: - MP4 / M4A / ALAC ©lyr Metadata Reader

    private static func extractMP4Lyrics(from url: URL) async -> String? {
        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.metadata) else { return nil }

        for item in metadata {
            let isLyrics = item.identifier == .iTunesMetadataLyrics
                || item.commonKey?.rawValue == "lyrics"
                || (item.key as? String) == "\u{00A9}lyr"
            if isLyrics, let str = try? await item.load(.stringValue),
               !str.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return str
            }
        }
        return nil
    }

    static func findMatchingLyricFile(for trackURL: URL, trackTitle: String? = nil) -> URL? {
        let supportedExts = ["srt", "lrc"]

        // 1. Direct exact stem matches (check both .srt and .lrc)
        for ext in supportedExts {
            let exact = trackURL.deletingPathExtension().appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: exact.path) {
                return exact
            }
        }

        let folderURL = trackURL.deletingLastPathComponent()
        let rawStem = trackURL.deletingPathExtension().lastPathComponent
        let rawStemLower = rawStem.lowercased()
        let strippedStemLower = AudioMetadataExtractor.parseFilenameFallback(fileName: trackURL.lastPathComponent).title.lowercased()
        let titleLower = trackTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let lyricFiles = entries.filter { supportedExts.contains($0.pathExtension.lowercased()) }
        guard !lyricFiles.isEmpty else { return nil }

        // 2. Case-insensitive exact stem match
        if let exactCI = lyricFiles.first(where: {
            $0.deletingPathExtension().lastPathComponent.lowercased() == rawStemLower
        }) {
            return exactCI
        }

        // 3. Language-suffixed match (e.g. "03 - Song.en.srt" / "03 - Song.en.lrc")
        if let langMatch = lyricFiles.first(where: {
            $0.deletingPathExtension().lastPathComponent.lowercased().hasPrefix(rawStemLower + ".")
        }) {
            return langMatch
        }

        // 4. Match without leading track number (e.g. "Big Dawgs.srt" / "Big Dawgs.lrc" for "03 - Big Dawgs.opus")
        if !strippedStemLower.isEmpty && strippedStemLower != rawStemLower {
            if let strippedMatch = lyricFiles.first(where: {
                let candidate = $0.deletingPathExtension().lastPathComponent.lowercased()
                return candidate == strippedStemLower || candidate.hasPrefix(strippedStemLower + ".")
            }) {
                return strippedMatch
            }
        }

        // 5. Match by track title if different from filename
        if let titleLower, !titleLower.isEmpty {
            if let titleMatch = lyricFiles.first(where: {
                let candidate = $0.deletingPathExtension().lastPathComponent.lowercased()
                return candidate == titleLower || candidate.hasPrefix(titleLower + ".")
            }) {
                return titleMatch
            }
        }

        return nil
    }

    // MARK: - SRT Parser

    static func parseSRT(_ raw: String) -> [LyricLine] {
        let normalized = normalizeNewlines(raw)
        let blocks = normalized.components(separatedBy: "\n\n")
        var result: [LyricLine] = []
        result.reserveCapacity(blocks.count)

        for block in blocks {
            let lines = block
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            guard !lines.isEmpty else { continue }

            var timeLineIndex: Int?
            for (idx, line) in lines.prefix(2).enumerated() {
                if line.contains("-->") {
                    timeLineIndex = idx
                    break
                }
            }
            guard let tIdx = timeLineIndex else { continue }

            let parts = lines[tIdx].components(separatedBy: "-->")
            guard parts.count >= 2,
                  let start = parseTimestamp(parts[0]),
                  let end = parseTimestamp(parts[1].split(separator: " ").first.map(String.init) ?? parts[1]) else {
                continue
            }

            let textLines = lines.dropFirst(tIdx + 1)
            let joined = textLines.joined(separator: "\n")
            let cleaned = stripFormattingTags(joined).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }

            result.append(LyricLine(
                id: result.count,
                startTime: start,
                endTime: max(start, end),
                text: cleaned
            ))
        }

        return reindexSorted(result)
    }

    // MARK: - LRC Parser

    static func parseLRC(_ raw: String) -> [LyricLine] {
        let normalized = normalizeNewlines(raw)
        let lines = normalized.components(separatedBy: "\n")

        var offsetSeconds: Double = 0
        var entries: [(startTime: Double, text: String)] = []
        let tagPattern = #"\[(\d{1,2}:)?(\d{1,3}):(\d{2})(?:[.,](\d{1,3}))?\]"#
        let tagRegex = try? NSRegularExpression(pattern: tagPattern)

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            // Check metadata offset tag: [offset:+/-ms]
            if line.lowercased().hasPrefix("[offset:") && line.hasSuffix("]") {
                let inner = line.dropFirst(8).dropLast()
                if let ms = Double(inner.trimmingCharacters(in: .whitespaces)) {
                    offsetSeconds = ms / 1000.0
                }
                continue
            }

            guard let tagRegex else { continue }
            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            let matches = tagRegex.matches(in: line, range: nsRange)
            guard !matches.isEmpty else { continue }

            var timestamps: [Double] = []
            var lastMatchEnd = line.startIndex

            for match in matches {
                if let range = Range(match.range, in: line) {
                    lastMatchEnd = max(lastMatchEnd, range.upperBound)
                }
                let hours = match.range(at: 1).location != NSNotFound
                    ? Double(String(line[Range(match.range(at: 1), in: line)!].dropLast())) ?? 0
                    : 0
                let minutes = Range(match.range(at: 2), in: line).flatMap { Double(line[$0]) } ?? 0
                let seconds = Range(match.range(at: 3), in: line).flatMap { Double(line[$0]) } ?? 0
                let fracStr = Range(match.range(at: 4), in: line).map { String(line[$0]) } ?? "0"
                let fracDivisor: Double = switch fracStr.count {
                case 1: 10.0
                case 2: 100.0
                case 3: 1000.0
                default: 100.0
                }
                let frac = (Double(fracStr) ?? 0) / fracDivisor
                let total = max(0, hours * 3600 + minutes * 60 + seconds + frac - offsetSeconds)
                timestamps.append(total)
            }

            let rawText = String(line[lastMatchEnd...])
            // Strip enhanced LRC inline word timestamps like <00:12.34>
            let cleanedText = rawText
                .replacingOccurrences(of: #"<\d{1,2}:\d{2}(?:[.,]\d{1,3})?>"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !cleanedText.isEmpty else { continue }
            for ts in timestamps {
                entries.append((ts, cleanedText))
            }
        }

        let sorted = entries.sorted { $0.startTime < $1.startTime }
        var result: [LyricLine] = []
        result.reserveCapacity(sorted.count)

        for i in sorted.indices {
            let start = sorted[i].startTime
            let nextStart = i + 1 < sorted.count ? sorted[i + 1].startTime : start + 6.0
            result.append(LyricLine(
                id: i,
                startTime: start,
                endTime: max(start, nextStart),
                text: sorted[i].text
            ))
        }
        return result
    }

    static func activeLineIndex(in lines: [LyricLine], at time: Double) -> Int? {
        guard !lines.isEmpty, lines.first?.isSynced == true else { return nil }

        var lastStarted: Int?
        for i in lines.indices {
            if lines[i].startTime <= time + 0.08 {
                lastStarted = i
                if time <= lines[i].endTime + 0.15 {
                    return i
                }
            } else {
                break
            }
        }
        return lastStarted
    }

    // MARK: - Helpers

    private static func normalizeNewlines(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func reindexSorted(_ lines: [LyricLine]) -> [LyricLine] {
        lines.sorted { $0.startTime < $1.startTime }
            .enumerated()
            .map { index, item in
                LyricLine(id: index, startTime: item.startTime, endTime: item.endTime, text: item.text)
            }
    }

    private static func readTextFile(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let utf16 = String(data: data, encoding: .utf16) { return utf16 }
        if let latin1 = String(data: data, encoding: .isoLatin1) { return latin1 }
        return nil
    }

    private static func parseTimestamp(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        let components = trimmed.split(separator: ":")
        switch components.count {
        case 3:
            guard let h = Double(components[0]),
                  let m = Double(components[1]),
                  let s = Double(components[2]) else { return nil }
            return h * 3600 + m * 60 + s
        case 2:
            guard let m = Double(components[0]),
                  let s = Double(components[1]) else { return nil }
            return m * 60 + s
        default:
            return nil
        }
    }

    private static func stripFormattingTags(_ text: String) -> String {
        var cleaned = text
        cleaned = cleaned.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\{\\[^}]+\}"#, with: "", options: .regularExpression)
        return cleaned
    }
}
