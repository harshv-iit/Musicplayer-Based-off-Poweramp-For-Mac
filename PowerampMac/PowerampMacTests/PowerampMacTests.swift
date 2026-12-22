//
//  PowerampMacTests.swift
//  PowerampMacTests
//

import AppKit
import AVFoundation
import CoreAudio
import Foundation
import SwiftData
import Testing
@testable import PowerampMac

struct PowerampMacTests {

    @Test func formatBadgesAndSampleRates() {
        #expect(AudioFormatFormatter.badgeText(codec: "FLAC", bitDepth: 24, sampleRateHz: 96000, bitrateKbps: 0) == "FLAC 24-bit/96kHz")
        #expect(AudioFormatFormatter.badgeText(codec: "ALAC", bitDepth: 16, sampleRateHz: 44100, bitrateKbps: 0) == "ALAC 16-bit/44.1kHz")
        #expect(AudioFormatFormatter.badgeText(codec: "WAV", bitDepth: 24, sampleRateHz: 192000, bitrateKbps: 0) == "WAV 24-bit/192kHz")
        #expect(AudioFormatFormatter.badgeText(codec: "MP3", bitDepth: 0, sampleRateHz: 44100, bitrateKbps: 320) == "MP3 320kbps/44.1kHz")
        #expect(AudioFormatFormatter.badgeText(codec: "OPUS", bitDepth: 0, sampleRateHz: 48000, bitrateKbps: 128) == "OPUS 128kbps/48kHz")
        #expect(AudioFormatFormatter.supportedExtensions.contains("opus"))
        #expect(AudioFormatFormatter.durationString(seconds: 245) == "4:05")
        #expect(AudioFormatFormatter.durationString(seconds: 3661) == "1:01:01")
        #expect(AudioFormatFormatter.durationString(seconds: 153.8) == "2:34")
        #expect(AudioFormatFormatter.durationString(seconds: 153.4) == "2:33")
    }

    @Test func filenameFallbackParsing() {
        let parsed1 = AudioMetadataExtractor.parseFilenameFallback(fileName: "01 - Breathe (In the Air).flac")
        #expect(parsed1.trackNumber == 1)
        #expect(parsed1.title == "Breathe (In the Air)")

        let parsed2 = AudioMetadataExtractor.parseFilenameFallback(fileName: "12. Echoes.wav")
        #expect(parsed2.trackNumber == 12)
        #expect(parsed2.title == "Echoes")

        let parsed3 = AudioMetadataExtractor.parseFilenameFallback(fileName: "Improvisation.mp3")
        #expect(parsed3.trackNumber == 0)
        #expect(parsed3.title == "Improvisation")
    }

    @Test func extractMetadataAndScanTemporaryFolder() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacTestLib-\(UUID().uuidString)", isDirectory: true)
        let albumDir = tempRoot.appendingPathComponent("Artist/Test Album", isDirectory: true)
        try FileManager.default.createDirectory(at: albumDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let wavURL = albumDir.appendingPathComponent("03 - Sine Test.wav")
        try createTestWAVFile(at: wavURL, sampleRate: 48000, durationSeconds: 0.5)

        let meta = await AudioMetadataExtractor.extractMetadata(for: wavURL, rootFolderPath: tempRoot.path)
        #expect(meta.codec == "WAV")
        #expect(meta.sampleRateHz == 48000)
        #expect(meta.bitDepth == 16)
        #expect(meta.trackNumber == 3)
        #expect(meta.title == "Sine Test")
        #expect(meta.relativeFolderPath == "Artist/Test Album")
        #expect(meta.duration > 0.4)

        let peaks = await AudioMetadataExtractor.computeWaveformPeaks(for: wavURL, barCount: 32)
        #expect(peaks?.count == 32)

        let schema = Schema([LibraryFolder.self, TrackRecord.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])

        let scanner = LibraryScanner(modelContainer: container)
        await scanner.scanFolders([tempRoot]) { _ in }
        let snapshots = await scanner.fetchAllTrackSnapshots()
        #expect(snapshots.count == 1)
        #expect(snapshots.first?.formatBadgeText == "WAV 16-bit/48kHz")
    }

    @Test func extractSyntheticFLACMetadataAndEmbeddedArt() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacFLAC-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let flacURL = tempRoot.appendingPathComponent("unknown.flac")
        let jpegData = makeTestJPEGData()
        let flacData = makeSyntheticFLACHeaderData(
            sampleRate: 96000,
            channels: 2,
            bitDepth: 24,
            totalSamples: 96000 * 180,
            comments: [
                "TITLE=Money",
                "ARTIST=Pink Floyd",
                "ALBUM=The Dark Side of the Moon",
                "TRACKNUMBER=6/10",
                "DATE=1973"
            ],
            pictureJPEG: jpegData
        )
        try flacData.write(to: flacURL)

