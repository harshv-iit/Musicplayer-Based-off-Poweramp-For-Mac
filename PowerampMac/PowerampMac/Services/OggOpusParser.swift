//
//  OggOpusParser.swift
//  PowerampMac
//
//  RFC 7845 Ogg Opus header, multi-page OpusTags, and exact granule duration parser.
//

import Foundation

nonisolated struct OpusFileInfo: Sendable {
    let preSkip: UInt16
    let channelCount: Int
    let outputGainQ78: Int16
    let opusTagsPayload: Data?
    let lastValidGranulePos: UInt64?

    /// RFC 7845 §5.1 header `output_gain` in dB (`Q7.8 / 256.0`).
    var outputGainDB: Double {
        Double(outputGainQ78) / 256.0
    }

    /// Exact RFC 7845 §4.2 duration in seconds: `(lastValidGranulePos - preSkip) / 48000.0`.
    var duration: Double? {
        guard let granule = lastValidGranulePos, granule > UInt64(preSkip) else {
            return nil
        }
        return Double(granule - UInt64(preSkip)) / 48_000.0
    }
}

nonisolated enum OggOpusParser {
    private static let oggMagic = Data("OggS".utf8)
    private static let opusHeadMagic = Data("OpusHead".utf8)
    private static let opusTagsMagic = Data("OpusTags".utf8)
    private static let granuleSentinel = UInt64.max // -1 (0xFFFFFFFFFFFFFFFF)
    private static let maxTailWindowBytes = 131_072
    private static let tailOverlapBytes = 66_000 // > max Ogg page size (65,307 bytes)
    private static let smallAudioTailThreshold: UInt64 = 524_288

    /// Reads the Ogg container header pages to extract the complete `OpusTags` packet,
    /// including multi-page `METADATA_BLOCK_PICTURE` album art payloads.
    static func extractOpusTagsPayload(from url: URL) -> Data? {
        extractOpusInfo(from: url, includeTagsPayload: true)?.opusTagsPayload
    }

    /// Computes exact RFC 7845 duration `(lastValidGranulePos - preSkip) / 48000.0`.
    static func extractDuration(from url: URL) -> Double? {
        extractOpusInfo(from: url, includeTagsPayload: false)?.duration
    }

    /// Parses `OpusHead` (pre-skip, channels, serial), optionally `OpusTags` (multi-page),
    /// and locates the final valid non-sentinel granule position in the Ogg Opus stream.
    static func extractOpusInfo(from url: URL, includeTagsPayload: Bool = true) -> OpusFileInfo? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let fileSize = try? handle.seekToEnd(), fileSize >= 27 else {
            return nil
        }
        try? handle.seek(toOffset: 0)

        var packetIndex = 0
        var currentPacket = Data()
        var pagesRead = 0

        var preSkip: UInt16 = 0
        var channelCount = 2
        var outputGainQ78: Int16 = 0
        var bosSerial: UInt32 = 0
        var hasValidOpusHead = false
        var tagsPayload: Data?
        var finishedHeaderPackets = false

        // Read enough Ogg pages to finish Packet 0 (OpusHead) and Packet 1 (OpusTags).
        // FFmpeg commonly caps pages at 16 segments (4,080 bytes), so 1-3 MB cover art
        // easily spans 300-800+ Ogg pages.
        while pagesRead < 8192 && !finishedHeaderPackets {
            pagesRead += 1
            guard let header = try? handle.read(upToCount: 27), header.count == 27 else {
                break
            }
            guard header.prefix(4) == oggMagic, header[4] == 0 else {
                break
            }

            let pageSerial = readUInt32LE(header, at: 14)
            let segmentCount = Int(header[26])
            guard let segmentTable = try? handle.read(upToCount: segmentCount),
                  segmentTable.count == segmentCount else {
                break
            }

            let payloadSize = segmentTable.reduce(0) { $0 + Int($1) }
            guard payloadSize >= 0, payloadSize <= 100_000 else {
                break
            }

            // If we only need duration and already parsed OpusHead, skip payload bytes by seeking
            // when all segments on this page belong to OpusTags (packetIndex == 1).
            let canSkipPayloadSeek = !includeTagsPayload && packetIndex == 1 && !segmentTable.contains(where: { $0 < 255 })
            if canSkipPayloadSeek {
                if payloadSize > 0, let offset = try? handle.offset() {
                    try? handle.seek(toOffset: offset + UInt64(payloadSize))
                }
                continue
            }

            let payload: Data
            if payloadSize > 0 {
                guard let readPayload = try? handle.read(upToCount: payloadSize),
                      readPayload.count == payloadSize else {
                    break
                }
                payload = readPayload
            } else {
                payload = Data()
            }

            var payloadOffset = 0
            for segLenByte in segmentTable {
                let segLen = Int(segLenByte)
                if segLen > 0 {
                    let end = min(payloadOffset + segLen, payload.count)
                    if packetIndex == 0 || includeTagsPayload {
                        currentPacket.append(payload[payloadOffset..<end])
                    }
                    payloadOffset = end
                }

                // A segment length < 255 terminates the current Ogg packet.
                if segLen < 255 {
                    if packetIndex == 0 {
                        guard currentPacket.count >= 19, currentPacket.starts(with: opusHeadMagic) else {
                            return nil
                        }
                        hasValidOpusHead = true
                        bosSerial = pageSerial
                        channelCount = max(1, Int(currentPacket[9]))
                        preSkip = readUInt16LE(currentPacket, at: 10)
                        outputGainQ78 = Int16(bitPattern: readUInt16LE(currentPacket, at: 16))
                    } else if packetIndex == 1 {
                        if includeTagsPayload {
                            guard currentPacket.starts(with: opusTagsMagic) else {
                                return nil
                            }
                            tagsPayload = Data(currentPacket.dropFirst(opusTagsMagic.count))
                        }
                        finishedHeaderPackets = true
                    }
                    packetIndex += 1
                    currentPacket.removeAll(keepingCapacity: true)
                    if finishedHeaderPackets {
                        break
                    }
                }
            }

            // Safety cap if an OpusTags packet exceeds 20 MB.
            if currentPacket.count > 20_000_000 {
                break
            }
        }

        guard hasValidOpusHead else {
            return nil
        }

        let audioStartOffset = (try? handle.offset()) ?? fileSize
        let lastValidGranule = findLastValidGranulePos(
            handle: handle,
            fileSize: fileSize,
            audioStartOffset: audioStartOffset,
            expectedSerial: bosSerial
        )

        return OpusFileInfo(
            preSkip: preSkip,
            channelCount: channelCount,
            outputGainQ78: outputGainQ78,
            opusTagsPayload: tagsPayload,
            lastValidGranulePos: lastValidGranule
        )
    }

    // MARK: - Tail & Sequential Granule Scanning

    private static func findLastValidGranulePos(
        handle: FileHandle,
        fileSize: UInt64,
        audioStartOffset: UInt64,
        expectedSerial: UInt32
    ) -> UInt64? {
        guard audioStartOffset < fileSize else { return nil }

        let remaining = fileSize - audioStartOffset
        if remaining <= smallAudioTailThreshold {
            return scanPagesForward(
                handle: handle,
                startOffset: audioStartOffset,
                fileSize: fileSize,
                expectedSerial: expectedSerial
            )
        }

        // For larger files, scan backward in overlapping windows from EOF.
        var windowEnd = fileSize
        while windowEnd > audioStartOffset {
            let stepBack = UInt64(maxTailWindowBytes)
            let windowStart = windowEnd > audioStartOffset + stepBack
                ? windowEnd - stepBack
                : audioStartOffset
            let readLength = Int(windowEnd - windowStart)
            guard readLength >= 27 else { break }

            try? handle.seek(toOffset: windowStart)
            guard let windowData = try? handle.read(upToCount: readLength),
                  !windowData.isEmpty else {
                break
            }

            if let granule = findLastValidGranuleInWindow(
                windowData,
                windowStart: windowStart,
                fileSize: fileSize,
                expectedSerial: expectedSerial,
                handle: handle
            ) {
                return granule
            }

            if windowStart == audioStartOffset {
                break
            }
            let advance = UInt64(maxTailWindowBytes - tailOverlapBytes)
            windowEnd = windowEnd > audioStartOffset + advance
                ? windowEnd - advance
                : audioStartOffset
        }

        return nil
    }

    private static func scanPagesForward(
        handle: FileHandle,
        startOffset: UInt64,
        fileSize: UInt64,
        expectedSerial: UInt32
    ) -> UInt64? {
        try? handle.seek(toOffset: startOffset)
        var lastValid: UInt64?
        var currentOffset = startOffset

        while currentOffset + 27 <= fileSize {
            guard let header = try? handle.read(upToCount: 27), header.count == 27 else {
                break
            }
            guard header.prefix(4) == oggMagic, header[4] == 0 else {
                break
            }

            let granule = readUInt64LE(header, at: 6)
            let serial = readUInt32LE(header, at: 14)
            let segmentCount = Int(header[26])

            guard let segmentTable = try? handle.read(upToCount: segmentCount),
                  segmentTable.count == segmentCount else {
                break
            }

            let payloadSize = segmentTable.reduce(0) { $0 + Int($1) }
            let totalPageSize = UInt64(27 + segmentCount + payloadSize)
            guard currentOffset + totalPageSize <= fileSize else {
                break
            }

            if serial == expectedSerial && granule != granuleSentinel {
                lastValid = granule
            }

            currentOffset += totalPageSize
            if payloadSize > 0 {
                try? handle.seek(toOffset: currentOffset)
            }
        }

        return lastValid
    }

    private static func findLastValidGranuleInWindow(
        _ data: Data,
        windowStart: UInt64,
        fileSize: UInt64,
        expectedSerial: UInt32,
        handle: FileHandle
    ) -> UInt64? {
        let count = data.count
        guard count >= 27 else { return nil }

        var candidateIndex = 0
        while candidateIndex <= count - 27 {
            if data[candidateIndex] == 0x4F,     // 'O'
               data[candidateIndex + 1] == 0x67, // 'g'
               data[candidateIndex + 2] == 0x67, // 'g'
               data[candidateIndex + 3] == 0x53, // 'S'
               data[candidateIndex + 4] == 0,    // Ogg version 0
               (data[candidateIndex + 5] & ~0x07) == 0 {
                let serial = readUInt32LE(data, at: candidateIndex + 14)
                let segmentCount = Int(data[candidateIndex + 26])
                if serial == expectedSerial, candidateIndex + 27 + segmentCount <= count {
                    var payloadSize = 0
                    let segStart = candidateIndex + 27
                    for i in 0..<segmentCount {
                        payloadSize += Int(data[segStart + i])
                    }
                    let pageBytes = 27 + segmentCount + payloadSize
                    let pageFileOffset = windowStart + UInt64(candidateIndex)
                    let nextPageFileOffset = pageFileOffset + UInt64(pageBytes)

                    if nextPageFileOffset <= fileSize && isValidPageBoundary(
                        nextFileOffset: nextPageFileOffset,
                        fileSize: fileSize,
                        windowData: data,
                        windowStart: windowStart,
                        expectedSerial: expectedSerial,
                        handle: handle
                    ) {
                        // Confirmed true Ogg page boundary! Walk forward from here to the end of the file.
                        if let valid = scanPagesForward(
                            handle: handle,
                            startOffset: pageFileOffset,
                            fileSize: fileSize,
                            expectedSerial: expectedSerial
                        ) {
                            return valid
                        }
                    }
                }
            }
            candidateIndex += 1
        }
        return nil
    }

    private static func isValidPageBoundary(
        nextFileOffset: UInt64,
        fileSize: UInt64,
        windowData: Data,
        windowStart: UInt64,
        expectedSerial: UInt32,
        handle: FileHandle
    ) -> Bool {
        if nextFileOffset == fileSize {
            return true
        }
        guard nextFileOffset + 27 <= fileSize else {
            return false
        }

        let localOffset = Int(nextFileOffset - windowStart)
        if localOffset >= 0 && localOffset + 27 <= windowData.count {
            return windowData[localOffset] == 0x4F
                && windowData[localOffset + 1] == 0x67
                && windowData[localOffset + 2] == 0x67
                && windowData[localOffset + 3] == 0x53
                && windowData[localOffset + 4] == 0
                && readUInt32LE(windowData, at: localOffset + 14) == expectedSerial
        }

        let savedOffset = (try? handle.offset()) ?? 0
        defer { try? handle.seek(toOffset: savedOffset) }
        try? handle.seek(toOffset: nextFileOffset)
        guard let nextHeader = try? handle.read(upToCount: 27), nextHeader.count == 27 else {
            return false
        }
        return nextHeader.prefix(4) == oggMagic
            && nextHeader[4] == 0
            && readUInt32LE(nextHeader, at: 14) == expectedSerial
    }

    // MARK: - Little-Endian Readers

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        var val: UInt64 = 0
        for i in 0..<8 {
            val |= UInt64(data[offset + i]) << (i * 8)
        }
        return val
    }
}
