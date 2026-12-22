//
//  LibraryScanner.swift
//  PowerampMac
//

import Foundation
import SwiftData

@ModelActor
actor LibraryScanner {
    func scanFolders(
        _ rootURLs: [URL],
        forceFullRescan: Bool = false,
        onProgress: @Sendable (ScanProgress) -> Void
    ) async {
        let stdRoots = rootURLs.map { $0.standardizedFileURL }

        onProgress(ScanProgress(totalFilesFound: 0, processedFiles: 0, currentFileName: "Discovering audio files...", isScanning: true))

        // 1. Discover audio files across all root folders
        var discovered: [(url: URL, rootPath: String, modDate: Date)] = []
        for root in stdRoots {
            guard FileManager.default.fileExists(atPath: root.path) else { continue }
            let files = discoverAudioFiles(in: root)
            for file in files {
                discovered.append((file.url, root.path, file.modDate))
            }
        }

        let totalCount = discovered.count
        onProgress(ScanProgress(totalFilesFound: totalCount, processedFiles: 0, currentFileName: "Indexing library...", isScanning: true))

        // 2. Load existing tracks for incremental comparison & stale removal
        let existingRecords = (try? modelContext.fetch(FetchDescriptor<TrackRecord>())) ?? []
        var existingByPath: [String: TrackRecord] = [:]
        existingByPath.reserveCapacity(existingRecords.count)
        for record in existingRecords {
            existingByPath[record.filePath] = record
        }

        let discoveredPaths = Set(discovered.map { $0.url.standardizedFileURL.path })
        let activeRootPaths = Set(stdRoots.map(\.path))

        // Remove records whose root folder is active and file no longer exists
        for record in existingRecords {
            if activeRootPaths.contains(record.folderRootPath) && !discoveredPaths.contains(record.filePath) {
                modelContext.delete(record)
            } else if !activeRootPaths.contains(record.folderRootPath) {
                // Keep only if root folder still exists in LibraryFolder
            }
        }

        // Filter to new or modified files
        var pendingFiles: [(url: URL, rootPath: String)] = []
        var processed = 0

        for item in discovered {
            let path = item.url.standardizedFileURL.path
            let needsOpusArtRepair = {
                guard let existing = existingByPath[path] else { return false }
                let ext = item.url.pathExtension.lowercased()
                return (ext == "opus" || ext == "ogg" || ext == "oga") && existing.artworkKey == nil
            }()

            let needsMissingArtRepair = {
                guard let existing = existingByPath[path], let key = existing.artworkKey else { return false }
                return !ArtworkCache.shared.cachedArtworkExists(forKey: key)
            }()

            if !forceFullRescan,
               !needsOpusArtRepair,
               !needsMissingArtRepair,
               let existing = existingByPath[path],
               abs(existing.modificationDate.timeIntervalSince(item.modDate)) < 1.0 {
                processed += 1
            } else {
                pendingFiles.append((item.url, item.rootPath))
            }
        }

        onProgress(ScanProgress(totalFilesFound: totalCount, processedFiles: processed, currentFileName: "", isScanning: true))

        // 3. Extract metadata asynchronously in bounded concurrent batches
        let maxConcurrency = 6
        var unsavedCount = 0

        await withTaskGroup(of: ExtractedTrackMetadata.self) { group in
            var index = 0

            while index < min(maxConcurrency, pendingFiles.count) {
                let entry = pendingFiles[index]
                index += 1
                group.addTask {
                    await AudioMetadataExtractor.extractMetadata(for: entry.url, rootFolderPath: entry.rootPath)
                }
            }

            while let meta = await group.next() {
                upsertRecord(from: meta, existingByPath: &existingByPath)
                processed += 1
                unsavedCount += 1

                if unsavedCount >= 40 {
                    try? modelContext.save()
                    unsavedCount = 0
                }

                onProgress(ScanProgress(
                    totalFilesFound: totalCount,
                    processedFiles: processed,
                    currentFileName: meta.fileName,
                    isScanning: true
                ))

                if index < pendingFiles.count {
                    let nextEntry = pendingFiles[index]
                    index += 1
                    group.addTask {
                        await AudioMetadataExtractor.extractMetadata(for: nextEntry.url, rootFolderPath: nextEntry.rootPath)
                    }
                }
            }
        }

        // 4. Update folder track counts & scan timestamps
        let allFolders = (try? modelContext.fetch(FetchDescriptor<LibraryFolder>())) ?? []
        let allTracks = (try? modelContext.fetch(FetchDescriptor<TrackRecord>())) ?? []
        var countByRoot: [String: Int] = [:]
        for track in allTracks {
            countByRoot[track.folderRootPath, default: 0] += 1
        }
        for folder in allFolders {
            folder.trackCount = countByRoot[folder.path] ?? 0
            if activeRootPaths.contains(folder.path) {
                folder.lastScanned = .now
            }
        }

        try? modelContext.save()
        onProgress(.idle)
    }

    func removeTracks(forRootPath rootPath: String) {
        let stdPath = URL(fileURLWithPath: rootPath, isDirectory: true).standardizedFileURL.path
        let descriptor = FetchDescriptor<TrackRecord>(
            predicate: #Predicate { $0.folderRootPath == stdPath }
        )
        if let tracks = try? modelContext.fetch(descriptor) {
            for track in tracks {
                modelContext.delete(track)
            }
        }
        try? modelContext.save()
    }

    func saveWaveformPeaks(filePath: String, data: Data) {
        let descriptor = FetchDescriptor<TrackRecord>(
            predicate: #Predicate { $0.filePath == filePath }
        )
        if let record = try? modelContext.fetch(descriptor).first {
            record.waveformPeaksData = data
            try? modelContext.save()
        }
    }

    func fetchAllTrackSnapshots() -> [TrackItem] {
        let records = (try? modelContext.fetch(FetchDescriptor<TrackRecord>())) ?? []
        return records.map(TrackItem.init(record:))
    }

    // MARK: - Private Helpers

    private func upsertRecord(from meta: ExtractedTrackMetadata, existingByPath: inout [String: TrackRecord]) {
        if let existing = existingByPath[meta.filePath] {
            existing.folderRootPath = meta.folderRootPath
            existing.relativeFolderPath = meta.relativeFolderPath
            existing.folderName = meta.folderName
            existing.fileName = meta.fileName
            existing.title = meta.title
            existing.artist = meta.artist
            existing.album = meta.album
            existing.albumArtist = meta.albumArtist
            existing.trackNumber = meta.trackNumber
            existing.discNumber = meta.discNumber
            existing.year = meta.year
            existing.duration = meta.duration
            existing.codec = meta.codec
            existing.sampleRateHz = meta.sampleRateHz
            existing.bitDepth = meta.bitDepth
            existing.bitrateKbps = meta.bitrateKbps
            existing.channelCount = meta.channelCount
            existing.fileSizeBytes = meta.fileSizeBytes
            existing.modificationDate = meta.modificationDate
            existing.artworkKey = meta.artworkKey
            existing.dominantColorHex = meta.dominantColorHex
            existing.secondaryColorHex = meta.secondaryColorHex
        } else {
            let record = TrackRecord(
                filePath: meta.filePath,
                folderRootPath: meta.folderRootPath,
                relativeFolderPath: meta.relativeFolderPath,
                folderName: meta.folderName,
                fileName: meta.fileName,
                title: meta.title,
                artist: meta.artist,
                album: meta.album,
                albumArtist: meta.albumArtist,
                trackNumber: meta.trackNumber,
                discNumber: meta.discNumber,
                year: meta.year,
                duration: meta.duration,
                codec: meta.codec,
                sampleRateHz: meta.sampleRateHz,
                bitDepth: meta.bitDepth,
                bitrateKbps: meta.bitrateKbps,
                channelCount: meta.channelCount,
                fileSizeBytes: meta.fileSizeBytes,
                modificationDate: meta.modificationDate,
                artworkKey: meta.artworkKey,
                dominantColorHex: meta.dominantColorHex,
                secondaryColorHex: meta.secondaryColorHex
            )
            modelContext.insert(record)
            existingByPath[meta.filePath] = record
        }
    }

    private func discoverAudioFiles(in rootURL: URL) -> [(url: URL, modDate: Date)] {
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var results: [(url: URL, modDate: Date)] = []
        for case let fileURL as URL in enumerator {
            let ext = fileURL.pathExtension.lowercased()
            guard AudioFormatFormatter.supportedExtensions.contains(ext) else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values?.isRegularFile == true else { continue }
            results.append((fileURL.standardizedFileURL, values?.contentModificationDate ?? .distantPast))
        }
        return results
    }
}