        let meta = await AudioMetadataExtractor.extractMetadata(for: flacURL, rootFolderPath: tempRoot.path)
        #expect(meta.codec == "FLAC")
        #expect(meta.sampleRateHz == 96000)
        #expect(meta.bitDepth == 24)
        #expect(meta.title == "Money")
        #expect(meta.artist == "Pink Floyd")
        #expect(meta.album == "The Dark Side of the Moon")
        #expect(meta.trackNumber == 6)
        #expect(meta.year == 1973)
        #expect(abs(meta.duration - 180.0) < 0.01)
        #expect(meta.artworkKey != nil)
    }

    @Test func extractAndDecodeOpusTrack() async throws {
        final class BundleAnchor {}
        let bundle = Bundle(for: BundleAnchor.self)
        let opusURL = try #require(bundle.url(forResource: "sample", withExtension: "opus"))

        let meta = await AudioMetadataExtractor.extractMetadata(
            for: opusURL,
            rootFolderPath: opusURL.deletingLastPathComponent().path
        )
        #expect(meta.codec == "OPUS")
        #expect(meta.sampleRateHz == 48000)
        #expect(meta.bitDepth == 0)
        #expect(meta.title == "Opus Reference")
        #expect(meta.artist == "Test Opus Artist")
        #expect(meta.album == "Opus Test Album")
        #expect(meta.trackNumber == 2)
        #expect(meta.year == 2025)
        #expect(abs(meta.duration - 0.3) < 0.0001)

        let audioFile = try AVAudioFile(forReading: opusURL)
        #expect(audioFile.length > 0)
        #expect(audioFile.processingFormat.sampleRate == 48000)
        #expect(abs(AudioDurationResolver.resolveDuration(for: opusURL, audioFile: audioFile) - meta.duration) < 0.0001)

        let peaks = await AudioMetadataExtractor.computeWaveformPeaks(for: opusURL, barCount: 24)
        #expect(peaks?.count == 24)
    }

    @Test func extractMultiPageOggOpusTagsAndArtwork() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacOpusArt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let opusURL = tempRoot.appendingPathComponent("art_test.opus")
        let jpegData = makeTestJPEGData()
        let oggData = makeSyntheticMultiPageOpusData(
            comments: [
                "TITLE=Sunroof",
                "ARTIST=Nicky Youre",
                "ARTIST=hey daisy",
                "ALBUM=Good Times Go",
                "TRACKNUMBER=1/12",
                "DATE=2022"
            ],
            pictureJPEG: jpegData
        )
        try oggData.write(to: opusURL)

        let meta = await AudioMetadataExtractor.extractMetadata(for: opusURL, rootFolderPath: tempRoot.path)
        #expect(meta.codec == "OPUS")
        #expect(meta.title == "Sunroof")
        #expect(meta.artist == "Nicky Youre, hey daisy")
        #expect(meta.album == "Good Times Go")
        #expect(meta.trackNumber == 1)
        #expect(meta.year == 2022)
        #expect(meta.artworkKey != nil)
    }

    @Test func extractLargeOver300PageOggOpusArtwork() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacOpusLargeArt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let opusURL = tempRoot.appendingPathComponent("01 - Pookkal Pookkum.opus")
        let jpegData = makeTestJPEGData()
        let oggData = makeSyntheticMultiPageOpusData(
            comments: [
                "TITLE=Pookkal Pookkum",
                "ARTIST=G.V. Prakash Kumar",
                "ALBUM=Madharasapattinam",
                "TRACKNUMBER=1"
            ],
            pictureJPEG: jpegData,
            maxPagePayloadBytes: 4080,
            paddingCommentLength: 1_400_000
        )
        try oggData.write(to: opusURL)

        let meta = await AudioMetadataExtractor.extractMetadata(for: opusURL, rootFolderPath: tempRoot.path)
        #expect(meta.title == "Pookkal Pookkum")
        #expect(meta.artist == "G.V. Prakash Kumar")
        #expect(meta.album == "Madharasapattinam")
        #expect(meta.artworkKey != nil)
    }

    @Test func rfc7845OpusDurationWithPreSkipSentinelAndLargeMultiPageTags() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacOpusDuration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Test 1: Multi-page OpusTags + audio pages + trailing -1 (0xFFFFFFFFFFFFFFFF) sentinel page
        let opusURL = tempRoot.appendingPathComponent("granule_test.opus")
        let preSkip: UInt16 = 312
        let expectedSamples: UInt64 = 48_000 * 153 + 38_400 // 153.8s -> rounds to 2:34
        let validLastGranule = UInt64(preSkip) + expectedSamples
        let oggData = makeSyntheticOpusWithAudioPages(
            preSkip: preSkip,
            comments: ["TITLE=Test Opus", "ARTIST=Test Artist"],
            pictureJPEG: makeTestJPEGData(),
            paddingCommentLength: 120_000,
            audioPageGranules: [
                UInt64(preSkip) + 96_000,
                UInt64.max, // mid-stream sentinel
                validLastGranule,
                UInt64.max  // trailing sentinel page must be skipped
            ],
            audioPayloadBytesPerPage: 2048
        )
        try oggData.write(to: opusURL)

        let extractedDur = OggOpusParser.extractDuration(from: opusURL)
        #expect(extractedDur != nil)
        #expect(abs((extractedDur ?? 0) - 153.8) < 0.0001)

        let meta = await AudioMetadataExtractor.extractMetadata(for: opusURL, rootFolderPath: tempRoot.path)
        #expect(abs(meta.duration - 153.8) < 0.0001)
        #expect(AudioFormatFormatter.durationString(seconds: meta.duration) == "2:34")
        #expect(abs(AudioDurationResolver.resolveDuration(for: opusURL) - meta.duration) < 0.0001)

        // Test 2: Large > 600 KB audio stream (exercises EOF backward window scanner) + sentinel page
        let largeOpusURL = tempRoot.appendingPathComponent("large_tail_test.opus")
        let largeGranules = (1...200).map { idx -> UInt64 in
            if idx == 200 { return UInt64.max }
            if idx == 199 { return validLastGranule }
            return UInt64(preSkip) + UInt64(idx) * 24_000
        }
        let largeData = makeSyntheticOpusWithAudioPages(
            preSkip: preSkip,
            comments: ["TITLE=Large Opus"],
            pictureJPEG: makeTestJPEGData(),
            paddingCommentLength: 0,
            audioPageGranules: largeGranules,
            audioPayloadBytesPerPage: 4080
        )
        try largeData.write(to: largeOpusURL)

        let largeDur = OggOpusParser.extractDuration(from: largeOpusURL)
        #expect(largeDur != nil)
        #expect(abs((largeDur ?? 0) - 153.8) < 0.0001)
    }

    @Test func srtLyricsParsingAndSync() async throws {
        let srtSample = """
        1
        00:00:01,500 --> 00:00:04,200
        <i>First synced line</i>

        2
        00:00:05.000 --> 00:00:08.500
        {\\an8}Second line
        With second row
        """

        let parsed = LyricsService.parseSRT(srtSample)
        #expect(parsed.count == 2)
        #expect(parsed[0].text == "First synced line")
        #expect(abs(parsed[0].startTime - 1.5) < 0.001)
        #expect(parsed[1].text == "Second line\nWith second row")
        #expect(abs(parsed[1].startTime - 5.0) < 0.001)

        #expect(LyricsService.activeLineIndex(in: parsed, at: 0.5) == nil)
        #expect(LyricsService.activeLineIndex(in: parsed, at: 2.0) == 0)
        #expect(LyricsService.activeLineIndex(in: parsed, at: 6.2) == 1)

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacLyrics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let audioURL = tempRoot.appendingPathComponent("Trap Queen.opus")
        let srtURL = tempRoot.appendingPathComponent("Trap Queen.srt")
        try Data().write(to: audioURL)
        try srtSample.write(to: srtURL, atomically: true, encoding: .utf8)

        let loaded = await LyricsService.loadSyncedLyrics(for: audioURL)
        #expect(loaded.count == 2)
        #expect(loaded.first?.text == "First synced line")
    }

    @Test func lrcLyricsParsingAndStemFallback() async throws {
        let lrcSample = """
        [ti:MONEY ON THE DASH]
        [ar:Elley Duhé]
        [00:08.50]First verse <00:09.10>line
        [00:15.25][01:02.00]Chorus line
        """

        let parsed = LyricsService.parseLRC(lrcSample)
        #expect(parsed.count == 3)
        #expect(parsed[0].text == "First verse line")
        #expect(abs(parsed[0].startTime - 8.5) < 0.01)
        #expect(parsed[1].text == "Chorus line")
        #expect(abs(parsed[2].startTime - 62.0) < 0.01)

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacLRC-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // Test matching "02 - MONEY ON THE DASH.opus" -> "MONEY ON THE DASH.lrc" (without track prefix)
        let audioURL = tempRoot.appendingPathComponent("02 - MONEY ON THE DASH.opus")
        let lrcURL = tempRoot.appendingPathComponent("MONEY ON THE DASH.lrc")
        try Data().write(to: audioURL)
        try lrcSample.write(to: lrcURL, atomically: true, encoding: .utf8)

        let loaded = await LyricsService.loadSyncedLyrics(for: audioURL, trackTitle: "MONEY ON THE DASH")
        #expect(loaded.count == 3)
        #expect(loaded.first?.text == "First verse line")
    }

    @MainActor
    @Test func inAppPlaylistPersistence() throws {
        let schema = Schema([LibraryFolder.self, TrackRecord.self, PlaylistRecord.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [config])

        let store = LibraryStore(modelContainer: container)
        let track1 = TrackItem(
            filePath: "/music/01 - Track A.opus",
            folderRootPath: "/music",
            relativeFolderPath: "",
            folderName: "music",
            fileName: "01 - Track A.opus",
            title: "Track A",
            artist: "Artist",
            album: "Album",
            albumArtist: "Artist",
            trackNumber: 1,
            discNumber: 1,
            year: 2025,
            duration: 180,
            codec: "OPUS",
            sampleRateHz: 48000,
            bitDepth: 0,
            bitrateKbps: 160,
            channelCount: 2,
            fileSizeBytes: 1024,
            modificationDate: .now
        )
        let track2 = TrackItem(
            filePath: "/music/02 - Track B.flac",
            folderRootPath: "/music",
            relativeFolderPath: "",
            folderName: "music",
            fileName: "02 - Track B.flac",
            title: "Track B",
            artist: "Artist",
            album: "Album",
            albumArtist: "Artist",
            trackNumber: 2,
            discNumber: 1,
            year: 2025,
            duration: 210,
            codec: "FLAC",
            sampleRateHz: 96000,
            bitDepth: 24,
            bitrateKbps: 0,
            channelCount: 2,
            fileSizeBytes: 4096,
            modificationDate: .now
        )

        let created = store.createPlaylist(name: "Late Night", initialTracks: [track1, track1])
        #expect(created != nil)
        #expect(store.playlists.count == 1)
        #expect(store.playlists.first?.trackPaths == [track1.filePath])

        if let id = created?.id {
            store.addTracks([track2], toPlaylist: id)
            #expect(store.playlists.first?.trackPaths == [track1.filePath, track2.filePath])

            store.renamePlaylist(id: id, newName: "Midnight Drive")
            #expect(store.playlists.first?.name == "Midnight Drive")

            store.removeTrack(at: 0, fromPlaylist: id)
            #expect(store.playlists.first?.trackPaths == [track2.filePath])

            store.deletePlaylist(id: id)
            #expect(store.playlists.isEmpty)
        }
    }

    @MainActor
    @Test func trackSortingModes() {
        let older = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 2_000)
        let a = TrackItem(
            filePath: "/m/z.opus", folderRootPath: "/m", relativeFolderPath: "", folderName: "m",
            fileName: "02 - Alpha.opus", title: "Alpha", artist: "Zed", album: "B", albumArtist: "Zed",
            trackNumber: 2, discNumber: 1, year: 2024, duration: 240, codec: "OPUS",
            sampleRateHz: 48000, bitDepth: 0, bitrateKbps: 128, channelCount: 2,
            fileSizeBytes: 100, modificationDate: older
        )
        let b = TrackItem(
            filePath: "/m/a.flac", folderRootPath: "/m", relativeFolderPath: "", folderName: "m",
            fileName: "01 - Beta.flac", title: "Beta", artist: "Amy", album: "A", albumArtist: "Amy",
            trackNumber: 1, discNumber: 1, year: 2024, duration: 120, codec: "FLAC",
            sampleRateHz: 96000, bitDepth: 24, bitrateKbps: 0, channelCount: 2,
            fileSizeBytes: 200, modificationDate: newer
        )

        #expect(LibraryStore.sortTracks([b, a], order: .title, ascending: true).map(\.title) == ["Alpha", "Beta"])
        #expect(LibraryStore.sortTracks([b, a], order: .title, ascending: false).map(\.title) == ["Beta", "Alpha"])
        #expect(LibraryStore.sortTracks([a, b], order: .artist, ascending: true).map(\.artist) == ["Amy", "Zed"])
        #expect(LibraryStore.sortTracks([a, b], order: .duration, ascending: true).map(\.title) == ["Beta", "Alpha"])
        #expect(LibraryStore.sortTracks([a, b], order: .dateModified, ascending: false).map(\.title) == ["Beta", "Alpha"])
        #expect(LibraryStore.sortTracks([a, b], order: .sampleRate, ascending: false).map(\.title) == ["Beta", "Alpha"])
    }

    @Test func stereoWidthGainLawAndClamping() {
        #expect(StereoWidthGainLaw.clamped(-1.5) == -0.9)
        #expect(StereoWidthGainLaw.clamped(1.5) == 0.9)

        let unity = StereoWidthGainLaw.gains(forSlider: 0.0, bypassed: false)
        #expect(abs(unity.midGain - 1.0) < 1e-5)
        #expect(abs(unity.sideGain - 1.0) < 1e-5)
        #expect(abs(StereoWidthGainLaw.sideMidDeltaDB(forSlider: 0.0)) < 1e-5)

        let monoFocus = StereoWidthGainLaw.gains(forSlider: 0.9, bypassed: false)
        #expect(monoFocus.midGain > 1.4 && monoFocus.midGain < 1.42)
        #expect(monoFocus.sideGain > 0.10 && monoFocus.sideGain < 0.12)
        #expect(StereoWidthGainLaw.sideMidDeltaDB(forSlider: 0.9) < -20.0)

        let ultraWide = StereoWidthGainLaw.gains(forSlider: -0.9, bypassed: false)
        #expect(ultraWide.midGain > 0.10 && ultraWide.midGain < 0.12)
        #expect(ultraWide.sideGain > 1.4 && ultraWide.sideGain < 1.42)
        #expect(StereoWidthGainLaw.sideMidDeltaDB(forSlider: -0.9) > 20.0)

        let bypassed = StereoWidthGainLaw.gains(forSlider: -0.9, bypassed: true)
        #expect(bypassed.midGain == 1.0)
        #expect(bypassed.sideGain == 1.0)
    }

    @Test func stereoWidthKernelZeroPhaseMatrixAndCorrelation() {
        let count = 1024
        var left = [Float](repeating: 0, count: count)
        var right = [Float](repeating: 0, count: count)

        // 1. Orthogonal stereo signals (L = sin, R = cos over integer cycles) -> correlation ~ 0.0
        for i in 0..<count {
            let phase = 2.0 * Float.pi * 8.0 * Float(i) / Float(count)
            left[i] = sin(phase) * 0.6
            right[i] = cos(phase) * 0.6
        }
        let origLeft = left
        let origRight = right

        let kernel = StereoWidthDSPKernel()
        var lastTelemetry = (correlation: Float(0), activeSignal: false)
        for _ in 0..<8 {
            left = origLeft
            right = origRight
            lastTelemetry = left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    kernel.processStereoInPlace(
                        left: lBuf.baseAddress!,
                        right: rBuf.baseAddress!,
                        frameCount: count,
                        targetMidGain: 1.0,
                        targetSideGain: 1.0
                    )
                }
            }
        }

        // Exact zero-phase unity passthrough
        for i in 0..<count {
            #expect(abs(left[i] - origLeft[i]) < 1e-5)
            #expect(abs(right[i] - origRight[i]) < 1e-5)
        }
        #expect(lastTelemetry.activeSignal)
        #expect(abs(lastTelemetry.correlation) < 0.05)

        // 2. Narrow toward Mid (+0.9) -> correlation rises toward +1.0
        let monoGains = StereoWidthGainLaw.gains(forSlider: 0.9)
        for _ in 0..<12 {
            left = origLeft
            right = origRight
            lastTelemetry = left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    kernel.processStereoInPlace(
                        left: lBuf.baseAddress!,
                        right: rBuf.baseAddress!,
                        frameCount: count,
                        targetMidGain: monoGains.midGain,
                        targetSideGain: monoGains.sideGain
                    )
                }
            }
        }
        #expect(lastTelemetry.correlation > 0.95)

        // 3. Widen toward Side (-0.9) -> correlation drops toward -1.0
        let wideGains = StereoWidthGainLaw.gains(forSlider: -0.9)
        for _ in 0..<12 {
            left = origLeft
            right = origRight
            lastTelemetry = left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    kernel.processStereoInPlace(
                        left: lBuf.baseAddress!,
                        right: rBuf.baseAddress!,
                        frameCount: count,
                        targetMidGain: wideGains.midGain,
                        targetSideGain: wideGains.sideGain
                    )
                }
            }
        }
        #expect(lastTelemetry.correlation < -0.95)
    }

    @MainActor
    @Test func stereoWidthAudioUnitGraphRendering() async throws {
        StereoWidthAudioUnit.ensureRegistered()

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 96000, channels: 2)!
        try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 1024)

        let unit = try await AVAudioUnit.instantiate(
            with: StereoWidthAudioUnit.componentDescription,
            options: .loadInProcess
        )
        let au = try #require(unit.auAudioUnit as? StereoWidthAudioUnit)
        au.updateStereoWidth(sliderValue: -0.9, bypassed: false)
        au.updateMasterVolume(1.0)
        au.updatePreampGain(1.0)

        // Direct graph bypassing mainMixerNode
        engine.attach(player)
        engine.attach(unit)
        engine.connect(player, to: unit, format: fmt)
        engine.connect(unit, to: engine.outputNode, format: fmt)
        try engine.start()

        #expect(!engine.attachedNodes.contains { $0 is AVAudioMixerNode })

        // Input: Left = 0.5, Right = 0.0 -> M = 0.25, S = 0.25
        // At c = -0.9: gM ~ 0.111, gS ~ 1.410 -> L ~ 0.380, R ~ -0.324
        let src = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 512)!
        src.frameLength = 512
        for i in 0..<512 {
            src.floatChannelData![0][i] = 0.5
            src.floatChannelData![1][i] = 0.0
        }
        player.scheduleBuffer(src, at: nil, options: .loops, completionHandler: nil)
        player.play()

        let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 512)!
        let status = try engine.renderOffline(512, to: out)
        #expect(status == .success)

        let outL = out.floatChannelData![0][450]
        let outR = out.floatChannelData![1][450]
        #expect(outL > 0.25)
        #expect(outR < -0.20)

        let telemetry = au.readTelemetry()
        #expect(telemetry.activeSignal)
        #expect(telemetry.correlation < -0.20)

        for _ in 0..<6 {
            let nextStatus = try engine.renderOffline(512, to: out)
            #expect(nextStatus == .success)
        }
        let converged = au.readTelemetry()
        #expect(converged.correlation < -0.75)
    }

    @Test func rfc7845OpusR128ParsingAndNormalization() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacOpusR128-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. Verify R128_TRACK_GAIN (-1536 Q7.8 = -6.0 dB at -23 LUFS) shifts by +5.0 dB to -1.0 dB (-18 LUFS),
        //    takes precedence over stray REPLAYGAIN_* tags, and respects OpusHead.output_gain without double-applying.
        let opusURL = tempRoot.appendingPathComponent("r128_test.opus")
        let opusData = makeSyntheticMultiPageOpusData(
            comments: [
                "TITLE=R128 Test",
                "REPLAYGAIN_TRACK_GAIN=-9.50 dB",
                "REPLAYGAIN_ALBUM_GAIN=-10.00 dB",
                "R128_TRACK_GAIN=-1536", // -6.0 dB @ -23 LUFS -> -1.0 dB @ -18 LUFS
                "R128_ALBUM_GAIN=-2048"  // -8.0 dB @ -23 LUFS -> -3.0 dB @ -18 LUFS
            ],
            pictureJPEG: makeTestJPEGData(),
            outputGainQ78: -512 // -2.0 dB header output_gain
        )
        try opusData.write(to: opusURL)

        // When decoder does NOT apply header output_gain (CoreAudio AVAudioFile behavior):
        // total track gain = -6.0 + 5.0 + (-2.0) = -3.0 dB; album = -8.0 + 5.0 + (-2.0) = -5.0 dB
        let metaNoDecoderGain = ReplayGainReader.readMetadata(from: opusURL, decoderAppliesOpusHeaderOutputGain: false)
        #expect(metaNoDecoderGain.isOpusR128)
        #expect(abs(metaNoDecoderGain.opusHeaderOutputGainDB - (-2.0)) < 1e-6)
        #expect(abs((metaNoDecoderGain.trackGainDB ?? 0) - (-3.0)) < 1e-6)
        #expect(abs((metaNoDecoderGain.albumGainDB ?? 0) - (-5.0)) < 1e-6)

        // When a decoder ALREADY applies header output_gain, never double-apply it:
        // total track gain = -6.0 + 5.0 = -1.0 dB; album = -8.0 + 5.0 = -3.0 dB
        let metaWithDecoderGain = ReplayGainReader.readMetadata(from: opusURL, decoderAppliesOpusHeaderOutputGain: true)
        #expect(metaWithDecoderGain.isOpusR128)
        #expect(abs((metaWithDecoderGain.trackGainDB ?? 0) - (-1.0)) < 1e-6)
        #expect(abs((metaWithDecoderGain.albumGainDB ?? 0) - (-3.0)) < 1e-6)
    }

    @Test func replayGainTrackAlbumFallbackAndClippingPrevention() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacRG-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. FLAC with track tags only (no album tags) -> album source falls back to track tags
        let flacURL = tempRoot.appendingPathComponent("track_only.flac")
        let flacData = makeSyntheticFLACHeaderData(
            sampleRate: 48000,
            channels: 2,
            bitDepth: 24,
            totalSamples: 48000 * 10,
            comments: [
                "TITLE=Clipping Prevention Test",
                "REPLAYGAIN_TRACK_GAIN=+6.00 dB",
                "REPLAYGAIN_TRACK_PEAK=0.800000"
            ],
            pictureJPEG: makeTestJPEGData()
        )
        try flacData.write(to: flacURL)

        let flacRG = ReplayGainReader.readMetadata(from: flacURL)
        #expect(abs((flacRG.trackGainDB ?? 0) - 6.0) < 1e-6)
        #expect(flacRG.albumGainDB == nil)
        #expect(abs((flacRG.trackPeak ?? 0) - 0.8) < 1e-6)

        // Album fallback to Track gain; with clipping prevention at peak 0.8:
        // +6 dB (~1.995x) * 0.8 = 1.596 > 1.0 -> clamped to 1.0 / 0.8 = 1.25
        let preventClipSettings = ReplayGainSettings(
            enabled: true,
            mode: .albumFallbackTrack,
            rgPreampDB: 0.0,
            untaggedPreampDB: 0.0,
            preventClipping: true
        )
        let clampedGain = ReplayGainReader.resolveLinearGain(metadata: flacRG, settings: preventClipSettings)
        #expect(abs(clampedGain - 1.25) < 1e-4)

        // preventClipping OFF applies full +6.0 dB (~1.99526)
        let allowClipSettings = ReplayGainSettings(
            enabled: true,
            mode: .albumFallbackTrack,
            rgPreampDB: 0.0,
            untaggedPreampDB: 0.0,
            preventClipping: false
        )
        let fullGain = ReplayGainReader.resolveLinearGain(metadata: flacRG, settings: allowClipSettings)
        #expect(abs(fullGain - powf(10.0, 6.0 / 20.0)) < 1e-4)

        // enabled == false yields exact 0.0 dB (unity 1.0), ignoring RG and untagged preamp offsets
        let offSettings = ReplayGainSettings(
            enabled: false,
            mode: .track,
            rgPreampDB: 3.0,
            untaggedPreampDB: -6.0,
            preventClipping: true
        )
        let offGain = ReplayGainReader.resolveLinearGain(metadata: flacRG, settings: offSettings)
        #expect(abs(offGain - 1.0) < 1e-6)

        // 2. ID3v2.4 MP3 TXXX ReplayGain parsing (both Track & Album)
        let mp3URL = tempRoot.appendingPathComponent("tagged.mp3")
        try makeSyntheticID3v24Data(txxxTags: [
            ("REPLAYGAIN_TRACK_GAIN", "-4.50 dB"),
            ("REPLAYGAIN_TRACK_PEAK", "0.95"),
            ("REPLAYGAIN_ALBUM_GAIN", "-7.25 dB"),
            ("REPLAYGAIN_ALBUM_PEAK", "0.98")
        ]).write(to: mp3URL)

        let mp3RG = ReplayGainReader.readMetadata(from: mp3URL)
        #expect(abs((mp3RG.trackGainDB ?? 0) - (-4.5)) < 1e-6)
        #expect(abs((mp3RG.albumGainDB ?? 0) - (-7.25)) < 1e-6)
        #expect(abs((mp3RG.albumPeak ?? 0) - 0.98) < 1e-6)
    }

    @Test func stereoLinkedZeroDBFSLimiterAndDVCHeadroom() {
        let count = 512
        var left = [Float](repeating: 1.6, count: count)
        var right = [Float](repeating: 0.8, count: count) // 2:1 stereo balance

        let kernel = StereoWidthDSPKernel()
        kernel.configure(sampleRate: 48_000)

        let result = left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                return withUnsafeMutablePointer(to: &pair) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                        kernel.processInPlace(
                            channels: ptrs,
                            channelCount: 2,
                            frameCount: count,
                            targetPreampGain: 1.0,
                            targetMidGain: 1.0,
                            targetSideGain: 1.0,
                            targetMasterVolume: 1.0
                        )
                    }
                }
            }
        }

        #expect(result.limiterMinGain < 0.65)
        for i in 0..<count {
            #expect(abs(left[i]) <= 1.0)
            #expect(abs(right[i]) <= 1.0)
            // Stereo-linked detection clamps L and R by the exact same gain, preserving the 2:1 ratio
            #expect(abs(left[i] - 2.0 * right[i]) < 1e-5)
        }

        // Verify downstream Master Volume preserves internal DSP headroom:
        // +6 dB preamp boost on 0.6 input pushes internal signal to 1.2 (> 0 dBFS),
        // then -6 dB (0.5x) downstream Master Volume brings it back to 0.6 BEFORE the limiter!
        var headroomL = [Float](repeating: 0.6, count: count)
        var headroomR = [Float](repeating: 0.6, count: count)
        let dvcKernel = StereoWidthDSPKernel()
        dvcKernel.configure(sampleRate: 48_000)
        dvcKernel.snapToTargets(preamp: 2.0, mid: 1.0, side: 1.0, masterVolume: 0.5)

        let dvcResult = headroomL.withUnsafeMutableBufferPointer { lBuf in
            headroomR.withUnsafeMutableBufferPointer { rBuf in
                var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                return withUnsafeMutablePointer(to: &pair) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                        dvcKernel.processInPlace(
                            channels: ptrs,
                            channelCount: 2,
                            frameCount: count,
                            targetPreampGain: 2.0,
                            targetMidGain: 1.0,
                            targetSideGain: 1.0,
                            targetMasterVolume: 0.5
                        )
                    }
                }
            }
        }

        #expect(dvcResult.limiterMinGain == 1.0)
        #expect(abs(headroomL[count - 1] - 0.6) < 1e-5)
        #expect(abs(headroomR[count - 1] - 0.6) < 1e-5)
    }

    @Test func concurrentIsolatedAUAudioUnitInstances() async throws {
        StereoWidthAudioUnit.ensureRegistered()

        func renderInstance(slider: Double) async throws -> Float {
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
            try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 512)

            let unit = try await AVAudioUnit.instantiate(
                with: StereoWidthAudioUnit.componentDescription,
                options: .loadInProcess
            )
            let au = try #require(unit.auAudioUnit as? StereoWidthAudioUnit)
            au.updateStereoWidth(sliderValue: slider, bypassed: false)
            au.updatePreampGain(1.0)
            au.updateMasterVolume(1.0)

            engine.attach(player)
            engine.attach(unit)
            engine.connect(player, to: unit, format: fmt)
            engine.connect(unit, to: engine.outputNode, format: fmt)
            try engine.start()

            let src = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 512)!
            src.frameLength = 512
            for i in 0..<512 {
                let phase = 2.0 * Float.pi * 4.0 * Float(i) / 512.0
                src.floatChannelData![0][i] = sin(phase) * 0.5
                src.floatChannelData![1][i] = cos(phase) * 0.5
            }
            player.scheduleBuffer(src, at: nil, options: .loops, completionHandler: nil)
            player.play()

            let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 512)!
            for _ in 0..<10 {
                let status = try engine.renderOffline(512, to: out)
                #expect(status == .success)
            }
            return au.readTelemetry().correlation
        }

        async let monoFocusCorr = renderInstance(slider: 0.9)
        async let ultraWideCorr = renderInstance(slider: -0.9)

        let (monoR, wideR) = try await (monoFocusCorr, ultraWideCorr)
        #expect(monoR > 0.85)
        #expect(wideR < -0.85)
    }

    @Test func dynamicSampleRateSelectionWithoutCeiling() {
        let usbDacRates = [44_100.0, 48_000.0, 88_200.0, 96_000.0, 176_400.0, 192_000.0, 384_000.0]
            .map { AudioValueRange(mMinimum: $0, mMaximum: $0) }
        #expect(SampleRateManager.selectBestSupportedSampleRate(for: 192_000, supportedRanges: usbDacRates) == 192_000)
        #expect(SampleRateManager.selectBestSupportedSampleRate(for: 384_000, supportedRanges: usbDacRates) == 384_000)

        let limitedRates = [44_100.0, 48_000.0, 88_200.0, 96_000.0]
            .map { AudioValueRange(mMinimum: $0, mMaximum: $0) }
        // Exact match
        #expect(SampleRateManager.selectBestSupportedSampleRate(for: 44_100, supportedRanges: limitedRates) == 44_100)
        // Integer multiple preference when 44.1k is missing
        let no441Rates = [48_000.0, 88_200.0, 96_000.0]
            .map { AudioValueRange(mMinimum: $0, mMaximum: $0) }
        #expect(SampleRateManager.selectBestSupportedSampleRate(for: 44_100, supportedRanges: no441Rates) == 88_200)
        // Exceeding device ceiling -> integer divisor fallback (192k -> 96k)
        #expect(SampleRateManager.selectBestSupportedSampleRate(for: 192_000, supportedRanges: limitedRates) == 96_000)
    }

    @Test func libraryPresentationModes() {
        #expect(LibraryPresentationMode.fromZoomScale(0.95) == .compactList)
        #expect(LibraryPresentationMode.fromZoomScale(1.45) == .largeList)
        #expect(LibraryPresentationMode.fromZoomScale(1.90) == .gridSmall)
        #expect(LibraryPresentationMode.fromZoomScale(2.45) == .gridLarge)
        #expect(!LibraryPresentationMode.largeList.isGrid)
        #expect(LibraryPresentationMode.gridSmall.isGrid)
    }

    @Test func artworkPaletteExtraction() {
        let size = NSSize(width: 32, height: 32)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(srgbRed: 0.9, green: 0.25, blue: 0.15, alpha: 1.0).setFill()
        NSRect(origin: .zero, size: size).fill()
        image.unlockFocus()

        let palette = ArtworkCache.extractPalette(from: image)
        #expect(palette.primaryHex.hasPrefix("#"))
        #expect(palette.primaryHex.count == 7)
        #expect(palette.accentHex.hasPrefix("#"))
    }

    @Test func reverbTrueStereoPreservationNoMonoSumming() {
        let count = 2048
        let params = ReverbParameters(
            damp: 0.40,
            filter: 0.90,
            fade: 0.50,
            preDelay: 0.0,
            preDelayMix: 0.50,
            size: 0.50,
            mix: 1.0
        )

        // 1. Hard-panned Left impulse (L = 1.0, R = 0.0)
        var leftFromL = [Float](repeating: 0, count: count)
        var rightFromL = [Float](repeating: 0, count: count)
        leftFromL[0] = 1.0

        let kernelL = DattorroPlateReverbKernel()
        kernelL.configure(sampleRate: 48_000)
        kernelL.snapToTargets(parameters: params, enabled: true, flushCounter: 0)
        leftFromL.withUnsafeMutableBufferPointer { lBuf in
            rightFromL.withUnsafeMutableBufferPointer { rBuf in
                kernelL.processStereoInPlace(
                    left: lBuf.baseAddress!,
                    right: rBuf.baseAddress!,
                    frameCount: count,
                    targetParameters: params,
                    enabled: true,
                    flushCounter: 0
                )
            }
        }

        // Verify asymmetric stereo early reflections (not identical mono-summed L/R)
        var maxLRDiff: Float = 0
        var energyL: Double = 0
        var energyR: Double = 0
        for i in 0..<count {
            maxLRDiff = max(maxLRDiff, abs(leftFromL[i] - rightFromL[i]))
            energyL += Double(leftFromL[i] * leftFromL[i])
            energyR += Double(rightFromL[i] * rightFromL[i])
        }
        #expect(maxLRDiff > 0.02)
        #expect(energyL > energyR * 1.2)

        // 2. Hard-panned Right impulse (L = 0.0, R = 1.0) must NOT match L-panned output
        var leftFromR = [Float](repeating: 0, count: count)
        var rightFromR = [Float](repeating: 0, count: count)
        rightFromR[0] = 1.0

        let kernelR = DattorroPlateReverbKernel()
        kernelR.configure(sampleRate: 48_000)
        kernelR.snapToTargets(parameters: params, enabled: true, flushCounter: 0)
        leftFromR.withUnsafeMutableBufferPointer { lBuf in
            rightFromR.withUnsafeMutableBufferPointer { rBuf in
                kernelR.processStereoInPlace(
                    left: lBuf.baseAddress!,
                    right: rBuf.baseAddress!,
                    frameCount: count,
                    targetParameters: params,
                    enabled: true,
                    flushCounter: 0
                )
            }
        }

        var energyFromR_L: Double = 0
        var energyFromR_R: Double = 0
        var crossDiff: Float = 0
        for i in 0..<count {
            energyFromR_L += Double(leftFromR[i] * leftFromR[i])
            energyFromR_R += Double(rightFromR[i] * rightFromR[i])
            crossDiff = max(crossDiff, abs(leftFromL[i] - leftFromR[i]))
        }
        #expect(energyFromR_R > energyFromR_L * 1.2)
        #expect(crossDiff > 0.02)
    }

    @MainActor
    @Test func reverbStabilityAndSampleRateScalingAcrossRates() async throws {
        StereoWidthAudioUnit.ensureRegistered()
        let extreme = ReverbParameters(
            damp: 0.0,
            filter: 1.0,
            fade: 1.0,
            preDelay: 1.0,
            preDelayMix: 1.0,
            size: 1.0,
            mix: 1.0
        )

        for sr in [44_100.0, 48_000.0, 96_000.0, 192_000.0] {
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
            let chunk: AVAudioFrameCount = 2048
            try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: chunk)

            let unit = try await AVAudioUnit.instantiate(
                with: StereoWidthAudioUnit.componentDescription,
                options: .loadInProcess
            )
            let au = try #require(unit.auAudioUnit as? StereoWidthAudioUnit)
            au.updateStereoWidth(sliderValue: 0.0, bypassed: true)
            au.updatePreampGain(1.0)
            au.updateMasterVolume(1.0)
            au.updateReverb(parameters: extreme, enabled: true)

            engine.attach(player)
            engine.attach(unit)
            engine.connect(player, to: unit, format: fmt)
            engine.connect(unit, to: engine.outputNode, format: fmt)
            try engine.start()

            // Continuous stereo excitation followed by silence tail (~1.5s total)
            let src = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk)!
            src.frameLength = chunk
            for i in 0..<Int(chunk) {
                let phase = 2.0 * Double.pi * 440.0 * Double(i) / sr
                src.floatChannelData![0][i] = Float(sin(phase) * 0.75)
                src.floatChannelData![1][i] = Float(cos(phase) * 0.75)
            }
            let silence = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk)!
            silence.frameLength = chunk
            player.scheduleBuffer(src, at: nil, options: [], completionHandler: nil)
            player.scheduleBuffer(silence, at: nil, options: .loops, completionHandler: nil)
            player.play()

            let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: chunk)!
            let totalBlocks = max(16, Int((1.5 * sr / Double(chunk)).rounded()))
            var peakTail: Float = 0

            for block in 0..<totalBlocks {
                let status = try engine.renderOffline(chunk, to: out)
                #expect(status == .success)
                let ch0 = out.floatChannelData![0]
                let ch1 = out.floatChannelData![1]
                for i in 0..<Int(chunk) {
                    let sL = ch0[i]
                    let sR = ch1[i]
                    #expect(sL.isFinite && sR.isFinite)
                    #expect(abs(sL) <= 1.0 && abs(sR) <= 1.0)
                    if block >= 2 {
                        peakTail = max(peakTail, abs(sL), abs(sR))
                    }
                }
            }
            #expect(peakTail > 0.001)
            engine.stop()
        }

        // Verify dynamic 29,761 Hz -> active fs pre-delay timing invariance (48 kHz vs 96 kHz)
        func measurePreDelayOnsetMs(sampleRate sr: Double) -> Double {
            let count = Int(sr * 0.12)
            var l = [Float](repeating: 0, count: count)
            var r = [Float](repeating: 0, count: count)
            l[0] = 1.0
            let pdParams = ReverbParameters(
                damp: 0.4, filter: 1.0, fade: 0.4, preDelay: 0.50, preDelayMix: 1.0, size: 0.5, mix: 1.0
            )
            let kernel = DattorroPlateReverbKernel()
            kernel.configure(sampleRate: sr)
            kernel.snapToTargets(parameters: pdParams, enabled: true, flushCounter: 0)
            l.withUnsafeMutableBufferPointer { lBuf in
                r.withUnsafeMutableBufferPointer { rBuf in
                    kernel.processStereoInPlace(
                        left: lBuf.baseAddress!,
                        right: rBuf.baseAddress!,
                        frameCount: count,
                        targetParameters: pdParams,
                        enabled: true,
                        flushCounter: 0
                    )
                }
            }
            let firstIdx = l.firstIndex(where: { abs($0) > 1e-4 }) ?? 0
            return Double(firstIdx) / sr * 1000.0
        }

        let onset48 = measurePreDelayOnsetMs(sampleRate: 48_000)
        let onset96 = measurePreDelayOnsetMs(sampleRate: 96_000)
        #expect(abs(onset48 - 60.0) < 2.0)
        #expect(abs(onset96 - 60.0) < 2.0)
        #expect(abs(onset48 - onset96) < 1.0)
    }

    @MainActor
    @Test func reverbTankFlushZeroesTailCompletely() async throws {
        StereoWidthAudioUnit.ensureRegistered()

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let frames: AVAudioFrameCount = 512
        try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: frames)

        let unit = try await AVAudioUnit.instantiate(
            with: StereoWidthAudioUnit.componentDescription,
            options: .loadInProcess
        )
        let au = try #require(unit.auAudioUnit as? StereoWidthAudioUnit)
        let params = ReverbParameters(
            damp: 0.20,
            filter: 0.90,
            fade: 0.85,
            preDelay: 0.05,
            preDelayMix: 0.50,
            size: 0.70,
            mix: 1.0
        )
        au.updateStereoWidth(sliderValue: 0.0, bypassed: true)
        au.updatePreampGain(1.0)
        au.updateMasterVolume(1.0)
        au.updateReverb(parameters: params, enabled: true)

        engine.attach(player)
        engine.attach(unit)
        engine.connect(player, to: unit, format: fmt)
        engine.connect(unit, to: engine.outputNode, format: fmt)
        try engine.start()

        let impulse = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
        impulse.frameLength = frames
        impulse.floatChannelData![0][0] = 0.9
        impulse.floatChannelData![1][0] = -0.9

        let silence = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
        silence.frameLength = frames

        player.scheduleBuffer(impulse, at: nil, options: [], completionHandler: nil)
        player.scheduleBuffer(silence, at: nil, options: .loops, completionHandler: nil)
        player.play()

        let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
        #expect(try engine.renderOffline(frames, to: out) == .success)
        #expect(try engine.renderOffline(frames, to: out) == .success)

        // Confirm strong non-zero reverb tail before flush
        var preFlushPeak: Float = 0
        for i in 0..<Int(frames) {
            preFlushPeak = max(preFlushPeak, abs(out.floatChannelData![0][i]), abs(out.floatChannelData![1][i]))
        }
        #expect(preFlushPeak > 0.01)

        // Trigger lock-free tank flush and render through the ~4 ms (192-sample) click-free fade-out window
        au.flushReverbTank()
        #expect(try engine.renderOffline(frames, to: out) == .success)
        // End of 512-frame flush block must already be zeroed
        #expect(out.floatChannelData![0][Int(frames) - 1] == 0.0)
        #expect(out.floatChannelData![1][Int(frames) - 1] == 0.0)

        // Subsequent block of silence must produce exact 0.0 across every sample (zero carryover)
        let postFlushOut = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
        #expect(try engine.renderOffline(frames, to: postFlushOut) == .success)
        for i in 0..<Int(frames) {
            #expect(postFlushOut.floatChannelData![0][i] == 0.0)
            #expect(postFlushOut.floatChannelData![1][i] == 0.0)
        }
    }

    @Test func concurrentIsolatedReverbAUAudioUnitInstances() async throws {
        StereoWidthAudioUnit.ensureRegistered()

        func renderReverbInstance(withImpulse: Bool, preset: ReverbParameters) async throws -> Float {
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
            let frames: AVAudioFrameCount = 512
            try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: frames)

            let unit = try await AVAudioUnit.instantiate(
                with: StereoWidthAudioUnit.componentDescription,
                options: .loadInProcess
            )
            let au = try #require(unit.auAudioUnit as? StereoWidthAudioUnit)
            var fullWet = preset
            fullWet.mix = 1.0
            au.updateStereoWidth(sliderValue: 0.0, bypassed: true)
            au.updatePreampGain(1.0)
            au.updateMasterVolume(1.0)
            au.updateReverb(parameters: fullWet, enabled: true)

            engine.attach(player)
            engine.attach(unit)
            engine.connect(player, to: unit, format: fmt)
            engine.connect(unit, to: engine.outputNode, format: fmt)
            try engine.start()

            let src = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
            src.frameLength = frames
            if withImpulse {
                src.floatChannelData![0][0] = 0.85
                src.floatChannelData![1][0] = 0.45
            }
            let silence = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
            silence.frameLength = frames
            player.scheduleBuffer(src, at: nil, options: [], completionHandler: nil)
            player.scheduleBuffer(silence, at: nil, options: .loops, completionHandler: nil)
            player.play()

            let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
            var peak: Float = 0
            // Render 12 blocks (6144 frames = 128 ms @ 48 kHz) so Max Separation's 60 ms pre-delay + tail arrive.
            for block in 0..<12 {
                #expect(try engine.renderOffline(frames, to: out) == .success)
                if block >= 1 {
                    for i in 0..<Int(frames) {
                        peak = max(peak, abs(out.floatChannelData![0][i]), abs(out.floatChannelData![1][i]))
                    }
                }
            }
            return peak
        }

        async let activePeak = renderReverbInstance(withImpulse: true, preset: .maxSeparation)
        async let silentPeak = renderReverbInstance(withImpulse: false, preset: .dailyDepth)

        let (peakA, peakB) = try await (activePeak, silentPeak)
        #expect(peakA > 0.01)
        #expect(peakB == 0.0)
    }

    @Test func reverbPresetsAndLocalStorageDefaults() {
        // Exact Poweramp preset values
        #expect(ReverbParameters.dailyDepth == ReverbParameters(
            damp: 0.41, filter: 0.70, fade: 0.50, preDelay: 0.12, preDelayMix: 0.43, size: 0.24, mix: 0.45
        ))
        #expect(ReverbParameters.maxSeparation == ReverbParameters(
            damp: 0.80, filter: 0.60, fade: 0.32, preDelay: 0.50, preDelayMix: 0.55, size: 0.90, mix: 0.23
        ))

        let suiteName = "PowerampMacTests.ReverbPresetStore.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = ReverbPresetStore(defaults: defaults)
        let fresh = store.loadState()
        #expect(fresh.enabled == false) // Default bypassed (OFF) on fresh launch
        #expect(fresh.parameters == .dailyDepth)
        #expect(fresh.customPresets.isEmpty)

        let custom = ReverbPreset(
            id: "custom.studio",
            name: "Studio Plate",
            parameters: ReverbParameters(damp: 0.3, filter: 0.8, fade: 0.6, preDelay: 0.2, preDelayMix: 0.4, size: 0.5, mix: 0.35),
            isBuiltIn: false
        )
        store.saveEnabled(true)
        store.saveParameters(custom.parameters)
        store.saveSelectedPresetID(custom.id)
        store.saveCustomPresets([custom])

        let reloaded = store.loadState()
        #expect(reloaded.enabled == true)
        #expect(reloaded.parameters == custom.parameters)
        #expect(reloaded.selectedPresetID == custom.id)
        #expect(reloaded.customPresets == [custom])

        store.clearCustomPresets()
        #expect(store.loadState().customPresets.isEmpty)
    }

    @MainActor
    @Test func stereoBalanceAndMonoDSPKernelAndAudioUnit() async throws {
        // 1. Balance gain law invariants
        let centerBal = StereoWidthDSPKernel.balanceGains(for: 0.0)
        #expect(centerBal.left == 1.0 && centerBal.right == 1.0)
        let hardLeft = StereoWidthDSPKernel.balanceGains(for: -1.0)
        #expect(hardLeft.left == 1.0 && hardLeft.right == 0.0)
        let hardRight = StereoWidthDSPKernel.balanceGains(for: 1.0)
        #expect(hardRight.left == 0.0 && hardRight.right == 1.0)
        let midLeft = StereoWidthDSPKernel.balanceGains(for: -0.5)
        #expect(abs(midLeft.left - 1.0) < 1e-6 && abs(midLeft.right - 0.5) < 1e-6)

        // 2. Kernel Mono fold collapses L/R cleanly & Balance pans L/R accurately
        let count = 512
        var left = [Float](repeating: 0.8, count: count)
        var right = [Float](repeating: -0.2, count: count)

        let kernel = StereoWidthDSPKernel()
        kernel.configure(sampleRate: 48_000)
        kernel.snapToTargets(preamp: 1.0, mid: 1.0, side: 1.0, masterVolume: 1.0, balance: 0.0, monoEnabled: true)

        var monoResult = (correlation: Float(0), activeSignal: false, limiterMinGain: Float(1))
        for _ in 0..<12 {
            left = [Float](repeating: 0.8, count: count)
            right = [Float](repeating: -0.2, count: count)
            monoResult = left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                    return withUnsafeMutablePointer(to: &pair) { tuplePtr in
                        tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                            kernel.processInPlace(
                                channels: ptrs,
                                channelCount: 2,
                                frameCount: count,
                                targetPreampGain: 1.0,
                                targetMidGain: 1.0,
                                targetSideGain: 1.0,
                                targetMasterVolume: 1.0,
                                targetBalance: 0.0,
                                targetMonoEnabled: true
                            )
                        }
                    }
                }
            }
        }
        #expect(monoResult.activeSignal)
        #expect(monoResult.correlation > 0.99)
        #expect(abs(left[count - 1] - 0.3) < 1e-5)
        #expect(abs(right[count - 1] - 0.3) < 1e-5)

        // Hard-left Balance (-1.0) with Mono off preserves L=0.6, attenuates R=0.0
        left = [Float](repeating: 0.6, count: count)
        right = [Float](repeating: 0.6, count: count)
        kernel.snapToTargets(preamp: 1.0, mid: 1.0, side: 1.0, masterVolume: 1.0, balance: -1.0, monoEnabled: false)
        _ = left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                return withUnsafeMutablePointer(to: &pair) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                        kernel.processInPlace(
                            channels: ptrs,
                            channelCount: 2,
                            frameCount: count,
                            targetPreampGain: 1.0,
                            targetMidGain: 1.0,
                            targetSideGain: 1.0,
                            targetMasterVolume: 1.0,
                            targetBalance: -1.0,
                            targetMonoEnabled: false
                        )
                    }
                }
            }
        }
        #expect(abs(left[count - 1] - 0.6) < 1e-5)
        #expect(abs(right[count - 1]) < 1e-5)

        // 3. End-to-end StereoWidthAudioUnit offline graph test with Mono + Balance
        StereoWidthAudioUnit.ensureRegistered()
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let frames: AVAudioFrameCount = 512
        try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: frames)

        let unit = try await AVAudioUnit.instantiate(
            with: StereoWidthAudioUnit.componentDescription,
            options: .loadInProcess
        )
        let au = try #require(unit.auAudioUnit as? StereoWidthAudioUnit)
        au.updateStereoWidth(sliderValue: 0.0, bypassed: false)
        au.updatePreampGain(1.0)
        au.updateMasterVolume(1.0)
        au.updateMonoEnabled(true)
        au.updateBalance(0.5) // Left = 0.5x, Right = 1.0x

        engine.attach(player)
        engine.attach(unit)
        engine.connect(player, to: unit, format: fmt)
        engine.connect(unit, to: engine.outputNode, format: fmt)
        try engine.start()

        let src = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
        src.frameLength = frames
        for i in 0..<Int(frames) {
            src.floatChannelData![0][i] = 0.8
            src.floatChannelData![1][i] = 0.0
        }
        player.scheduleBuffer(src, at: nil, options: .loops, completionHandler: nil)
        player.play()

        let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames)!
        #expect(try engine.renderOffline(frames, to: out) == .success)
        // Mono sum = 0.4; Balance +0.5 => L = 0.2, R = 0.4
        let outL = out.floatChannelData![0][Int(frames) - 1]
        let outR = out.floatChannelData![1][Int(frames) - 1]
        #expect(abs(outL - 0.2) < 1e-3)
        #expect(abs(outR - 0.4) < 1e-3)
    }

    @Test func numericInputParsingFormattingAndClamping() {
        // Formatting up to 3 decimals, trimming redundant trailing zeros, avoiding -0
        #expect(PowerampNumericInputParser.formatEditable(49.162) == "49.162")
        #expect(PowerampNumericInputParser.formatEditable(30.0) == "30")
        #expect(PowerampNumericInputParser.formatEditable(0.50) == "0.5")
        #expect(PowerampNumericInputParser.formatEditable(-0.45) == "-0.45")
        #expect(PowerampNumericInputParser.formatEditable(0.4126) == "0.413")
        #expect(PowerampNumericInputParser.formatEditable(-0.0001) == "0")

        // Valid 3-decimal floats and negatives
        #expect(abs((PowerampNumericInputParser.parse("49.162", clampingTo: 0...100) ?? -1) - 49.162) < 1e-9)
        #expect(abs((PowerampNumericInputParser.parse("  -0.45  ", clampingTo: -1...1) ?? 0) - (-0.45)) < 1e-9)
        #expect(abs((PowerampNumericInputParser.parse("−0.45", clampingTo: -1...1) ?? 0) - (-0.45)) < 1e-9)

        // Unit suffix stripping (%, dB, ms, Hz)
        #expect(abs((PowerampNumericInputParser.parse("49.162%", clampingTo: 0...100) ?? -1) - 49.162) < 1e-9)
        #expect(abs((PowerampNumericInputParser.parse("49.162 %", clampingTo: 0...100) ?? -1) - 49.162) < 1e-9)
        #expect(abs((PowerampNumericInputParser.parse("-3.5 dB", clampingTo: -12...12) ?? 0) - (-3.5)) < 1e-9)
        #expect(abs((PowerampNumericInputParser.parse("+6db", clampingTo: -12...12) ?? 0) - 6.0) < 1e-9)
        #expect(abs((PowerampNumericInputParser.parse("24.5 ms", clampingTo: 0...120) ?? 0) - 24.5) < 1e-9)
        #expect(abs((PowerampNumericInputParser.parse("1200 Hz", clampingTo: 20...20000) ?? 0) - 1200.0) < 1e-9)

        // Out-of-range clamping
        #expect(PowerampNumericInputParser.parse("150%", clampingTo: 0...100) == 100.0)
        #expect(PowerampNumericInputParser.parse("-12%", clampingTo: 0...100) == 0.0)
        #expect(PowerampNumericInputParser.parse("-2.5", clampingTo: -1...1) == -1.0)
        #expect(PowerampNumericInputParser.parse("1.8", clampingTo: 0...1) == 1.0)

        // Invalid / garbage strings rejected cleanly
        #expect(PowerampNumericInputParser.parse("", clampingTo: 0...100) == nil)
        #expect(PowerampNumericInputParser.parse("   ", clampingTo: 0...100) == nil)
        #expect(PowerampNumericInputParser.parse("abc", clampingTo: 0...100) == nil)
        #expect(PowerampNumericInputParser.parse("%", clampingTo: 0...100) == nil)
        #expect(PowerampNumericInputParser.parse("dB", clampingTo: -12...12) == nil)
        #expect(PowerampNumericInputParser.parse("49.1.2", clampingTo: 0...100) == nil)
        #expect(PowerampNumericInputParser.parse("NaN", clampingTo: 0...100) == nil)
        #expect(PowerampNumericInputParser.parse("inf", clampingTo: 0...100) == nil)
        #expect(PowerampNumericInputParser.parse("-inf", clampingTo: 0...100) == nil)
        #expect(PowerampNumericInputParser.parse("0x10", clampingTo: 0...100) == nil)
    }

    @MainActor
    @Test func numericInputConfigPreservesThreeDecimalPrecision() {
        var committed: Double = 0.0
        let config = PowerampNumericInputConfig.percent(title: "Stereo Expand", showsVolumeJumpWarning: true)
        let spec = config.makeSpec(
            fallbackTitle: "Stereo Expand",
            currentInternalValue: 0.49162,
            internalRange: 0.0...1.0,
            onCommitInternal: { committed = $0 }
        )
        #expect(spec.initialText == "49.162")
        #expect(spec.showsVolumeJumpWarning)

        let parsed = PowerampNumericInputParser.parse("49.162%", clampingTo: spec.displayRange)
        #expect(parsed != nil)
        if let parsed {
            spec.onCommit(parsed)
        }
        #expect(abs(committed - 0.49162) < 1e-6)
    }

    @Test func stereoExpandNormalizedMappingAndSmoothJumpRamp() {
        // 0% => exact unity (Mid 1.00x, Side 1.00x, S/M 0.0 dB)
        let s0 = StereoWidthGainLaw.sliderValue(forExpandNormalized: 0.0)
        #expect(s0 == 0.0)
        let g0 = StereoWidthGainLaw.gains(forSlider: s0)
        #expect(g0.midGain == 1.0)
        #expect(g0.sideGain == 1.0)
        #expect(StereoWidthGainLaw.sideMidDeltaDB(forSlider: s0) == 0.0)

        // 30% => c = -0.27 => S/M delta ≈ +3.8 dB
        let s30 = StereoWidthGainLaw.sliderValue(forExpandNormalized: 0.30)
        #expect(abs(s30 - (-0.27)) < 1e-9)
        let delta30 = StereoWidthGainLaw.sideMidDeltaDB(forSlider: s30)
        #expect(abs(delta30 - 3.8) < 0.05)

        // Monotonic scaling from 0% through 100%
        var prevDelta = -Double.infinity
        for step in stride(from: 0.0, through: 1.0, by: 0.1) {
            let s = StereoWidthGainLaw.sliderValue(forExpandNormalized: step)
            let delta = StereoWidthGainLaw.sideMidDeltaDB(forSlider: s)
            #expect(delta >= prevDelta)
            prevDelta = delta
        }

        // Sudden typed jump (0% -> 100%) glides smoothly across ramp frames with zero step discontinuity
        let count = 512
        var left = [Float](repeating: 0.4, count: count)
        var right = [Float](repeating: 0.0, count: count)
        let kernel = StereoWidthDSPKernel()
        kernel.configure(sampleRate: 48_000)
        kernel.snapToTargets(preamp: 1.0, mid: 1.0, side: 1.0, masterVolume: 1.0)

        let target100 = StereoWidthGainLaw.gains(forSlider: StereoWidthGainLaw.sliderValue(forExpandNormalized: 1.0))
        _ = left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                kernel.processStereoInPlace(
                    left: lBuf.baseAddress!,
                    right: rBuf.baseAddress!,
                    frameCount: count,
                    targetMidGain: target100.midGain,
                    targetSideGain: target100.sideGain
                )
            }
        }
        // Sample 0 must start right at unity (L=0.4, R=0.0), NOT jump instantaneously to 100% output
        #expect(abs(left[0] - 0.4) < 1e-4)
        #expect(abs(right[0]) < 1e-4)
        // Final sample after 4 ms (~192 frames) reaches target ultra-wide value (M=0.2*0.111, S=0.2*1.410 -> R < -0.25)
        #expect(right[count - 1] < -0.25)
        // Live S/M telemetry reflects positive Side energy after widening
        #expect(kernel.liveSideMidDB > 10.0)
    }

    @MainActor
    @Test func audioEnginePlayerSequentialSwitchSkipsReconnectAndRewiresSafely() async throws {
        final class BundleAnchor {}
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacPlayerSwitch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let wav48AURL = tempRoot.appendingPathComponent("48a.wav")
        let wav48BURL = tempRoot.appendingPathComponent("48b.wav")
        let wav44URL = tempRoot.appendingPathComponent("44.wav")
        try createTestWAVFile(at: wav48AURL, sampleRate: 48_000, durationSeconds: 0.25)
        try createTestWAVFile(at: wav48BURL, sampleRate: 48_000, durationSeconds: 0.25)
        try createTestWAVFile(at: wav44URL, sampleRate: 44_100, durationSeconds: 0.25)
        let opusURL = try #require(Bundle(for: BundleAnchor.self).url(forResource: "sample", withExtension: "opus"))

        func makeTrack(_ url: URL, codec: String, sampleRate: Int, number: Int) -> TrackItem {
            TrackItem(
                filePath: url.path,
                folderRootPath: url.deletingLastPathComponent().path,
                relativeFolderPath: "",
                folderName: "tmp",
                fileName: url.lastPathComponent,
                title: url.deletingPathExtension().lastPathComponent,
                artist: "Test",
                album: "Test",
                albumArtist: "Test",
                trackNumber: number,
                discNumber: 1,
                year: 2026,
                duration: 0.25,
                codec: codec,
                sampleRateHz: sampleRate,
                bitDepth: codec == "WAV" ? 16 : 0,
                bitrateKbps: 0,
                channelCount: 2,
                fileSizeBytes: 1024,
                modificationDate: .now
            )
        }

        let track48A = makeTrack(wav48AURL, codec: "WAV", sampleRate: 48_000, number: 1)
        let track48B = makeTrack(wav48BURL, codec: "WAV", sampleRate: 48_000, number: 2)
        let track44 = makeTrack(wav44URL, codec: "WAV", sampleRate: 44_100, number: 3)
        let trackOpus = makeTrack(opusURL, codec: "OPUS", sampleRate: 48_000, number: 4)

        let player = AudioEnginePlayer()
        player.volume = 0.0
        var errors: [String] = []
        player.onError = { errors.append($0) }
        defer { player.stop() }

        // Initial load (also exercises direct player -> outputNode before async AU install finishes).
        player.loadAndPlay(track: track48A, nextTrack: track48B, startPaused: false)
        #expect(player.isDirectOutputChainActive)

        // Allow async StereoWidthAudioUnit installation and rewiring to settle.
        try await Task.sleep(for: .milliseconds(100))
        #expect(player.isDirectOutputChainActive)

        // Sequential same-format (48 -> 48), format-changing (44.1 <-> 48), and WAV <-> Opus switches.
        let sequence = [track48B, track48A, track44, track48B, track44, trackOpus, track44, trackOpus, track48A]
        for (idx, track) in sequence.enumerated() {
            let next = idx + 1 < sequence.count ? sequence[idx + 1] : nil
            player.loadAndPlay(track: track, nextTrack: next, startPaused: false)
            #expect(player.isDirectOutputChainActive)
        }

        #expect(errors.isEmpty)
    }

    // MARK: - Fade, Crossfade & Gapless Tests

    @Test func fadeCrossfadeSettingsPersistenceClampingAndAlbumGuard() {
        let suiteName = "PowerampMac.FadeTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. Persistence round-trip
        var custom = FadeCrossfadeSettings(
            autoAdvanceMode: .crossfade,
            manualChangeMode: .crossfade,
            keepSameAlbumGapless: false,
            playPauseStopFadeEnabled: false,
            playPauseStopFadeMs: 425,
            seekFadeEnabled: true,
            seekFadeMs: 180,
            crossfadeCurve: .linear,
            autoCrossfadeMs: 7500,
            autoFadeMs: 2200,
            manualDurationMs: 900
        )
        custom.save(to: defaults)
        let loaded = FadeCrossfadeSettings.load(from: defaults)
        #expect(loaded == custom)

        // 2. Duration clamping (out-of-range + non-finite)
        custom.autoCrossfadeMs = 99_999
        custom.autoFadeMs = -50
        custom.manualDurationMs = .nan
        custom.playPauseStopFadeMs = .infinity
        custom.seekFadeMs = 5
        let clamped = custom.sanitized()
        #expect(clamped.autoCrossfadeMs == FadeCrossfadeSettings.autoCrossfadeMsRange.upperBound)
        #expect(clamped.autoFadeMs == FadeCrossfadeSettings.autoFadeMsRange.lowerBound)
        #expect(clamped.manualDurationMs == 500)
        #expect(clamped.playPauseStopFadeMs == 200)
        #expect(clamped.seekFadeMs == FadeCrossfadeSettings.seekFadeMsRange.lowerBound)

        // 3. Short-track 40% guard
        let guarded = FadeCrossfadeSettings.clampedCrossfadeDurationMs(
            requestedMs: 5000,
            outgoingDurationSeconds: 180,
            incomingDurationSeconds: 8.0 // 40% = 3200 ms
        )
        #expect(abs(guarded - 3200.0) < 0.01)

        let skitGuarded = FadeCrossfadeSettings.clampedCrossfadeDurationMs(
            requestedMs: 5000,
            outgoingDurationSeconds: 2.0, // 40% = 800 ms
            incomingDurationSeconds: 200
        )
        #expect(abs(skitGuarded - 800.0) < 0.01)

        let unknownGuarded = FadeCrossfadeSettings.clampedCrossfadeDurationMs(
            requestedMs: 5000,
            outgoingDurationSeconds: 0,
            incomingDurationSeconds: 0
        )
        #expect(unknownGuarded == 0)

        // 4. keepSameAlbumGapless override logic
        func makeAlbumTrack(_ name: String, album: String, albumArtist: String, artist: String) -> TrackItem {
            TrackItem(
                filePath: "/music/\(name).flac",
                folderRootPath: "/music",
                relativeFolderPath: "",
                folderName: "music",
                fileName: "\(name).flac",
                title: name,
                artist: artist,
                album: album,
                albumArtist: albumArtist,
                trackNumber: 1,
                discNumber: 1,
                year: 2026,
                duration: 200,
                codec: "FLAC",
                sampleRateHz: 48_000,
                bitDepth: 24,
                bitrateKbps: 0,
                channelCount: 2,
                fileSizeBytes: 1024,
                modificationDate: .now
            )
        }

        let albA1 = makeAlbumTrack("T1", album: "Dark Side", albumArtist: "Pink Floyd", artist: "Pink Floyd")
        let albA2 = makeAlbumTrack("T2", album: "dark side", albumArtist: "Pink Floyd", artist: "Pink Floyd")
        let albB = makeAlbumTrack("T3", album: "Wish You Were Here", albumArtist: "Pink Floyd", artist: "Pink Floyd")
        let albSameTitleDiffArtist = makeAlbumTrack("T4", album: "Dark Side", albumArtist: "Other Artist", artist: "Other Artist")

        var s = FadeCrossfadeSettings.default
        s.autoAdvanceMode = .crossfade
        s.keepSameAlbumGapless = true
        #expect(s.effectiveAutoAdvanceMode(from: albA1, to: albA2) == .gapless)
        #expect(s.effectiveAutoAdvanceMode(from: albA1, to: albB) == .crossfade)
        #expect(s.effectiveAutoAdvanceMode(from: albA1, to: albSameTitleDiffArtist) == .crossfade)

        s.autoAdvanceMode = .fade
        #expect(s.effectiveAutoAdvanceMode(from: albA1, to: albA2) == .gapless)
        s.keepSameAlbumGapless = false
        #expect(s.effectiveAutoAdvanceMode(from: albA1, to: albA2) == .fade)
    }

    @Test func crossfadeCurveMathEqualPowerAndLinear() {
        let eq0 = CrossfadeCurve.equalPower.gains(at: 0.0)
        let eq1 = CrossfadeCurve.equalPower.gains(at: 1.0)
        #expect(abs(eq0.outgoing - 1.0) < 1e-6)
        #expect(abs(eq0.incoming - 0.0) < 1e-6)
        #expect(abs(eq1.outgoing - 0.0) < 1e-6)
        #expect(abs(eq1.incoming - 1.0) < 1e-6)

        let lin0 = CrossfadeCurve.linear.gains(at: 0.0)
        let linMid = CrossfadeCurve.linear.gains(at: 0.5)
        let lin1 = CrossfadeCurve.linear.gains(at: 1.0)
        #expect(abs(lin0.outgoing - 1.0) < 1e-6)
        #expect(abs(lin0.incoming - 0.0) < 1e-6)
        #expect(abs(linMid.outgoing - 0.5) < 1e-6)
        #expect(abs(linMid.incoming - 0.5) < 1e-6)
        #expect(abs(lin1.outgoing - 0.0) < 1e-6)
        #expect(abs(lin1.incoming - 1.0) < 1e-6)

        for i in 0...100 {
            let t = Double(i) / 100.0
            let eq = CrossfadeCurve.equalPower.gains(at: t)
            let power = eq.outgoing * eq.outgoing + eq.incoming * eq.incoming
            #expect(abs(power - 1.0) < 1e-5)

            let lin = CrossfadeCurve.linear.gains(at: t)
            #expect(abs((lin.outgoing + lin.incoming) - 1.0) < 1e-5)
        }
    }

    @Test func crossfadeOverlapRenderDecaysAAndRampsBWithZeroNaN() {
        let kernel = StereoWidthDSPKernel()
        kernel.configure(sampleRate: 48_000)

        let overlapFrames = 512
        let tailFrames = 128
        let totalFrames = overlapFrames + tailFrames

        // Outgoing Track A = constant +1.0 (with preamp 0.5 => effective tail level 0.5 -> 0.0)
        // Incoming Track B = constant -1.0 (with preamp 0.8 => effective head level 0.0 -> -0.8)
        let outA = [Float](repeating: 1.0, count: overlapFrames)
        let loaded = kernel.crossfadeOverlap.loadRawStereoAndArm(
            left: outA,
            right: outA,
            outgoingPreampGain: 0.5,
            curve: .equalPower
        )
        #expect(loaded == overlapFrames)
        #expect(kernel.crossfadeOverlap.isActive)

        var left = [Float](repeating: -1.0, count: totalFrames)
        var right = [Float](repeating: -1.0, count: totalFrames)

        // Snap preamp to incoming gain so we inspect exact crossfade curve endpoints without preamp ramp.
        kernel.snapToTargets(preamp: 0.8, mid: 1.0, side: 1.0, masterVolume: 1.0)
        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                withUnsafeMutablePointer(to: &pair) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                        _ = kernel.processInPlace(
                            channels: ptrs,
                            channelCount: 2,
                            frameCount: totalFrames,
                            targetPreampGain: 0.8,
                            targetMidGain: 1.0,
                            targetSideGain: 1.0,
                            targetMasterVolume: 1.0
                        )
                    }
                }
            }
        }

        #expect(!kernel.crossfadeOverlap.isActive)
        #expect(left.allSatisfy { $0.isFinite })
        #expect(right.allSatisfy { $0.isFinite })

        // At start (t=0): Track A dominates (+0.5), Track B is 0.0.
        #expect(abs(left[0] - 0.5) < 1e-4)
        #expect(abs(right[0] - 0.5) < 1e-4)

        // At midpoint: monotonic transition from +0.5 down toward -0.8.
        let mid = overlapFrames / 2
        #expect(left[mid] < left[0])
        #expect(left[mid] > left[overlapFrames - 1])

        // At end of overlap (t=1): Track B dominates (-0.8), Track A is 0.0.
        #expect(abs(left[overlapFrames - 1] - (-0.8)) < 1e-3)
        // Beyond overlap: Track B runs cleanly at -0.8 with no overlap contribution.
        #expect(abs(left[overlapFrames + 10] - (-0.8)) < 1e-4)

        // Also verify post-Reverb fade envelope ramps smoothly down to 0.0 and back up to 1.0.
        let dspState = StereoWidthDSPState()
        dspState.scheduleFade(to: 0.0, durationFrames: 256, from: 1.0)
        kernel.syncFadeCommand(from: dspState)

        var fadeL = [Float](repeating: 1.0, count: 256)
        var fadeR = [Float](repeating: 1.0, count: 256)
        kernel.snapToTargets(preamp: 1.0, mid: 1.0, side: 1.0, masterVolume: 1.0)
        fadeL.withUnsafeMutableBufferPointer { lBuf in
            fadeR.withUnsafeMutableBufferPointer { rBuf in
                var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                withUnsafeMutablePointer(to: &pair) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                        _ = kernel.processInPlace(
                            channels: ptrs,
                            channelCount: 2,
                            frameCount: 256,
                            targetPreampGain: 1.0,
                            targetMidGain: 1.0,
                            targetSideGain: 1.0,
                            targetMasterVolume: 1.0
                        )
                    }
                }
            }
        }
        #expect(fadeL.allSatisfy { $0.isFinite })
        #expect(fadeL[0] > 0.99)
        #expect(abs(fadeL[255]) < 1e-4)
        #expect(fadeL[128] > 0.3 && fadeL[128] < 0.7)
    }

    @MainActor
    @Test func rapidTransitionsCancellationAndDirectChainSafety() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacFadeSpam-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let urlA = tempRoot.appendingPathComponent("a.wav")
        let urlB = tempRoot.appendingPathComponent("b.wav")
        try createTestWAVFile(at: urlA, sampleRate: 48_000, durationSeconds: 2.0)
        try createTestWAVFile(at: urlB, sampleRate: 48_000, durationSeconds: 2.0)

        func makeTrack(_ url: URL, title: String) -> TrackItem {
            TrackItem(
                filePath: url.path,
                folderRootPath: url.deletingLastPathComponent().path,
                relativeFolderPath: "",
                folderName: "tmp",
                fileName: url.lastPathComponent,
                title: title,
                artist: "Test",
                album: title,
                albumArtist: "Test",
                trackNumber: 1,
                discNumber: 1,
                year: 2026,
                duration: 2.0,
                codec: "WAV",
                sampleRateHz: 48_000,
                bitDepth: 16,
                bitrateKbps: 0,
                channelCount: 2,
                fileSizeBytes: 1024,
                modificationDate: .now
            )
        }

        let trackA = makeTrack(urlA, title: "Track A")
        let trackB = makeTrack(urlB, title: "Track B")

        let player = AudioEnginePlayer()
        player.volume = 0.0
        var errors: [String] = []
        player.onError = { errors.append($0) }
        defer { player.stop() }

        player.fadeCrossfadeSettings = FadeCrossfadeSettings(
            autoAdvanceMode: .crossfade,
            manualChangeMode: .fade,
            keepSameAlbumGapless: true,
            playPauseStopFadeEnabled: true,
            playPauseStopFadeMs: 120,
            seekFadeEnabled: true,
            seekFadeMs: 80,
            crossfadeCurve: .equalPower,
            autoCrossfadeMs: 600,
            autoFadeMs: 400,
            manualDurationMs: 120
        )

        player.loadAndPlay(track: trackA, nextTrack: trackB, startPaused: false)
        try await Task.sleep(for: .milliseconds(120))
        #expect(player.isDirectOutputChainActive)

        // Spam rapid transitions, seeks, and play/pause toggles during active fades.
        for i in 0..<6 {
            let target = (i % 2 == 0) ? trackB : trackA
            let next = (i % 2 == 0) ? trackA : trackB
            player.transitionToTrack(track: target, nextTrack: next, startPaused: false, isManual: true)
            player.seek(to: 0.4)
            player.pause()
            player.play()
            #expect(player.isDirectOutputChainActive)
        }

        // Wait past pending fade windows so any stale callback would have fired if unguarded.
        try await Task.sleep(for: .milliseconds(250))
        #expect(player.isDirectOutputChainActive)
        #expect(player.isPlaying)
        #expect(errors.isEmpty)
    }

    @MainActor
    @Test func mismatchedRateCrossfadeFallsBackCleanlyWithoutError() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacRateFallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let url44 = tempRoot.appendingPathComponent("44k.wav")
        let url48 = tempRoot.appendingPathComponent("48k.wav")
        try createTestWAVFile(at: url44, sampleRate: 44_100, durationSeconds: 2.0)
        try createTestWAVFile(at: url48, sampleRate: 48_000, durationSeconds: 2.0)

        func makeTrack(_ url: URL, sr: Int, title: String) -> TrackItem {
            TrackItem(
                filePath: url.path,
                folderRootPath: url.deletingLastPathComponent().path,
                relativeFolderPath: "",
                folderName: "tmp",
                fileName: url.lastPathComponent,
                title: title,
                artist: "Test",
                album: title,
                albumArtist: "Test",
                trackNumber: 1,
                discNumber: 1,
                year: 2026,
                duration: 2.0,
                codec: "WAV",
                sampleRateHz: sr,
                bitDepth: 16,
                bitrateKbps: 0,
                channelCount: 2,
                fileSizeBytes: 1024,
                modificationDate: .now
            )
        }

        let track44 = makeTrack(url44, sr: 44_100, title: "Track 44.1")
        let track48 = makeTrack(url48, sr: 48_000, title: "Track 48")

        let player = AudioEnginePlayer()
        player.volume = 0.0
        var errors: [String] = []
        player.onError = { errors.append($0) }
        defer { player.stop() }

        player.fadeCrossfadeSettings = FadeCrossfadeSettings(
            autoAdvanceMode: .crossfade,
            manualChangeMode: .crossfade,
            keepSameAlbumGapless: false,
            playPauseStopFadeEnabled: true,
            playPauseStopFadeMs: 80,
            seekFadeEnabled: true,
            seekFadeMs: 50,
            crossfadeCurve: .equalPower,
            autoCrossfadeMs: 600,
            autoFadeMs: 400,
            manualDurationMs: 120
        )

        player.loadAndPlay(track: track44, nextTrack: track48, startPaused: false)
        try await Task.sleep(for: .milliseconds(120))
        #expect(player.isDirectOutputChainActive)

        // Request crossfade between 44.1 kHz and 48 kHz -> must fall back cleanly to fade-out -> native rate switch -> fade-in.
        player.transitionToTrack(track: track48, nextTrack: nil, startPaused: false, isManual: true)
        #expect(player.lastTransitionUsedFormatFallback)
        #expect(!player.lastTransitionWasCrossfade)
        #expect(!player.isCrossfadeOverlapActive)
        #expect(player.isDirectOutputChainActive)

        // Wait for fade-out -> reconnectDirectChain(48kHz) -> fade-in to finish.
        try await Task.sleep(for: .milliseconds(350))
        #expect(player.isDirectOutputChainActive)
        #expect(errors.isEmpty)
        #expect(player.isPlaying)
    }

    // MARK: - Helpers

    private func createTestWAVFile(at url: URL, sampleRate: Double, durationSeconds: Double) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frameCount = AVAudioFrameCount(sampleRate * durationSeconds)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
            return
        }
        buffer.frameLength = frameCount
        if let ch0 = buffer.floatChannelData?[0], let ch1 = buffer.floatChannelData?[1] {
            for i in 0..<Int(frameCount) {
                let sample = sin(2.0 * .pi * 440.0 * Double(i) / sampleRate) * 0.4
                ch0[i] = Float(sample)
                ch1[i] = Float(sample)
            }
        }
        try file.write(from: buffer)
    }

    private func makeTestJPEGData() -> Data {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(srgbRed: 0.2, green: 0.6, blue: 0.9, alpha: 1.0).setFill()
        NSRect(origin: .zero, size: size).fill()
        image.unlockFocus()
        let tiff = image.tiffRepresentation!
        let rep = NSBitmapImageRep(data: tiff)!
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])!
    }

    private func makeSyntheticFLACHeaderData(
        sampleRate: Int,
        channels: Int,
        bitDepth: Int,
        totalSamples: UInt64,
        comments: [String],
        pictureJPEG: Data
    ) -> Data {
        var out = Data("fLaC".utf8)

        // Block 0: STREAMINFO (34 bytes)
        var streamInfo = Data(repeating: 0, count: 34)
        let sr = UInt64(sampleRate)
        let chMinus1 = UInt64(channels - 1)
        let bpsMinus1 = UInt64(bitDepth - 1)
        streamInfo[10] = UInt8((sr >> 12) & 0xFF)
        streamInfo[11] = UInt8((sr >> 4) & 0xFF)
        streamInfo[12] = UInt8(((sr & 0x0F) << 4) | ((chMinus1 & 0x07) << 1) | ((bpsMinus1 >> 4) & 0x01))
        streamInfo[13] = UInt8(((bpsMinus1 & 0x0F) << 4) | ((totalSamples >> 32) & 0x0F))
        streamInfo[14] = UInt8((totalSamples >> 24) & 0xFF)
        streamInfo[15] = UInt8((totalSamples >> 16) & 0xFF)
        streamInfo[16] = UInt8((totalSamples >> 8) & 0xFF)
        streamInfo[17] = UInt8(totalSamples & 0xFF)
        appendFLACBlock(&out, type: 0, isLast: false, payload: streamInfo)

        // Block 4: VORBIS_COMMENT
        var vc = Data()
        appendUInt32LE(&vc, 0) // vendor length 0
        appendUInt32LE(&vc, UInt32(comments.count))
        for c in comments {
            let bytes = Data(c.utf8)
            appendUInt32LE(&vc, UInt32(bytes.count))
            vc.append(bytes)
        }
        appendFLACBlock(&out, type: 4, isLast: false, payload: vc)

        // Block 6: PICTURE (last block)
        var pic = Data()
        appendUInt32BE(&pic, 3) // Front cover
        let mime = Data("image/jpeg".utf8)
        appendUInt32BE(&pic, UInt32(mime.count))
        pic.append(mime)
        appendUInt32BE(&pic, 0) // description
        appendUInt32BE(&pic, 16) // width
        appendUInt32BE(&pic, 16) // height
        appendUInt32BE(&pic, 24) // depth
        appendUInt32BE(&pic, 0) // indexed
        appendUInt32BE(&pic, UInt32(pictureJPEG.count))
        pic.append(pictureJPEG)
        appendFLACBlock(&out, type: 6, isLast: true, payload: pic)

        return out
    }

    private func appendFLACBlock(_ data: inout Data, type: UInt8, isLast: Bool, payload: Data) {
        let headerByte = (isLast ? 0x80 : 0x00) | (type & 0x7F)
        let len = payload.count
        data.append(headerByte)
        data.append(UInt8((len >> 16) & 0xFF))
        data.append(UInt8((len >> 8) & 0xFF))
        data.append(UInt8(len & 0xFF))
        data.append(payload)
    }

    private func makeSyntheticMultiPageOpusData(
        comments: [String],
        pictureJPEG: Data,
        maxPagePayloadBytes: Int? = nil,
        paddingCommentLength: Int = 0,
        outputGainQ78: Int16 = 0
    ) -> Data {
        var pic = Data()
        appendUInt32BE(&pic, 3)
        let mime = Data("image/jpeg".utf8)
        appendUInt32BE(&pic, UInt32(mime.count))
        pic.append(mime)
        appendUInt32BE(&pic, 0)
        appendUInt32BE(&pic, 16)
        appendUInt32BE(&pic, 16)
        appendUInt32BE(&pic, 24)
        appendUInt32BE(&pic, 0)
        appendUInt32BE(&pic, UInt32(pictureJPEG.count))
        pic.append(pictureJPEG)

        var allComments = comments
        if paddingCommentLength > 0 {
            allComments.append("DESCRIPTION=" + String(repeating: "A", count: paddingCommentLength))
        }
        allComments.append("METADATA_BLOCK_PICTURE=\(pic.base64EncodedString())")

        var tagsPacket = Data("OpusTags".utf8)
        appendUInt32LE(&tagsPacket, 0)
        appendUInt32LE(&tagsPacket, UInt32(allComments.count))
        for c in allComments {
            let bytes = Data(c.utf8)
            appendUInt32LE(&tagsPacket, UInt32(bytes.count))
            tagsPacket.append(bytes)
        }

        // Packet 0: OpusHead (19 bytes)
        var headPacket = Data("OpusHead".utf8)
        let gainLow = UInt8(truncatingIfNeeded: outputGainQ78 & 0xFF)
        let gainHigh = UInt8(truncatingIfNeeded: (outputGainQ78 >> 8) & 0xFF)
        headPacket.append(contentsOf: [1, 2, 0, 0, 0x80, 0xBB, 0, 0, gainLow, gainHigh, 0])

        var out = Data()
        out.append(makeOggPage(payload: headPacket, segments: [UInt8(headPacket.count)], seqNo: 0, headerType: 0x02))

        if let maxPagePayloadBytes, maxPagePayloadBytes > 0 {
            let chunkSize = max(255, (maxPagePayloadBytes / 255) * 255)
            var offset = 0
            var seqNo: UInt32 = 1
            while offset < tagsPacket.count {
                let remaining = tagsPacket.count - offset
                let count = min(chunkSize, remaining)
                let slice = Data(tagsPacket[offset..<(offset + count)])
                let isLast = (offset + count) >= tagsPacket.count
                out.append(makeOggPage(
                    payload: slice,
                    segments: makeOggSegments(for: slice.count, terminated: isLast),
                    seqNo: seqNo,
                    headerType: seqNo == 1 ? 0x00 : 0x01
                ))
                offset += count
                seqNo += 1
            }
        } else {
            // Split tagsPacket across 2 Ogg pages using 255-byte segments so continuation is exercised.
            let splitAt = min(255, max(1, tagsPacket.count / 2))
            let page1Data = Data(tagsPacket.prefix(splitAt))
            let page2Data = Data(tagsPacket.dropFirst(splitAt))

            out.append(makeOggPage(payload: page1Data, segments: makeOggSegments(for: page1Data.count, terminated: false), seqNo: 1, headerType: 0x00))
            out.append(makeOggPage(payload: page2Data, segments: makeOggSegments(for: page2Data.count, terminated: true), seqNo: 2, headerType: 0x01))
        }
        return out
    }

    private func makeOggSegments(for length: Int, terminated: Bool) -> [UInt8] {
        var remaining = length
        var segments: [UInt8] = []
        while remaining >= 255 {
            segments.append(255)
            remaining -= 255
        }
        if remaining > 0 || terminated {
            segments.append(UInt8(remaining))
        }
        return segments
    }

    private func makeOggPage(
        payload: Data,
        segments: [UInt8],
        seqNo: UInt32,
        headerType: UInt8,
        granule: UInt64 = 0
    ) -> Data {
        var page = Data("OggS".utf8)
        page.append(0) // version
        page.append(headerType)
        appendUInt64LE(&page, granule)
        appendUInt32LE(&page, 1) // serial
        appendUInt32LE(&page, seqNo)
        appendUInt32LE(&page, 0) // CRC placeholder (not validated by header parser)
        page.append(UInt8(segments.count))
        page.append(contentsOf: segments)
        page.append(payload)
        return page
    }

    private func makeSyntheticOpusWithAudioPages(
        preSkip: UInt16,
        comments: [String],
        pictureJPEG: Data,
        paddingCommentLength: Int,
        audioPageGranules: [UInt64],
        audioPayloadBytesPerPage: Int
    ) -> Data {
        var pic = Data()
        appendUInt32BE(&pic, 3)
        let mime = Data("image/jpeg".utf8)
        appendUInt32BE(&pic, UInt32(mime.count))
        pic.append(mime)
        appendUInt32BE(&pic, 0)
        appendUInt32BE(&pic, 16)
        appendUInt32BE(&pic, 16)
        appendUInt32BE(&pic, 24)
        appendUInt32BE(&pic, 0)
        appendUInt32BE(&pic, UInt32(pictureJPEG.count))
        pic.append(pictureJPEG)

        var allComments = comments
        if paddingCommentLength > 0 {
            allComments.append("LYRICS=" + String(repeating: "L", count: paddingCommentLength))
        }
        allComments.append("METADATA_BLOCK_PICTURE=\(pic.base64EncodedString())")

        var tagsPacket = Data("OpusTags".utf8)
        appendUInt32LE(&tagsPacket, 0)
        appendUInt32LE(&tagsPacket, UInt32(allComments.count))
        for c in allComments {
            let bytes = Data(c.utf8)
            appendUInt32LE(&tagsPacket, UInt32(bytes.count))
            tagsPacket.append(bytes)
        }

        var headPacket = Data("OpusHead".utf8)
        headPacket.append(1) // version
        headPacket.append(2) // channels
        headPacket.append(UInt8(preSkip & 0xFF))
        headPacket.append(UInt8((preSkip >> 8) & 0xFF))
        appendUInt32LE(&headPacket, 48_000) // input sample rate
        headPacket.append(contentsOf: [0, 0, 0]) // output gain + channel mapping

        var out = Data()
        out.append(makeOggPage(payload: headPacket, segments: [UInt8(headPacket.count)], seqNo: 0, headerType: 0x02, granule: 0))

        let chunkSize = 4080
        var offset = 0
        var seqNo: UInt32 = 1
        while offset < tagsPacket.count {
            let remaining = tagsPacket.count - offset
            let count = min(chunkSize, remaining)
            let slice = Data(tagsPacket[offset..<(offset + count)])
            let isLast = (offset + count) >= tagsPacket.count
            out.append(makeOggPage(
                payload: slice,
                segments: makeOggSegments(for: slice.count, terminated: isLast),
                seqNo: seqNo,
                headerType: seqNo == 1 ? 0x00 : 0x01,
                granule: isLast ? 0 : UInt64.max
            ))
            offset += count
            seqNo += 1
        }

        let audioPayload = Data(repeating: 0xAB, count: audioPayloadBytesPerPage)
        let audioSegments = makeOggSegments(for: audioPayload.count, terminated: true)
        for (idx, granule) in audioPageGranules.enumerated() {
            let isEOS = idx == audioPageGranules.count - 1
            out.append(makeOggPage(
                payload: audioPayload,
                segments: audioSegments,
                seqNo: seqNo,
                headerType: isEOS ? 0x04 : 0x00,
                granule: granule
            ))
            seqNo += 1
        }

        return out
    }

    private func appendUInt64LE(_ data: inout Data, _ val: UInt64) {
        for i in 0..<8 {
            data.append(UInt8((val >> (i * 8)) & 0xFF))
        }
    }

    private func appendUInt32LE(_ data: inout Data, _ val: UInt32) {
        data.append(UInt8(val & 0xFF))
        data.append(UInt8((val >> 8) & 0xFF))
        data.append(UInt8((val >> 16) & 0xFF))
        data.append(UInt8((val >> 24) & 0xFF))
    }

    private func appendUInt32BE(_ data: inout Data, _ val: UInt32) {
        data.append(UInt8((val >> 24) & 0xFF))
        data.append(UInt8((val >> 16) & 0xFF))
        data.append(UInt8((val >> 8) & 0xFF))
        data.append(UInt8(val & 0xFF))
    }

    private func makeSyntheticID3v24Data(txxxTags: [(String, String)]) -> Data {
        var frames = Data()
        for (key, value) in txxxTags {
            var payload = Data([0x03]) // UTF-8
            payload.append(Data(key.utf8))
            payload.append(0x00)
            payload.append(Data(value.utf8))

            frames.append(Data("TXXX".utf8))
            appendSynchsafeUInt32(&frames, UInt32(payload.count))
            frames.append(contentsOf: [0x00, 0x00]) // flags
            frames.append(payload)
        }

        var out = Data("ID3".utf8)
        out.append(contentsOf: [0x04, 0x00, 0x00]) // v2.4.0, no flags
        appendSynchsafeUInt32(&out, UInt32(frames.count))
        out.append(frames)
        return out
    }

    private func appendSynchsafeUInt32(_ data: inout Data, _ val: UInt32) {
        data.append(UInt8((val >> 21) & 0x7F))
        data.append(UInt8((val >> 14) & 0x7F))
        data.append(UInt8((val >> 7) & 0x7F))
        data.append(UInt8(val & 0x7F))
    }

    // MARK: - Session 3: 64-Bit RBJ PEQ, Tone & AutoEQ Tests

    @Test func rbjPEQResponseAccuracy() {
        let sr = 48_000.0

        func measureSteadyStateGainDB(band: PEQBand, testFreqHz: Double) -> Double {
            let kernel = ParametricEQKernel()
            kernel.configure(sampleRate: sr)
            let params = PEQParameters(
                eqEnabled: true,
                toneEnabled: false,
                eqPreampDB: 0.0,
                bassDB: 0.0,
                trebleDB: 0.0,
                bands: [band]
            )
            kernel.applyParameters(params, snapSmoothing: true)

            let totalFrames = 16_384
            let measureStart = 12_288
            var left = [Float](repeating: 0, count: totalFrames)
            var right = [Float](repeating: 0, count: totalFrames)
            var inEnergy = 0.0
            for i in 0..<totalFrames {
                let s = 0.1 * sin(2.0 * Double.pi * testFreqHz * Double(i) / sr)
                left[i] = Float(s)
                right[i] = Float(s)
                if i >= measureStart {
                    inEnergy += s * s
                }
            }

            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                    withUnsafeMutablePointer(to: &pair) { tuplePtr in
                        tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                            kernel.processInPlace(channels: ptrs, channelCount: 2, offset: 0, frameCount: totalFrames)
                        }
                    }
                }
            }

            var outEnergy = 0.0
            for i in measureStart..<totalFrames {
                let s = Double(left[i])
                outEnergy += s * s
            }
            return 10.0 * log10(max(1e-18, outEnergy) / max(1e-18, inEnergy))
        }

        let pkBoost = measureSteadyStateGainDB(
            band: PEQBand(enabled: true, type: .peaking, freqHz: 1_000.0, gainDB: 6.0, q: 1.4),
            testFreqHz: 1_000.0
        )
        #expect(abs(pkBoost - 6.0) < 0.15)

        let pkCut = measureSteadyStateGainDB(
            band: PEQBand(enabled: true, type: .peaking, freqHz: 3_000.0, gainDB: -3.0, q: 2.0),
            testFreqHz: 3_000.0
        )
        #expect(abs(pkCut - (-3.0)) < 0.15)

        // Low shelf +5 dB @ 100 Hz should be near +5 dB at 25 Hz (well below corner).
        let lsBoost = measureSteadyStateGainDB(
            band: PEQBand(enabled: true, type: .lowShelf, freqHz: 100.0, gainDB: 5.0, q: 0.707),
            testFreqHz: 25.0
        )
        #expect(abs(lsBoost - 5.0) < 0.35)
    }

    @Test func peqMidSideIsolation() {
        let sr = 48_000.0
        let frames = 4_096
        let sideBoostBand = PEQBand(enabled: true, type: .peaking, freqHz: 1_000.0, gainDB: 12.0, q: 1.0, routing: .side)
        let params = PEQParameters(
            eqEnabled: true,
            toneEnabled: false,
            eqPreampDB: 0.0,
            bassDB: 0.0,
            trebleDB: 0.0,
            bands: [sideBoostBand]
        )

        let kernel = ParametricEQKernel()
        kernel.configure(sampleRate: sr)
        kernel.applyParameters(params, snapSmoothing: true)

        // Pure mono (L == R): Side = 0.5*(L-R) = 0, so Side boost must leave signal untouched.
        var monoL = [Float](repeating: 0, count: frames)
        var monoR = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            let s = Float(0.25 * sin(2.0 * Double.pi * 1_000.0 * Double(i) / sr))
            monoL[i] = s
            monoR[i] = s
        }
        let origMono = monoL
        monoL.withUnsafeMutableBufferPointer { lBuf in
            monoR.withUnsafeMutableBufferPointer { rBuf in
                var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                withUnsafeMutablePointer(to: &pair) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                        kernel.processInPlace(channels: ptrs, channelCount: 2, offset: 0, frameCount: frames)
                    }
                }
            }
        }
        for i in 0..<frames {
            #expect(abs(monoL[i] - origMono[i]) < 1e-6)
            #expect(abs(monoR[i] - origMono[i]) < 1e-6)
        }

        // Pure Side (L == -R): Side boost should amplify by ~+12 dB (~4x).
        kernel.resetFilterStates()
        var sideL = [Float](repeating: 0, count: frames)
        var sideR = [Float](repeating: 0, count: frames)
        var inE = 0.0
        for i in 0..<frames {
            let s = 0.1 * sin(2.0 * Double.pi * 1_000.0 * Double(i) / sr)
            sideL[i] = Float(s)
            sideR[i] = Float(-s)
            if i >= 2048 { inE += s * s }
        }
        sideL.withUnsafeMutableBufferPointer { lBuf in
            sideR.withUnsafeMutableBufferPointer { rBuf in
                var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                withUnsafeMutablePointer(to: &pair) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                        kernel.processInPlace(channels: ptrs, channelCount: 2, offset: 0, frameCount: frames)
                    }
                }
            }
        }
        var outE = 0.0
        for i in 2048..<frames {
            outE += Double(sideL[i]) * Double(sideL[i])
        }
        let sideGainDB = 10.0 * log10(outE / inE)
        #expect(abs(sideGainDB - 12.0) < 0.25)
    }

    @Test func autoEQParserHandlesTypesOffAndMalformedLines() {
        let profile = """
        # AutoEQ Sample Profile
        ; Comment line

        Preamp: -4.5 dB
        Filter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70
        Filter 2: ON PK Fc 250 Hz Gain -2.0 dB Q 1.41
        Filter 3: OFF PK Fc 1000 Hz Gain 3.0 dB Q 2.0
        Filter 4: ON HSC Fc 10000 Hz Gain -1.5 dB Q 0.71
        Filter 5: ON LS Fc 80 Hz Gain 2.0 dB Q 0.8
        Filter 6: ON HS Fc 8000 Hz Gain 1.5 dB Q 0.8
        Filter 7: ON LPQ Fc 18000 Hz Q 0.707
        Filter 8: ON HP Fc 25 Hz Q 0.707
        Filter 9: ON PK Fc BAD Hz Gain 1.0 dB Q 1.0
        NotAValidLine
        """

        let result = AutoEQParser.parse(profile)
        #expect(abs((result.preampDB ?? 0.0) - (-4.5)) < 1e-6)
        #expect(result.bands.count == 8)
        #expect(result.warnings.count == 2)

        #expect(result.bands[0].type == .lowShelf && result.bands[0].enabled)
        #expect(abs(result.bands[0].freqHz - 105.0) < 1e-6)
        #expect(abs(result.bands[0].gainDB - 5.5) < 1e-6)
        #expect(abs(result.bands[0].q - 0.70) < 1e-6)

        #expect(result.bands[1].type == .peaking && result.bands[1].enabled)
        #expect(result.bands[2].type == .peaking && !result.bands[2].enabled)
        #expect(result.bands[3].type == .highShelf && result.bands[3].enabled)
        #expect(result.bands[4].type == .lowShelf)
        #expect(result.bands[5].type == .highShelf)
        #expect(result.bands[6].type == .lowPass)
        #expect(result.bands[7].type == .highPass)
    }

    @Test func peqMultiSampleRateStabilityAndNyquistBypass() {
        let rates = [44_100.0, 48_000.0, 96_000.0, 192_000.0]
        let highBand = PEQBand(enabled: true, type: .peaking, freqHz: 22_000.0, gainDB: 9.0, q: 1.4)
        let midBand = PEQBand(enabled: true, type: .peaking, freqHz: 1_000.0, gainDB: 3.0, q: 1.2)
        let params = PEQParameters(
            eqEnabled: true,
            toneEnabled: true,
            eqPreampDB: -3.0,
            bassDB: 2.0,
            trebleDB: -2.0,
            bands: [highBand, midBand]
        )

        // At 44.1 kHz, 22 kHz >= 0.49 * 44100 (21609 Hz) must safely bypass.
        let coeffs44k = RBJBiquadCoefficients.compute(
            type: .peaking,
            freqHz: 22_000.0,
            gainDB: 9.0,
            q: 1.4,
            sampleRate: 44_100.0,
            enabled: true
        )
        #expect(coeffs44k.isBypassed)

        for sr in rates {
            let kernel = ParametricEQKernel()
            kernel.configure(sampleRate: sr)
            kernel.applyParameters(params, snapSmoothing: true)

            let frames = 1_024
            var left = [Float](repeating: 0, count: frames)
            var right = [Float](repeating: 0, count: frames)
            for i in 0..<frames {
                let s = Float(0.2 * sin(2.0 * Double.pi * 1_000.0 * Double(i) / sr))
                left[i] = s
                right[i] = s * 0.8
            }
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                    withUnsafeMutablePointer(to: &pair) { tuplePtr in
                        tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                            kernel.processInPlace(channels: ptrs, channelCount: 2, offset: 0, frameCount: frames)
                        }
                    }
                }
            }
            for i in 0..<frames {
                #expect(left[i].isFinite)
                #expect(right[i].isFinite)
            }
        }
    }

    @Test func concurrentIsolatedPEQAudioUnitInstances() async throws {
        StereoWidthAudioUnit.ensureRegistered()

        func renderWithGain(gainDB: Double) async throws -> Double {
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let sr = 48_000.0
            let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 2)!
            try engine.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 512)

            let unit = try await AVAudioUnit.instantiate(
                with: StereoWidthAudioUnit.componentDescription,
                options: .loadInProcess
            )
            let au = try #require(unit.auAudioUnit as? StereoWidthAudioUnit)
            let frames = 512
            // Use an exact integer number of cycles per 512-frame loop (11 cycles @ 48 kHz ~= 1031.25 Hz)
            // so looping the buffer is phase-continuous with zero boundary clicks.
            let freqHz = sr * 11.0 / Double(frames)
            let params = PEQParameters(
                eqEnabled: true,
                toneEnabled: false,
                eqPreampDB: 0.0,
                bassDB: 0.0,
                trebleDB: 0.0,
                bands: [PEQBand(enabled: true, type: .peaking, freqHz: freqHz, gainDB: gainDB, q: 1.4)]
            )
            au.updatePEQ(parameters: params)
            au.updatePreampGain(1.0)
            au.updateStereoWidth(sliderValue: 0.0, bypassed: true)
            au.updateMasterVolume(1.0)

            engine.attach(player)
            engine.attach(unit)
            engine.connect(player, to: unit, format: fmt)
            engine.connect(unit, to: engine.outputNode, format: fmt)
            try engine.start()

            let src = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames))!
            src.frameLength = AVAudioFrameCount(frames)
            for i in 0..<frames {
                let s = Float(0.15 * sin(2.0 * Double.pi * freqHz * Double(i) / sr))
                src.floatChannelData![0][i] = s
                src.floatChannelData![1][i] = s
            }
            player.scheduleBuffer(src, at: nil, options: .loops, completionHandler: nil)
            player.play()

            let out = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames))!
            var energy = 0.0
            for block in 0..<12 {
                let status = try engine.renderOffline(AVAudioFrameCount(frames), to: out)
                #expect(status == .success)
                if block == 11 {
                    for i in 0..<frames {
                        let s = Double(out.floatChannelData![0][i])
                        energy += s * s
                    }
                }
            }
            engine.stop()
            return energy
        }

        async let boostEnergy = renderWithGain(gainDB: 6.0)
        async let cutEnergy = renderWithGain(gainDB: -6.0)
        let (eBoost, eCut) = try await (boostEnergy, cutEnergy)
        let diffDB = 10.0 * log10(max(1e-18, eBoost) / max(1e-18, eCut))
        #expect(abs(diffDB - 12.0) < 0.35)
    }

    // MARK: - Session 4: ReplayGainSettings & Embedded Lyrics Priority

    @Test func replayGainSettingsMathModesPreampAndClipping() {
        let trackAndAlbumMeta = ReplayGainMetadata(
            trackGainDB: -4.0,
            albumGainDB: -7.0,
            trackPeak: 0.8,
            albumPeak: 0.9,
            isOpusR128: false,
            opusHeaderOutputGainDB: 0.0
        )
        let trackOnlyMeta = ReplayGainMetadata(
            trackGainDB: -3.0,
            albumGainDB: nil,
            trackPeak: 0.5, // ceiling = -20*log10(0.5) = +6.0206 dB
            albumPeak: nil,
            isOpusR128: false,
            opusHeaderOutputGainDB: 0.0
        )
        let albumOnlyMeta = ReplayGainMetadata(
            trackGainDB: nil,
            albumGainDB: -6.5,
            trackPeak: nil,
            albumPeak: 0.95,
            isOpusR128: false,
            opusHeaderOutputGainDB: 0.0
        )
        let untaggedMeta = ReplayGainMetadata()
        // Opus R128 already normalized +5.0 dB (without double-applying output_gain)
        let opusR128Meta = ReplayGainMetadata(
            trackGainDB: -1.0, // e.g., R128_TRACK_GAIN=-6.0 + 5.0
            albumGainDB: -3.0,
            trackPeak: 0.707945784, // ~+3.0 dB ceiling
            albumPeak: nil,
            isOpusR128: true,
            opusHeaderOutputGainDB: -2.0
        )

        // 1. OFF = exact 0.0 dB regardless of tags or preamps
        let off = ReplayGainSettings(enabled: false, mode: .track, rgPreampDB: 6.0, untaggedPreampDB: -5.0, preventClipping: true)
        let offBreakdown = ReplayGainReader.resolveBreakdown(metadata: trackAndAlbumMeta, settings: off)
        #expect(!offBreakdown.isEnabled)
        #expect(abs(offBreakdown.finalGainDB) < 1e-6)
        #expect(abs(offBreakdown.linearGain - 1.0) < 1e-6)
        #expect(abs(offBreakdown.userPreampDB) < 1e-6)

        // 2. Track vs Album vs fallback modes
        let trk = ReplayGainReader.resolveBreakdown(metadata: trackAndAlbumMeta, settings: ReplayGainSettings(mode: .track))
        #expect(abs(trk.finalGainDB - (-4.0)) < 1e-6)
        #expect(trk.selectedTagSource == "Track")

        let alb = ReplayGainReader.resolveBreakdown(metadata: trackAndAlbumMeta, settings: ReplayGainSettings(mode: .album))
        #expect(abs(alb.finalGainDB - (-7.0)) < 1e-6)
        #expect(alb.selectedTagSource == "Album")

        let albStrictMiss = ReplayGainReader.resolveBreakdown(
            metadata: trackOnlyMeta,
            settings: ReplayGainSettings(enabled: true, mode: .album, rgPreampDB: 5.0, untaggedPreampDB: -2.5, preventClipping: true)
        )
        #expect(!albStrictMiss.hasUsableTag)
        #expect(albStrictMiss.selectedTagSource == "Untagged")
        #expect(abs(albStrictMiss.finalGainDB - (-2.5)) < 1e-6)

        let trkStrictMiss = ReplayGainReader.resolveBreakdown(
            metadata: albumOnlyMeta,
            settings: ReplayGainSettings(enabled: true, mode: .track, rgPreampDB: 5.0, untaggedPreampDB: -1.5, preventClipping: true)
        )
        #expect(!trkStrictMiss.hasUsableTag)
        #expect(abs(trkStrictMiss.finalGainDB - (-1.5)) < 1e-6)

        let trkFallback = ReplayGainReader.resolveBreakdown(metadata: albumOnlyMeta, settings: ReplayGainSettings(mode: .trackFallbackAlbum))
        #expect(trkFallback.hasUsableTag)
        #expect(abs(trkFallback.finalGainDB - (-6.5)) < 1e-6)
        #expect(trkFallback.selectedTagSource == "Album (fallback)")

        let albFallback = ReplayGainReader.resolveBreakdown(metadata: trackOnlyMeta, settings: ReplayGainSettings(mode: .albumFallbackTrack))
        #expect(albFallback.hasUsableTag)
        #expect(abs(albFallback.finalGainDB - (-3.0)) < 1e-6)
        #expect(albFallback.selectedTagSource == "Track (fallback)")

        // 3. Untagged preamp only when enabled and untagged
        let untagged = ReplayGainReader.resolveBreakdown(
            metadata: untaggedMeta,
            settings: ReplayGainSettings(enabled: true, mode: .trackFallbackAlbum, rgPreampDB: 4.0, untaggedPreampDB: -3.5, preventClipping: true)
        )
        #expect(!untagged.hasUsableTag)
        #expect(abs(untagged.finalGainDB - (-3.5)) < 1e-6)
        #expect(abs(untagged.userPreampDB - (-3.5)) < 1e-6)

        // 4. Positive/negative rgPreampDB stacking + Opus R128 + preventClipping ON vs OFF
        let r128BoostClamped = ReplayGainReader.resolveBreakdown(
            metadata: opusR128Meta,
            settings: ReplayGainSettings(enabled: true, mode: .trackFallbackAlbum, rgPreampDB: 8.0, untaggedPreampDB: 0.0, preventClipping: true)
        )
        let expectedCeiling = -20.0 * log10(0.707945784) // ~+3.0 dB
        #expect(r128BoostClamped.isOpusR128)
        #expect(r128BoostClamped.selectedTagSource == "R128 Track")
        #expect(r128BoostClamped.wasClipped)
        #expect(abs(r128BoostClamped.unclampedGainDB - 7.0) < 1e-6)
        #expect(abs(r128BoostClamped.finalGainDB - expectedCeiling) < 1e-4)
        #expect(abs(r128BoostClamped.clippingClampDB - (expectedCeiling - 7.0)) < 1e-4)

        let r128BoostUnclamped = ReplayGainReader.resolveBreakdown(
            metadata: opusR128Meta,
            settings: ReplayGainSettings(enabled: true, mode: .trackFallbackAlbum, rgPreampDB: 8.0, untaggedPreampDB: 0.0, preventClipping: false)
        )
        #expect(!r128BoostUnclamped.wasClipped)
        #expect(abs(r128BoostUnclamped.finalGainDB - 7.0) < 1e-6)

        let r128Cut = ReplayGainReader.resolveBreakdown(
            metadata: opusR128Meta,
            settings: ReplayGainSettings(enabled: true, mode: .trackFallbackAlbum, rgPreampDB: -4.5, untaggedPreampDB: 0.0, preventClipping: true)
        )
        #expect(!r128Cut.wasClipped)
        #expect(abs(r128Cut.finalGainDB - (-5.5)) < 1e-6)
    }

    @Test func replayGainSettingsPersistenceRoundTrip() {
        let suiteName = "PowerampMacRGTest-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = ReplayGainSettings(
            enabled: false,
            mode: .albumFallbackTrack,
            rgPreampDB: 3.5,
            untaggedPreampDB: -4.2,
            preventClipping: false
        )
        initial.save(to: defaults)

        let loaded = ReplayGainSettings.load(from: defaults)
        #expect(loaded == initial)
    }

    @Test func embeddedLyricsExtractionFLACOpusMP3AndSYLT() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacEmbeddedLyrics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. Synthetic FLAC with case-insensitive `lyrics=` Vorbis comment
        let flacURL = tempRoot.appendingPathComponent("song.flac")
        let flacLyrics = "[offset:500]\n[00:05.50]FLAC embedded line one\n[00:10.250][00:20.000]Chorus"
        let flacData = makeSyntheticFLACHeaderData(
            sampleRate: 44100,
            channels: 2,
            bitDepth: 16,
            totalSamples: 44100 * 30,
            comments: ["lyrics=\(flacLyrics)"],
            pictureJPEG: Data()
        )
        try flacData.write(to: flacURL)
        let flacLines = await LyricsService.extractEmbeddedLyrics(from: flacURL)
        #expect(flacLines.count == 3)
        #expect(flacLines[0].text == "FLAC embedded line one")
        #expect(abs(flacLines[0].startTime - 5.0) < 0.01) // 5.50 - 0.50 offset
        #expect(flacLines[1].text == "Chorus")
        #expect(abs(flacLines[2].startTime - 19.5) < 0.01) // 20.00 - 0.50 offset

        // 2. Synthetic Ogg Opus with Vorbis comment `LYRICS`
        let opusURL = tempRoot.appendingPathComponent("song.opus")
        let opusLyrics = "[00:01.00]Opus embedded first\n[00:04.25]Opus embedded second"
        let opusData = makeSyntheticMultiPageOpusData(
            comments: ["LyRiCs=\(opusLyrics)"],
            pictureJPEG: makeTestJPEGData()
        )
        try opusData.write(to: opusURL)
        let opusLines = await LyricsService.extractEmbeddedLyrics(from: opusURL)
        #expect(opusLines.count == 2)
        #expect(opusLines[0].text == "Opus embedded first")
        #expect(opusLines[1].text == "Opus embedded second")

        // 3. Synthetic MP3 ID3v2.4 USLT frame containing LRC timestamps
        let mp3UsltURL = tempRoot.appendingPathComponent("uslt.mp3")
        try makeSyntheticID3v24WithFrames([
            makeUSLTFrame(text: "[00:02.00]USLT line A\n[00:06.50]USLT line B")
        ]).write(to: mp3UsltURL)
        let usltLines = await LyricsService.extractEmbeddedLyrics(from: mp3UsltURL)
        #expect(usltLines.count == 2)
        #expect(usltLines[0].text == "USLT line A")
        #expect(abs(usltLines[1].startTime - 6.5) < 0.01)

        // 4. Synthetic MP3 ID3v2.4 TXXX:LYRICS frame (plain unsynced fallback)
        let mp3TxxxURL = tempRoot.appendingPathComponent("txxx.mp3")
        try makeSyntheticID3v24WithFrames([
            makeTXXXFrame(description: "lyrics", value: "Plain line one\nPlain line two")
        ]).write(to: mp3TxxxURL)
        let txxxLines = await LyricsService.extractEmbeddedLyrics(from: mp3TxxxURL)
        #expect(txxxLines.count == 2)
        #expect(txxxLines[0].text == "Plain line one")
        #expect(!txxxLines[0].isSynced)
        #expect(LyricsService.activeLineIndex(in: txxxLines, at: 5.0) == nil)

        // 5. Synthetic MP3 ID3v2.4 SYLT binary frame (UTF-8 + milliseconds)
        let mp3SyltURL = tempRoot.appendingPathComponent("sylt.mp3")
        try makeSyntheticID3v24WithFrames([
            makeSYLTFrameUTF8(entries: [
                ("SYLT first phrase", 1500),
                ("SYLT second phrase", 4250)
            ])
        ]).write(to: mp3SyltURL)
        let syltLines = await LyricsService.extractEmbeddedLyrics(from: mp3SyltURL)
        #expect(syltLines.count == 2)
        #expect(syltLines[0].text == "SYLT first phrase")
        #expect(abs(syltLines[0].startTime - 1.5) < 0.01)
        #expect(syltLines[1].text == "SYLT second phrase")
        #expect(abs(syltLines[1].startTime - 4.25) < 0.01)
        #expect(syltLines[0].isSynced)
    }

    @Test func embeddedLyricsStrictPriorityOverSidecarLRC() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacLyricsPriority-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sidecarText = "[00:01.00]Sidecar LRC line"

        // Case A: Embedded lyrics present + sibling .lrc exists -> EMBEDDED wins
        let withEmbeddedURL = tempRoot.appendingPathComponent("EmbeddedWins.flac")
        let withEmbeddedLRC = tempRoot.appendingPathComponent("EmbeddedWins.lrc")
        let flacEmbedded = makeSyntheticFLACHeaderData(
            sampleRate: 48000,
            channels: 2,
            bitDepth: 24,
            totalSamples: 48000 * 10,
            comments: ["LYRICS=[00:03.00]Embedded FLAC wins"],
            pictureJPEG: Data()
        )
        try flacEmbedded.write(to: withEmbeddedURL)
        try sidecarText.write(to: withEmbeddedLRC, atomically: true, encoding: .utf8)

        let embeddedResult = await LyricsService.loadLyrics(for: withEmbeddedURL)
        #expect(embeddedResult.source == .embedded)
        #expect(embeddedResult.lines.count == 1)
        #expect(embeddedResult.lines[0].text == "Embedded FLAC wins")

        // Case B: Empty/whitespace embedded LYRICS + sibling .lrc exists -> falls back to .lrc
        let emptyEmbeddedURL = tempRoot.appendingPathComponent("EmptyFallsBack.flac")
        let emptyEmbeddedLRC = tempRoot.appendingPathComponent("EmptyFallsBack.lrc")
        let flacEmpty = makeSyntheticFLACHeaderData(
            sampleRate: 48000,
            channels: 2,
            bitDepth: 24,
            totalSamples: 48000 * 10,
            comments: ["LYRICS=   \n\t  "],
            pictureJPEG: Data()
        )
        try flacEmpty.write(to: emptyEmbeddedURL)
        try sidecarText.write(to: emptyEmbeddedLRC, atomically: true, encoding: .utf8)

        let fallbackResult = await LyricsService.loadLyrics(for: emptyEmbeddedURL)
        #expect(fallbackResult.source == .lrc)
        #expect(fallbackResult.lines.count == 1)
        #expect(fallbackResult.lines[0].text == "Sidecar LRC line")
    }

    // MARK: - Synthetic ID3v2 Frame Builders for Lyrics Tests

    private func makeSynchsafeBytes(_ value: UInt32) -> [UInt8] {
        [
            UInt8((value >> 21) & 0x7F),
            UInt8((value >> 14) & 0x7F),
            UInt8((value >> 7) & 0x7F),
            UInt8(value & 0x7F)
        ]
    }

    private func makeSyntheticID3v24WithFrames(_ frames: [Data]) -> Data {
        var body = Data()
        for frame in frames { body.append(frame) }
        var out = Data("ID3".utf8)
        out.append(contentsOf: [0x04, 0x00, 0x00])
        out.append(contentsOf: makeSynchsafeBytes(UInt32(body.count)))
        out.append(body)
        return out
    }

    private func wrapID3v24Frame(id: String, payload: Data) -> Data {
        var frame = Data(id.utf8)
        frame.append(contentsOf: makeSynchsafeBytes(UInt32(payload.count)))
        frame.append(contentsOf: [0x00, 0x00])
        frame.append(payload)
        return frame
    }

    private func makeUSLTFrame(text: String) -> Data {
        var payload = Data([0x03]) // UTF-8
        payload.append(Data("eng".utf8))
        payload.append(0x00) // empty descriptor
        payload.append(Data(text.utf8))
        return wrapID3v24Frame(id: "USLT", payload: payload)
    }

    private func makeTXXXFrame(description: String, value: String) -> Data {
        var payload = Data([0x03]) // UTF-8
        payload.append(Data(description.utf8))
        payload.append(0x00)
        payload.append(Data(value.utf8))
        return wrapID3v24Frame(id: "TXXX", payload: payload)
    }

    private func makeSYLTFrameUTF8(entries: [(String, UInt32)]) -> Data {
        var payload = Data([0x03]) // UTF-8
        payload.append(Data("eng".utf8))
        payload.append(0x02) // milliseconds
        payload.append(0x01) // lyrics content type
        payload.append(0x00) // empty descriptor
        for (text, ms) in entries {
            payload.append(Data(text.utf8))
            payload.append(0x00)
            payload.append(contentsOf: [
                UInt8((ms >> 24) & 0xFF),
                UInt8((ms >> 16) & 0xFF),
                UInt8((ms >> 8) & 0xFF),
                UInt8(ms & 0xFF)
            ])
        }
        return wrapID3v24Frame(id: "SYLT", payload: payload)
    }

    // MARK: - ISO 226:2023 Adaptive Loudness (Stage 3) Tests

    @Test func iso226DifferentialCurvePhysicalProperties() {
        #expect(ISO226CurveCalculator.frequenciesHz.count == 29)
        #expect(ISO226CurveCalculator.alphaF.count == 29)
        #expect(ISO226CurveCalculator.lU.count == 29)
        #expect(ISO226CurveCalculator.tF.count == 29)
        #expect(ISO226CurveCalculator.frequenciesHz[ISO226CurveCalculator.indexOf1kHz] == 1000.0)

        var settings = ISO226LoudnessSettings.default
        settings.enabled = true
        settings.referencePhon = 83.0
        settings.strengthPercent = 100.0
        settings.maxBoostDB = 18.0
        settings.maxCutDB = -12.0

        // 1 kHz anchor is strictly 0.0 dB across listening levels
        for spl in [45.0, 60.0, 72.0, 83.0, 92.0, 105.0] {
            let delta1k = ISO226CurveCalculator.rawDifferentialDB(
                bandIndex: ISO226CurveCalculator.indexOf1kHz,
                actualSPL: spl,
                referencePhon: 83.0
            )
            #expect(abs(delta1k) < 1e-9)

            var bi = settings
            bi.compensationMode = .bidirectional
            let curve = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: spl, settings: bi)
            #expect(abs(curve[ISO226CurveCalculator.indexOf1kHz]) < 1e-9)
        }

        // Quieter than ref: sub-bass (31.5 Hz / 63 Hz) rises more than mid (500 Hz)
        let quietCurve = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: 60.0, settings: settings)
        let subBassGain = quietCurve[2] // 31.5 Hz
        let bassGain63 = quietCurve[5]  // 63 Hz
        let midGain500 = quietCurve[14] // 500 Hz
        #expect(subBassGain > bassGain63)
        #expect(bassGain63 > midGain500)
        #expect(subBassGain > 4.0)

        // Quiet Only is flat above ref
        let quietAbove = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: 95.0, settings: settings)
        #expect(quietAbove.allSatisfy { abs($0) < 1e-9 })

        // Loud Only is flat below ref and cuts sub-bass above ref
        var loudOnly = settings
        loudOnly.compensationMode = .loudOnly
        let loudBelow = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: 60.0, settings: loudOnly)
        #expect(loudBelow.allSatisfy { abs($0) < 1e-9 })
        let loudAbove = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: 98.0, settings: loudOnly)
        #expect(loudAbove[2] < -1.0)
        #expect(abs(loudAbove[ISO226CurveCalculator.indexOf1kHz]) < 1e-9)

        // Bidirectional boosts below ref and reverses sign above ref
        var bidir = settings
        bidir.compensationMode = .bidirectional
        let biBelow = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: 60.0, settings: bidir)
        let biAbove = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: 98.0, settings: bidir)
        #expect(biBelow[5] > 0.5)
        #expect(biAbove[5] < -0.5)

        // Strength = 0% is flat everywhere
        var zeroStrength = bidir
        zeroStrength.strengthPercent = 0.0
        let flatCurve = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: 55.0, settings: zeroStrength)
        #expect(flatCurve.allSatisfy { abs($0) < 1e-9 })

        // Bass / Treble isolation
        var bassOnly = settings
        bassOnly.bassEnabled = true
        bassOnly.trebleEnabled = false
        let bassOnlyCurve = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: 55.0, settings: bassOnly)
        #expect(bassOnlyCurve[5] > 1.0)
        for i in (ISO226CurveCalculator.indexOf1kHz + 1)..<bassOnlyCurve.count {
            #expect(abs(bassOnlyCurve[i]) < 1e-9)
        }

        var trebleOnly = settings
        trebleOnly.bassEnabled = false
        trebleOnly.trebleEnabled = true
        let trebleOnlyCurve = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: 55.0, settings: trebleOnly)
        for i in 0..<ISO226CurveCalculator.indexOf1kHz {
            #expect(abs(trebleOnlyCurve[i]) < 1e-9)
        }
        #expect(trebleOnlyCurve.last! > 0.5)

        // maxBoostDB & maxCutDB clamping
        var clamped = bidir
        clamped.strengthPercent = 150.0
        clamped.maxBoostDB = 4.5
        clamped.maxCutDB = -2.5
        let clampedQuiet = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: 40.0, settings: clamped)
        #expect(clampedQuiet.allSatisfy { $0 <= 4.5 + 1e-9 && $0 >= -2.5 - 1e-9 })
        let clampedLoud = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: 105.0, settings: clamped)
        #expect(clampedLoud.allSatisfy { $0 <= 4.5 + 1e-9 && $0 >= -2.5 - 1e-9 })
    }

    @Test func iso226SettingsPersistenceAndReplayGainInteraction() throws {
        let suiteName = "PowerampMac.ISO226Test.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Defaults start OFF
        let initial = ISO226LoudnessSettings.load(from: defaults)
        #expect(initial.enabled == false)
        #expect(initial.compensationMode == .quietOnly)
        #expect(initial.referencePhon == 83.0)
        #expect(initial.calibrationSPL == 105.0)

        // Round-trip persistence + clamping out-of-range / NaN values
        var custom = ISO226LoudnessSettings(
            enabled: true,
            useManualSPL: true,
            manualSPL: 200.0,       // clamps to 110
            trackAppVolume: false,
            trackSystemVolume: true,
            trackReplayGain: true,
            calibrationSPL: 10.0,   // clamps to 70
            programOffsetDB: -45.0, // clamps to -30
            referencePhon: .nan,    // falls back to 83
            strengthPercent: 999.0, // clamps to 150
            compensationMode: .bidirectional,
            bassEnabled: true,
            bassScalePercent: -5.0, // clamps to 0
            trebleEnabled: false,
            trebleScalePercent: 120.0,
            maxBoostDB: 99.0,       // clamps to 18
            maxCutDB: 5.0,          // clamps to 0
            autoHeadroom: false,
            smoothingMs: 1.0        // clamps to 10
        )
        custom.save(to: defaults)
        let loaded = ISO226LoudnessSettings.load(from: defaults)
        #expect(loaded.enabled == true)
        #expect(loaded.useManualSPL == true)
        #expect(loaded.manualSPL == 110.0)
        #expect(loaded.trackAppVolume == false)
        #expect(loaded.calibrationSPL == 70.0)
        #expect(loaded.programOffsetDB == -30.0)
        #expect(loaded.referencePhon == 83.0)
        #expect(loaded.strengthPercent == 150.0)
        #expect(loaded.compensationMode == .bidirectional)
        #expect(loaded.bassScalePercent == 0.0)
        #expect(loaded.trebleEnabled == false)
        #expect(loaded.trebleScalePercent == 120.0)
        #expect(loaded.maxBoostDB == 18.0)
        #expect(loaded.maxCutDB == 0.0)
        #expect(loaded.autoHeadroom == false)
        #expect(loaded.smoothingMs == 10.0)

        // ReplayGain interaction: RG ON uses rgPreampDB + clippingClampDB (never double-counts raw tag)
        let rgOnDelta = ISO226CurveCalculator.resolveReplayGainDeltaDB(
            replayGainEnabled: true,
            rgPreampDB: -3.0,
            clippingClampDB: -1.5,
            rawTagGainDB: -9.5,
            trackReplayGainEnabled: true
        )
        #expect(abs(rgOnDelta - (-4.5)) < 1e-9)

        // ReplayGain OFF uses raw track RG tag delta if available, else 0 dB
        let rgOffDelta = ISO226CurveCalculator.resolveReplayGainDeltaDB(
            replayGainEnabled: false,
            rgPreampDB: -3.0,
            clippingClampDB: -1.5,
            rawTagGainDB: -9.5,
            trackReplayGainEnabled: true
        )
        #expect(abs(rgOffDelta - (-9.5)) < 1e-9)

        let rgOffUntagged = ISO226CurveCalculator.resolveReplayGainDeltaDB(
            replayGainEnabled: false,
            rgPreampDB: -3.0,
            rawTagGainDB: nil,
            trackReplayGainEnabled: true
        )
        #expect(abs(rgOffUntagged) < 1e-9)

        // useManualSPL overrides volume knobs cleanly
        var manual = ISO226LoudnessSettings.default
        manual.useManualSPL = true
        manual.manualSPL = 68.5
        let manualEst = ISO226CurveCalculator.estimateSPL(
            settings: manual,
            appVolDB: -30.0,
            sysVolDB: -25.0,
            rgDeltaDB: -8.0
        )
        #expect(abs(manualEst - 68.5) < 1e-9)

        // Dynamic mode combines Calibration + ProgramOffset + AppVol + SysVol + RGDelta
        var dyn = ISO226LoudnessSettings.default
        dyn.calibrationSPL = 120.0
        dyn.programOffsetDB = -18.0
        dyn.trackAppVolume = true
        dyn.trackSystemVolume = true
        dyn.trackReplayGain = true
        let dynEst = ISO226CurveCalculator.estimateSPL(
            settings: dyn,
            appVolDB: 0.0,
            sysVolDB: -17.5,
            rgDeltaDB: -2.0
        )
        #expect(abs(dynEst - 82.5) < 1e-9)
    }

    @Test func iso226FourBandFitAndMultiSampleRateStability() {
        var settings = ISO226LoudnessSettings.default
        settings.enabled = true
        settings.useManualSPL = true
        settings.manualSPL = 58.0
        settings.referencePhon = 83.0
        settings.autoHeadroom = true

        let frames = 2048
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        let origL = (0..<frames).map { i in Float(0.35 * sin(2.0 * .pi * 60.0 * Double(i) / 48_000.0) + 0.2 * sin(2.0 * .pi * 3150.0 * Double(i) / 48_000.0)) }
        let origR = (0..<frames).map { i in Float(0.35 * cos(2.0 * .pi * 60.0 * Double(i) / 48_000.0) + 0.2 * sin(2.0 * .pi * 1000.0 * Double(i) / 48_000.0)) }

        // Multi-sample-rate finite output & Nyquist safety across 44.1 / 48 / 96 / 192 kHz
        for sr in [44_100.0, 48_000.0, 96_000.0, 192_000.0] {
            let fit = ISO226BiquadFitter.fit(actualSPL: 58.0, settings: settings, sampleRate: sr, appVolDB: 0.0)
            #expect(fit.maxPositivePeakDB > 2.0)
            #expect(fit.autoHeadroomDB <= -fit.maxPositivePeakDB + 1e-6)

            let kernel = ISO226LoudnessKernel()
            kernel.configure(sampleRate: sr)
            let headroomLin = pow(10.0, fit.autoHeadroomDB / 20.0)
            kernel.applySnapshot(
                ISO226Snapshot(
                    enabled: true,
                    smoothingMs: 40.0,
                    headroomLinearGain: headroomLin,
                    c0: fit.coeffs.0,
                    c1: fit.coeffs.1,
                    c2: fit.coeffs.2,
                    c3: fit.coeffs.3
                ),
                snapSmoothing: true
            )

            left = origL
            right = origR
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                    withUnsafeMutablePointer(to: &pair) { tuplePtr in
                        tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                            kernel.processInPlace(channels: ptrs, channelCount: 2, offset: 0, frameCount: frames)
                        }
                    }
                }
            }
            #expect(left.allSatisfy { $0.isFinite })
            #expect(right.allSatisfy { $0.isFinite })
        }

        // Nyquist safety at ultra-low sample rate (16 kHz => 10 kHz high shelf >= 0.49 * 16000 must bypass)
        let lowSRFit = ISO226BiquadFitter.fit(actualSPL: 58.0, settings: settings, sampleRate: 16_000.0, appVolDB: 0.0)
        #expect(lowSRFit.coeffs.3.isBypassed == true)

        // Bit-exact bypass when OFF
        let bypassKernel = ISO226LoudnessKernel()
        bypassKernel.configure(sampleRate: 48_000.0)
        bypassKernel.applySnapshot(.bypassed, snapSmoothing: true)
        var bypL = origL
        var bypR = origR
        bypL.withUnsafeMutableBufferPointer { lBuf in
            bypR.withUnsafeMutableBufferPointer { rBuf in
                var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                withUnsafeMutablePointer(to: &pair) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                        bypassKernel.processInPlace(channels: ptrs, channelCount: 2, offset: 0, frameCount: frames)
                    }
                }
            }
        }
        #expect(bypL == origL)
        #expect(bypR == origR)

        // Auto-headroom prevents 0 dBFS overshoot at appVolDB = 0 without oscillating L_actual
        let state = ISO226DSPState()
        var dyn = ISO226LoudnessSettings.default
        dyn.enabled = true
        dyn.calibrationSPL = 103.0
        dyn.programOffsetDB = -18.0
        dyn.referencePhon = 83.0
        dyn.autoHeadroom = true
        let r1 = state.update(settings: dyn, sampleRate: 48_000.0, appVolDB: 0.0, sysVolDB: -25.0, sysVolAvailable: true, rgDeltaDB: 0.0, force: true)
        let r2 = state.update(settings: dyn, sampleRate: 48_000.0, appVolDB: 0.0, sysVolDB: -25.0, sysVolAvailable: true, rgDeltaDB: 0.0, force: true)
        #expect(abs(r1.estimatedSPL - 60.0) < 1e-6)
        #expect(abs(r2.estimatedSPL - 60.0) < 1e-6) // zero oscillation feedback
        #expect(r1.autoHeadroomDB < -2.0)

        // Upstream Stage 1 RG (-10.1 dB) offsets boost accurately at 60 SPL (reduces ducking dramatically)
        let r60WithRGHeadroom = state.update(
            settings: dyn,
            sampleRate: 48_000.0,
            appVolDB: 0.0,
            sysVolDB: -25.0,
            sysVolAvailable: true,
            rgDeltaDB: 0.0,
            stage1PreampDB: -10.1,
            peqPreampDB: 0.0,
            force: true
        )
        #expect(abs(r60WithRGHeadroom.availableHeadroomDB - 10.1) < 1e-6)
        #expect(r60WithRGHeadroom.autoHeadroomDB > r1.autoHeadroomDB + 9.0)
        #expect(abs(r60WithRGHeadroom.estimatedSPL - 60.0) < 1e-6) // autoHeadroom / stage1 headroom never alters Est. SPL

        // At 70 SPL (~6.8 dB boost), Stage 1 RG (-10.1 dB) absorbs the entire boost with zero false ducking
        let r70WithRGHeadroom = state.update(
            settings: dyn,
            sampleRate: 48_000.0,
            appVolDB: 0.0,
            sysVolDB: -15.0,
            sysVolAvailable: true,
            rgDeltaDB: 0.0,
            stage1PreampDB: -10.1,
            peqPreampDB: 0.0,
            force: true
        )
        #expect(r70WithRGHeadroom.maxPositivePeakDB > 3.0)
        #expect(r70WithRGHeadroom.autoHeadroomDB == 0.0)
        #expect(r70WithRGHeadroom.isHeadroomActive == false)

        // Combined negative app + Stage 1 + PEQ preamps sum cleanly
        let combined = ISO226BiquadFitter.computeAvailableHeadroomDB(
            appVolDB: -2.0,
            stage1PreampDB: -4.0,
            peqPreampDB: -3.5
        )
        #expect(abs(combined - 9.5) < 1e-6)
        #expect(abs(ISO226BiquadFitter.computeAutoHeadroomDB(autoHeadroomEnabled: true, maxPositivePeakDB: 11.0, appVolDB: -2.0, stage1PreampDB: -4.0, peqPreampDB: -3.5) - (-1.5)) < 1e-6)

        // Full-scale 60 Hz sine through fitted kernel with auto-headroom stays <= 0 dBFS (+tiny float margin)
        let sr = 48_000.0
        let testFrames = 8192
        var sineL = (0..<testFrames).map { i in Float(0.99 * sin(2.0 * .pi * 60.0 * Double(i) / sr)) }
        var sineR = sineL
        let fitAt0 = ISO226BiquadFitter.fit(actualSPL: 60.0, settings: dyn, sampleRate: sr, appVolDB: 0.0)
        let hrKernel = ISO226LoudnessKernel()
        hrKernel.configure(sampleRate: sr)
        hrKernel.applySnapshot(
            ISO226Snapshot(
                enabled: true,
                smoothingMs: 10.0,
                headroomLinearGain: pow(10.0, fitAt0.autoHeadroomDB / 20.0),
                c0: fitAt0.coeffs.0,
                c1: fitAt0.coeffs.1,
                c2: fitAt0.coeffs.2,
                c3: fitAt0.coeffs.3
            ),
            snapSmoothing: true
        )
        sineL.withUnsafeMutableBufferPointer { lBuf in
            sineR.withUnsafeMutableBufferPointer { rBuf in
                var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                withUnsafeMutablePointer(to: &pair) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                        hrKernel.processInPlace(channels: ptrs, channelCount: 2, offset: 0, frameCount: testFrames)
                    }
                }
            }
        }
        let steadyPeak = sineL.dropFirst(1024).map { abs($0) }.max() ?? 0.0
        #expect(steadyPeak <= 1.005)
    }

    @Test func iso226ConcurrentSweepClickFree() async {
        let state = ISO226DSPState()
        let kernel = ISO226LoudnessKernel()
        kernel.configure(sampleRate: 48_000.0)

        var settings = ISO226LoudnessSettings.default
        settings.enabled = true
        settings.useManualSPL = true
        settings.manualSPL = 65.0
        settings.smoothingMs = 25.0
        _ = state.update(settings: settings, sampleRate: 48_000.0, appVolDB: -10.0, sysVolDB: 0.0, rgDeltaDB: 0.0, force: true)
        kernel.snapToState(state)

        let stopFlag = NSLock()
        var writerDone = false

        let writer = Task.detached {
            for step in 0..<80 {
                var s = settings
                s.manualSPL = 50.0 + Double(step % 45)
                _ = state.update(settings: s, sampleRate: 48_000.0, appVolDB: -10.0, sysVolDB: 0.0, rgDeltaDB: 0.0, force: false)
                try? await Task.sleep(for: .microseconds(250))
            }
            stopFlag.lock()
            writerDone = true
            stopFlag.unlock()
        }

        let blockSize = 256
        var left = [Float](repeating: 0, count: blockSize)
        var right = [Float](repeating: 0, count: blockSize)
        var phase = 0.0
        let phaseInc = 2.0 * .pi * 100.0 / 48_000.0
        var prevSample: Float = 0.0
        var maxJump: Float = 0.0
        var allFinite = true

        var blocks = 0
        while blocks < 120 {
            for i in 0..<blockSize {
                let v = Float(0.35 * sin(phase))
                left[i] = v
                right[i] = v
                phase += phaseInc
            }
            kernel.syncFromState(state)
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                    withUnsafeMutablePointer(to: &pair) { tuplePtr in
                        tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                            kernel.processInPlace(channels: ptrs, channelCount: 2, offset: 0, frameCount: blockSize)
                        }
                    }
                }
            }
            for s in left {
                if !s.isFinite { allFinite = false }
                let jump = abs(s - prevSample)
                if jump > maxJump { maxJump = jump }
                prevSample = s
            }
            blocks += 1
            stopFlag.lock()
            let done = writerDone
            stopFlag.unlock()
            if done && blocks > 40 { break }
        }

        await writer.value
        #expect(allFinite)
        #expect(maxJump < 0.25) // Smooth, click-free under concurrent L_actual sweep
    }

    @Test func iso226SystemVolumeDBPriorityAndFallback() {
        // 1. Direct kAudioDevicePropertyVolumeDecibels wins over scalar conversion & log formula
        let hw = SystemVolumeObserver.resolveVolumeDB(
            directDecibels: [-17.5, -18.5],
            scalarToDecibels: { _ in -22.0 },
            scalar: 0.5,
            isMuted: false
        )
        #expect(hw.source == .hardwareDecibels)
        #expect(abs(hw.volumeDB - (-18.0)) < 1e-9)

        // 2. kAudioDevicePropertyVolumeScalarToDecibels used when direct dB property is absent
        let v2db = SystemVolumeObserver.resolveVolumeDB(
            directDecibels: [],
            scalarToDecibels: { s in -40.0 * (1.0 - s) },
            scalar: 0.5,
            isMuted: false
        )
        #expect(v2db.source == .scalarToDecibels)
        #expect(abs(v2db.volumeDB - (-20.0)) < 1e-9)

        // 3. Log scalar fallback used ONLY when neither hardware property exists
        let fallback = SystemVolumeObserver.resolveVolumeDB(
            directDecibels: [],
            scalarToDecibels: { _ in nil },
            scalar: 0.5,
            isMuted: false
        )
        #expect(fallback.source == .scalarFallback)
        #expect(abs(fallback.volumeDB - (20.0 * log10(0.5))) < 1e-6)

        // 4. Muted / zero scalar guarded safely at muteFloorDB
        let muted = SystemVolumeObserver.resolveVolumeDB(
            directDecibels: [-12.0],
            scalarToDecibels: { _ in -12.0 },
            scalar: 0.5,
            isMuted: true
        )
        #expect(muted.volumeDB == SystemVolumeObserver.muteFloorDB)
    }

    // MARK: - Session 1: Per-Output Device Binding & Profile Switching

    @Test func outputDeviceIdentityHardwareKeyFormatting() {
        let withDS = OutputDeviceIdentity.makeHardwareKey(deviceUID: "BuiltInHeadphoneOutputDevice", dataSourceID: "1751412846")
        #expect(withDS == "BuiltInHeadphoneOutputDevice::1751412846")

        let nilDS = OutputDeviceIdentity.makeHardwareKey(deviceUID: "USB-DAC-01", dataSourceID: nil)
        #expect(nilDS == "USB-DAC-01::default")

        let emptyDS = OutputDeviceIdentity.makeHardwareKey(deviceUID: "  USB-DAC-01  ", dataSourceID: "   ")
        #expect(emptyDS == "USB-DAC-01::default")

        let emptyUID = OutputDeviceIdentity.makeHardwareKey(deviceUID: "", dataSourceID: nil)
        #expect(emptyUID == "unknown-device::default")
    }

    @MainActor
    @Test func outputDeviceProfileUnknownDefaultsToSafeFlat() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacProfiles-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let manager = OutputDeviceProfileManager(store: OutputDeviceProfileStore(fileURL: tempURL))
        var applied: [DSPProfileSnapshot] = []
        manager.onApplyProfile = { applied.append($0) }

        var hotSnapshot = DSPProfileSnapshot.safeFlat
        hotSnapshot.eq.enabled = true
        hotSnapshot.eq.eqPreampDB = -4.0
        hotSnapshot.stereo.stereoWidth = -0.55
        hotSnapshot.reverb.enabled = true
        manager.captureCurrentSnapshot = { hotSnapshot }

        let dacA = OutputDeviceIdentity(
            hardwareKey: OutputDeviceIdentity.makeHardwareKey(deviceUID: "DAC-A", dataSourceID: "1"),
            deviceUID: "DAC-A",
            dataSourceID: "1",
            deviceName: "USB DAC A",
            dataSourceName: nil
        )
        manager.switchToDevice(dacA, applyIfAutoSwitchOn: true)

        #expect(applied.count == 1)
        #expect(applied[0] == .safeFlat)
        #expect(manager.activeSubProfile?.snapshot == .safeFlat)
    }

    @MainActor
    @Test func outputDeviceProfileSwitchReentrancyGuard() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacProfilesGuard-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let manager = OutputDeviceProfileManager(store: OutputDeviceProfileStore(fileURL: tempURL))
        var liveSnapshot = DSPProfileSnapshot.safeFlat

        let devA = OutputDeviceIdentity(
            hardwareKey: OutputDeviceIdentity.makeHardwareKey(deviceUID: "DEV-A", dataSourceID: "1"),
            deviceUID: "DEV-A",
            dataSourceID: "1",
            deviceName: "Headphones A",
            dataSourceName: nil
        )
        let devB = OutputDeviceIdentity(
            hardwareKey: OutputDeviceIdentity.makeHardwareKey(deviceUID: "DEV-B", dataSourceID: "2"),
            deviceUID: "DEV-B",
            dataSourceID: "2",
            deviceName: "Speakers B",
            dataSourceName: nil
        )

        manager.captureCurrentSnapshot = { liveSnapshot }
        manager.onApplyProfile = { snapshot in
            #expect(manager.isApplyingProfile)
            manager.recordLiveTweaks(liveSnapshot)
            liveSnapshot = snapshot
        }

        manager.switchToDevice(devA)
        var snapshotA = DSPProfileSnapshot.safeFlat
        snapshotA.eq.enabled = true
        snapshotA.eq.eqPreampDB = -3.5
        snapshotA.stereo.stereoWidth = -0.35
        liveSnapshot = snapshotA
        manager.recordLiveTweaks(snapshotA)

        manager.switchToDevice(devB)
        #expect(manager.document.devices[devB.hardwareKey]?.activeSubProfile?.snapshot == .safeFlat)
        #expect(manager.document.devices[devA.hardwareKey]?.activeSubProfile?.snapshot == snapshotA)

        var snapshotB = DSPProfileSnapshot.safeFlat
        snapshotB.reverb.enabled = true
        snapshotB.stereo.balance = 0.2
        liveSnapshot = snapshotB
        manager.recordLiveTweaks(snapshotB)

        manager.switchToDevice(devA)
        #expect(liveSnapshot == snapshotA)
        #expect(manager.document.devices[devB.hardwareKey]?.activeSubProfile?.snapshot == snapshotB)
    }

    @MainActor
    @Test func outputDeviceProfileSubProfileCRUDAndPersistenceRoundTrip() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacProfilesCRUD-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let store = OutputDeviceProfileStore(fileURL: tempURL)
        let manager = OutputDeviceProfileManager(store: store)
        var lastApplied: DSPProfileSnapshot?
        manager.onApplyProfile = { lastApplied = $0 }

        let jackIdentity = OutputDeviceIdentity(
            hardwareKey: OutputDeviceIdentity.makeHardwareKey(deviceUID: "BuiltInHeadphoneOutputDevice", dataSourceID: "1751412846"),
            deviceUID: "BuiltInHeadphoneOutputDevice",
            dataSourceID: "1751412846",
            deviceName: "External Headphones",
            dataSourceName: "Headphones"
        )
        manager.switchToDevice(jackIdentity)

        var lanSnap = DSPProfileSnapshot.safeFlat
        lanSnap.eq.enabled = true
        lanSnap.eq.eqPreampDB = -2.5
        lanSnap.stereo.stereoWidth = -0.27

        var niceBudsSnap = DSPProfileSnapshot.safeFlat
        niceBudsSnap.reverb.enabled = true
        niceBudsSnap.stereo.stereoWidth = -0.45

        let lan = try #require(manager.addSubProfile(name: "Moondrop LAN", snapshot: lanSnap))
        let niceBuds = try #require(manager.addSubProfile(name: "Moondrop Nice Buds", snapshot: niceBudsSnap))
        #expect(manager.activeRecord?.subProfiles.count == 3)

        manager.renameSubProfile(id: niceBuds.id, newName: "Nice Buds Late Night")
        let dup = try #require(manager.duplicateSubProfile(id: lan.id, newName: "Moondrop LAN EQ2"))
        #expect(manager.activeRecord?.subProfiles.count == 4)

        manager.selectSubProfile(id: lan.id)
        #expect(lastApplied == lanSnap)

        manager.deleteSubProfile(id: dup.id)
        #expect(manager.activeRecord?.subProfiles.count == 3)

        let reloaded = OutputDeviceProfileManager(store: store)
        reloaded.switchToDevice(jackIdentity, applyIfAutoSwitchOn: false)
        let record = try #require(reloaded.activeRecord)
        #expect(record.subProfiles.contains(where: { $0.id == lan.id && $0.name == "Moondrop LAN" && $0.snapshot == lanSnap }))
        #expect(record.subProfiles.contains(where: { $0.id == niceBuds.id && $0.name == "Nice Buds Late Night" && $0.snapshot == niceBudsSnap }))
        #expect(record.activeSubProfileID == lan.id)

        reloaded.resetActiveToFlat()
        #expect(reloaded.activeSubProfile?.snapshot == .safeFlat)
    }

    // MARK: - Session 2: LRCLIB Online Synced Lyrics

    @Test func lrclibRecordJSONDecodingAndRanking() throws {
        let json = """
        [
          {
            "id": 10,
            "trackName": "Test Song",
            "artistName": "Test Artist",
            "albumName": "Album A",
            "duration": 200.0,
            "instrumental": false,
            "plainLyrics": "Plain line one\\nPlain line two",
            "syncedLyrics": null
          },
          {
            "id": 20,
            "trackName": "Test Song",
            "artistName": "Test Artist",
            "albumName": "Album B",
            "duration": 240.0,
            "instrumental": false,
            "plainLyrics": "Far duration plain",
            "syncedLyrics": "[00:01.00]Far duration synced"
          },
          {
            "id": 30,
            "trackName": "Test Song",
            "artistName": "Test Artist",
            "albumName": "Album C",
            "duration": 201.0,
            "instrumental": false,
            "plainLyrics": "Best match plain",
            "syncedLyrics": "[00:01.00]Best match synced"
          },
          {
            "id": 40,
            "trackName": "Test Song",
            "artistName": "Test Artist",
            "albumName": "Empty Entry",
            "duration": 200.0,
            "instrumental": true,
            "plainLyrics": "   ",
            "syncedLyrics": null
          }
        ]
        """
        let decoded = try JSONDecoder().decode([LRCLIBRecord].self, from: Data(json.utf8))
        let ranked = LRCLIBClient.rankCandidates(decoded, targetDuration: 200.0)

        // Empty/instrumental entry dropped; synced entries beat plain; closest duration wins.
        #expect(ranked.map(\.id) == [30, 20, 10])
        #expect(ranked[0].hasSyncedLyrics)
        #expect(!ranked[2].hasSyncedLyrics)

        let url = LRCLIBClient.buildGetURL(trackName: "Time", artistName: "Pink Floyd", albumName: "DSOTM", durationSeconds: 425.6)
        #expect(url?.absoluteString.contains("lrclib.net/api/get") == true)
        #expect(url?.absoluteString.contains("duration=426") == true)
    }

    @Test func lrclibSaveSidecarLRCAndPriority() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacLRCLIB-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. Track with no embedded lyrics: saved sidecar .lrc is picked up with .lrc source.
        let bareTrackURL = tempRoot.appendingPathComponent("NoEmbed.flac")
        try makeSyntheticFLACHeaderData(
            sampleRate: 48_000,
            channels: 2,
            bitDepth: 16,
            totalSamples: 48_000 * 10,
            comments: ["TITLE=NoEmbed"],
            pictureJPEG: Data()
        ).write(to: bareTrackURL)

        let savedURL = try LRCLIBClient.saveSidecarLRC("[00:02.00]Online synced line", nextTo: bareTrackURL)
        #expect(savedURL.lastPathComponent == "NoEmbed.lrc")

        let loaded = await LyricsService.loadLyrics(for: bareTrackURL)
        #expect(loaded.source == .lrc)
        #expect(loaded.lines.first?.text == "Online synced line")

        // 2. Track WITH embedded lyrics: embedded strictly overrides saved sidecar .lrc.
        let embeddedTrackURL = tempRoot.appendingPathComponent("HasEmbed.flac")
        try makeSyntheticFLACHeaderData(
            sampleRate: 48_000,
            channels: 2,
            bitDepth: 16,
            totalSamples: 48_000 * 10,
            comments: ["LYRICS=[00:01.00]Embedded always wins"],
            pictureJPEG: Data()
        ).write(to: embeddedTrackURL)
        _ = try LRCLIBClient.saveSidecarLRC("[00:02.00]Sidecar should lose", nextTo: embeddedTrackURL)

        let embeddedLoaded = await LyricsService.loadLyrics(for: embeddedTrackURL)
        #expect(embeddedLoaded.source == .embedded)
        #expect(embeddedLoaded.lines.first?.text == "Embedded always wins")
    }

    // MARK: - Session 3 (Pure Swift): Metadata Editor & Lyrics Injection

    @Test func metadataEditorFLACRoundTripAndLyricsInjection() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacMetaFLAC-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let flacURL = tempRoot.appendingPathComponent("edit_test.flac")
        let jpegData = makeTestJPEGData()
        try makeSyntheticFLACHeaderData(
            sampleRate: 48_000,
            channels: 2,
            bitDepth: 24,
            totalSamples: 48_000 * 30,
            comments: [
                "TITLE=Original Title",
                "ARTIST=Original Artist",
                "REPLAYGAIN_TRACK_GAIN=-5.20 dB"
            ],
            pictureJPEG: jpegData
        ).write(to: flacURL)

        var doc = await AudioMetadataEditor.read(from: flacURL)
        #expect(doc.canWrite)
        #expect(doc.title == "Original Title")
        #expect(doc.rawTags.contains { $0.key == "REPLAYGAIN_TRACK_GAIN" && $0.value == "-5.20 dB" })
        #expect(doc.embeddedArtworkSummary != nil)

        doc.title = "Updated Title"
        doc.genre = "Soundtrack"
        doc.composer = "A. R. Rahman"
        doc.comment = "Mastered cleanly"
        doc.lyrics = "[00:01.00]Injected FLAC lyric"
        try AudioMetadataEditor.write(doc, to: flacURL)

        let reloaded = await AudioMetadataEditor.read(from: flacURL)
        #expect(reloaded.title == "Updated Title")
        #expect(reloaded.genre == "Soundtrack")
        #expect(reloaded.composer == "A. R. Rahman")
        #expect(reloaded.comment == "Mastered cleanly")
        #expect(reloaded.lyrics == "[00:01.00]Injected FLAC lyric")
        #expect(reloaded.rawTags.contains { $0.key == "REPLAYGAIN_TRACK_GAIN" && $0.value == "-5.20 dB" })
        #expect(reloaded.embeddedArtworkSummary != nil)

        let loadedLyrics = await LyricsService.loadLyrics(for: flacURL)
        #expect(loadedLyrics.source == .embedded)
        #expect(loadedLyrics.lines.first?.text == "Injected FLAC lyric")
    }

    @Test func metadataEditorOggOpusRoundTripAndLyricsInjection() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("PowerampMacMetaOpus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let opusURL = tempRoot.appendingPathComponent("edit_test.opus")
        try makeSyntheticOpusWithAudioPages(
            preSkip: 312,
            comments: [
                "TITLE=Opus Orig",
                "ARTIST=Opus Artist",
                "R128_TRACK_GAIN=-1024"
            ],
            pictureJPEG: makeTestJPEGData(),
            paddingCommentLength: 0,
            audioPageGranules: [312 + 48_000, 312 + 96_000],
            audioPayloadBytesPerPage: 1024
        ).write(to: opusURL)

        var doc = await AudioMetadataEditor.read(from: opusURL)
        #expect(doc.canWrite)
        #expect(doc.title == "Opus Orig")
        #expect(doc.embeddedArtworkSummary != nil)

        doc.genre = "Electronic"
        doc.composer = "Test Composer"
        doc.lyrics = "[00:02.50]Injected Opus lyric"
        try AudioMetadataEditor.write(doc, to: opusURL)

        let reloaded = await AudioMetadataEditor.read(from: opusURL)
        #expect(reloaded.genre == "Electronic")
        #expect(reloaded.composer == "Test Composer")
        #expect(reloaded.lyrics == "[00:02.50]Injected Opus lyric")
        #expect(reloaded.rawTags.contains { $0.key == "R128_TRACK_GAIN" && $0.value == "-1024" })
        #expect(reloaded.embeddedArtworkSummary != nil)

        // Ensure RFC 7845 duration and audio pages remain intact after re-pagination.
        let dur = OggOpusParser.extractDuration(from: opusURL)
        #expect(dur != nil)
        #expect(abs((dur ?? 0) - 2.0) < 0.01)
    }

    // MARK: - Bit-Perfect DAC Mode Tests

    @Test func bitPerfectSelectsBestIntegerPhysicalFormat() {
        func makeRanged(
            rateMin: Double,
            rateMax: Double,
            bits: UInt32,
            isFloat: Bool,
            channels: UInt32 = 2
        ) -> AudioStreamRangedDescription {
            let flags: AudioFormatFlags = isFloat
                ? (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked)
                : (kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked)
            let asbd = AudioStreamBasicDescription(
                mSampleRate: rateMax,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: flags,
                mBytesPerPacket: (bits / 8) * channels,
                mFramesPerPacket: 1,
                mBytesPerFrame: (bits / 8) * channels,
                mChannelsPerFrame: channels,
                mBitsPerChannel: bits,
                mReserved: 0
            )
            return AudioStreamRangedDescription(
                mFormat: asbd,
                mSampleRateRange: AudioValueRange(mMinimum: rateMin, mMaximum: rateMax)
            )
        }

        let available = [
            makeRanged(rateMin: 44_100, rateMax: 192_000, bits: 32, isFloat: true),
            makeRanged(rateMin: 44_100, rateMax: 192_000, bits: 16, isFloat: false),
            makeRanged(rateMin: 44_100, rateMax: 192_000, bits: 24, isFloat: false),
            makeRanged(rateMin: 44_100, rateMax: 192_000, bits: 32, isFloat: false)
        ]

        // 16-bit/44.1 kHz track prefers 16-bit Int (smallest integer >= track depth) over float.
        let pick16 = BitPerfectDACManager.selectBestPhysicalFormat(
            forTrackRate: 44_100,
            trackBitDepth: 16,
            available: available
        )
        #expect(pick16 != nil)
        #expect(pick16?.mSampleRate == 44_100)
        #expect(pick16?.mBitsPerChannel == 16)
        #expect(pick16.map { BitPerfectDACManager.isIntegerPCM($0) } == true)

        // 24-bit/96 kHz track prefers 24-bit Int over 32-bit Int and 32-bit Float.
        let pick24 = BitPerfectDACManager.selectBestPhysicalFormat(
            forTrackRate: 96_000,
            trackBitDepth: 24,
            available: available
        )
        #expect(pick24 != nil)
        #expect(pick24?.mSampleRate == 96_000)
        #expect(pick24?.mBitsPerChannel == 24)
        #expect(pick24.map { BitPerfectDACManager.isIntegerPCM($0) } == true)

        // If only 32-bit Float exists for that sample rate, fall back cleanly to 32-bit Float.
        let floatOnly = [makeRanged(rateMin: 48_000, rateMax: 48_000, bits: 32, isFloat: true)]
        let pickFloat = BitPerfectDACManager.selectBestPhysicalFormat(
            forTrackRate: 48_000,
            trackBitDepth: 24,
            available: floatOnly
        )
        #expect(pickFloat?.mBitsPerChannel == 32)
        #expect(pickFloat.map { BitPerfectDACManager.isIntegerPCM($0) } == false)

        // Unsupported sample rate returns nil.
        #expect(BitPerfectDACManager.selectBestPhysicalFormat(
            forTrackRate: 384_000,
            trackBitDepth: 24,
            available: available
        ) == nil)
    }

    @Test func bitPerfectSampleRateExactMatchTolerance() {
        #expect(BitPerfectDACManager.isExactRateMatch(trackRate: 44_100, hardwareRate: 44_100))
        #expect(BitPerfectDACManager.isExactRateMatch(trackRate: 96_000, hardwareRate: 96_000.4))
        #expect(!BitPerfectDACManager.isExactRateMatch(trackRate: 44_100, hardwareRate: 48_000))
        #expect(!BitPerfectDACManager.isExactRateMatch(trackRate: 0, hardwareRate: 48_000))
        #expect(!BitPerfectDACManager.isExactRateMatch(trackRate: 48_000, hardwareRate: .nan))
    }

    @Test func bitPerfectFormatLabelFormatting() {
        let int24 = AudioStreamBasicDescription(
            mSampleRate: 96_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 6,
            mFramesPerPacket: 1,
            mBytesPerFrame: 6,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 24,
            mReserved: 0
        )
        let float32 = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        #expect(BitPerfectDACManager.formatBitDepthLabel(for: int24) == "24-bit Int")
        #expect(BitPerfectDACManager.formatBitDepthLabel(for: float32) == "32-bit Float")
    }

    // MARK: - Session 4: Linear-Phase FIR EQ Tests

    @Test func linearPhaseEQKernelSymmetryAndGroupDelay() {
        let params = PEQParameters(
            eqEnabled: true,
            toneEnabled: false,
            eqPreampDB: 0.0,
            bassDB: 0.0,
            trebleDB: 0.0,
            bands: [PEQBand(enabled: true, type: .peaking, freqHz: 1_000.0, gainDB: 6.0, q: 1.4)]
        )
        let kernel = LinearPhaseFIRDesigner.designKernel(parameters: params, sampleRate: 48_000.0)
        let n = kernel.filterLength
        #expect(n == LinearPhaseFIRDesigner.defaultFilterLength)
        #expect(n == 2049)
        #expect(kernel.groupDelaySamples == 1024)
        #expect(!kernel.isBypassed)
        #expect(!kernel.usesMidSide)
        #expect(kernel.tapsL.count == n)
        #expect(kernel.tapsR.count == n)

        // Exact Type I linear-phase symmetry: h[k] == h[N - 1 - k]
        for k in 0..<(n / 2) {
            #expect(abs(kernel.tapsL[k] - kernel.tapsL[n - 1 - k]) < 1e-12)
            #expect(abs(kernel.tapsR[k] - kernel.tapsR[n - 1 - k]) < 1e-12)
        }
    }

    @Test func linearPhaseEQFlatBypassIdentity() {
        let flat = PEQParameters(
            eqEnabled: true,
            toneEnabled: false,
            eqPreampDB: 0.0,
            bassDB: 0.0,
            trebleDB: 0.0,
            bands: []
        )
        let kernel = LinearPhaseFIRDesigner.designKernel(parameters: flat, sampleRate: 48_000.0)
        #expect(kernel.isBypassed)
        #expect(kernel.groupDelaySamples == 1024)
        #expect(kernel.tapsL[1024] == 1.0)
        #expect(kernel.tapsR[1024] == 1.0)
        #expect(abs(kernel.tapsL[0]) < 1e-15)
        #expect(abs(kernel.tapsL[2048]) < 1e-15)
    }

    @Test func linearPhaseEQOverlapAddStabilityAndMidSide() {
        let sr = 48_000.0
        let blockSize = 512
        let numBlocks = 12

        func runKernelTest(routing: PEQChannelRouting) -> (left: [Float], right: [Float]) {
            let params = PEQParameters(
                eqEnabled: true,
                toneEnabled: false,
                eqPreampDB: 0.0,
                bassDB: 0.0,
                trebleDB: 0.0,
                bands: [PEQBand(enabled: true, type: .peaking, freqHz: 1_000.0, gainDB: 6.0, q: 1.2, routing: routing)]
            )
            let data = LinearPhaseFIRDesigner.designKernel(parameters: params, sampleRate: sr)
            if routing == .mid || routing == .side {
                #expect(data.usesMidSide)
            }
            let kernel = LinearPhaseEQKernel()
            kernel.configure(sampleRate: sr)
            kernel.applyKernel(data, enabled: true)

            var outL = [Float]()
            var outR = [Float]()
            outL.reserveCapacity(blockSize * numBlocks)
            outR.reserveCapacity(blockSize * numBlocks)

            for b in 0..<numBlocks {
                var left = [Float](repeating: 0, count: blockSize)
                var right = [Float](repeating: 0, count: blockSize)
                for i in 0..<blockSize {
                    let t = Double(b * blockSize + i) / sr
                    let s = Float(0.25 * sin(2.0 * .pi * 1_000.0 * t))
                    left[i] = s
                    right[i] = routing == .side ? -s : s
                }
                left.withUnsafeMutableBufferPointer { lBuf in
                    right.withUnsafeMutableBufferPointer { rBuf in
                        var pair = (lBuf.baseAddress!, rBuf.baseAddress!)
                        withUnsafeMutablePointer(to: &pair) { tuplePtr in
                            tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                                kernel.processInPlace(channels: ptrs, channelCount: 2, offset: 0, frameCount: blockSize)
                            }
                        }
                    }
                }
                outL.append(contentsOf: left)
                outR.append(contentsOf: right)
            }
            return (outL, outR)
        }

        let stereo = runKernelTest(routing: .stereo)
        #expect(stereo.left.allSatisfy { $0.isFinite })
        #expect(stereo.right.allSatisfy { $0.isFinite })
        let stereoTailPeak = stereo.left.suffix(1024).map { abs($0) }.max() ?? 0.0
        #expect(stereoTailPeak > 0.35) // +6 dB boost (~2x * 0.25 = 0.5)

        let side = runKernelTest(routing: .side)
        #expect(side.left.allSatisfy { $0.isFinite })
        #expect(side.right.allSatisfy { $0.isFinite })
        let sideTailPeak = side.left.suffix(1024).map { abs($0) }.max() ?? 0.0
        #expect(sideTailPeak > 0.35)
    }
}
