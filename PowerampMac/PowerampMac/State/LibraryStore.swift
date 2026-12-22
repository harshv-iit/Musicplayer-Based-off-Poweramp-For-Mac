//
//  LibraryStore.swift
//  PowerampMac
//

import AppKit
import Foundation
import Observation
import SwiftData
import SwiftUI

@MainActor
@Observable
final class LibraryStore {
    let modelContainer: ModelContainer
    let scanner: LibraryScanner

    private(set) var rootFolders: [FolderSummary] = []
    private(set) var allTracks: [TrackItem] = []
    private(set) var playlists: [PlaylistItem] = []
    private(set) var scanProgress: ScanProgress = .idle
    private(set) var isLoadingLibrary: Bool = false

    var selectedTab: LibraryTab = .folderHierarchy
    var pendingNewPlaylistTracks: [TrackItem]?
    var searchText: String = "" {
        didSet { rebuildDerivedCollections() }
    }
    var sortOrder: TrackSortOrder = .title {
        didSet { rebuildDerivedCollections() }
    }
    var sortAscending: Bool = true {
        didSet { rebuildDerivedCollections() }
    }
    var collectionSortOrder: CollectionSortOrder = .name {
        didSet { rebuildDerivedCollections() }
    }
    var collectionSortAscending: Bool = true {
        didSet { rebuildDerivedCollections() }
    }
    var libraryZoomScale: CGFloat = 1.0 {
        didSet {
            let clamped = min(2.75, max(0.75, libraryZoomScale))
            if clamped != libraryZoomScale {
                libraryZoomScale = clamped
                return
            }
            UserDefaults.standard.set(Double(clamped), forKey: Self.zoomScaleKey)
        }
    }

    var presentationMode: LibraryPresentationMode {
        LibraryPresentationMode.fromZoomScale(libraryZoomScale)
    }

    func setPresentationMode(_ mode: LibraryPresentationMode) {
        libraryZoomScale = mode.defaultZoomScale
    }

    // Derived collections for instant UI rendering
    private(set) var folderHierarchyRoots: [FolderNode] = []
    private(set) var flatFolders: [FlatFolderGroup] = []
    private(set) var albums: [AlbumGroup] = []
    private(set) var artists: [ArtistGroup] = []
    private(set) var filteredSongs: [TrackItem] = []

    private var tracksByPath: [String: TrackItem] = [:]
    private var activeRootURLs: [URL] = []

    private static let zoomScaleKey = "PowerampMac.libraryZoomScale"

    init(modelContainer: ModelContainer) {
        self.modelContainer = modelContainer
        self.scanner = LibraryScanner(modelContainer: modelContainer)
        let savedZoom = UserDefaults.standard.double(forKey: Self.zoomScaleKey)
        if savedZoom >= 0.75 && savedZoom <= 2.75 {
            self.libraryZoomScale = CGFloat(savedZoom)
        }
    }

    private static let metadataParserVersion = 3
    private static let metadataParserVersionKey = "PowerampMac.metadataParserVersion"

    func bootstrap() async {
        isLoadingLibrary = true
        resolveSavedFolders()
        loadPlaylists()
        await reloadTracksFromDatabase()
        isLoadingLibrary = false
        if !activeRootURLs.isEmpty {
            let savedVersion = UserDefaults.standard.integer(forKey: Self.metadataParserVersionKey)
            let needsUpgradeRescan = savedVersion < Self.metadataParserVersion
            await scanFolders(activeRootURLs, forceFullRescan: needsUpgradeRescan)
            if needsUpgradeRescan {
                UserDefaults.standard.set(Self.metadataParserVersion, forKey: Self.metadataParserVersionKey)
            }
        }
    }

    func presentAddFolderPanel() {
        let panel = NSOpenPanel()
        panel.title = "Add Music Folders"
        panel.message = "Select root music folders to index (FLAC, ALAC, OPUS, MP3, WAV)."
        panel.prompt = "Add Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false

        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        guard !urls.isEmpty else { return }

        Task {
            await addFolders(urls)
        }
    }

    func addFolders(_ urls: [URL]) async {
        let context = modelContainer.mainContext
        var newlyAddedURLs: [URL] = []

        for rawURL in urls {
            let url = rawURL.standardizedFileURL
            BookmarkManager.shared.registerDirectAccess(for: url)
            guard let bookmarkData = try? BookmarkManager.shared.createBookmark(for: url) else {
                continue
            }

            let path = url.path
            let existing = (try? context.fetch(FetchDescriptor<LibraryFolder>(
                predicate: #Predicate { $0.path == path }
            )))?.first

            if let existing {
                existing.bookmarkData = bookmarkData
                existing.displayName = url.lastPathComponent
            } else {
                let folder = LibraryFolder(
                    path: path,
                    displayName: url.lastPathComponent,
                    bookmarkData: bookmarkData
                )
                context.insert(folder)
            }
            newlyAddedURLs.append(url)
        }

        try? context.save()
        resolveSavedFolders()
        if !newlyAddedURLs.isEmpty {
            scanProgress = ScanProgress(totalFilesFound: 0, processedFiles: 0, currentFileName: "Discovering audio files...", isScanning: true)
            await scanFolders(newlyAddedURLs)
        }
    }

    func removeFolder(path: String) async {
        let stdPath = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        BookmarkManager.shared.stopAccessing(path: stdPath)

        let context = modelContainer.mainContext
        if let folders = try? context.fetch(FetchDescriptor<LibraryFolder>(
            predicate: #Predicate { $0.path == stdPath }
        )) {
            for folder in folders {
                context.delete(folder)
            }
            try? context.save()
        }

        await scanner.removeTracks(forRootPath: stdPath)
        resolveSavedFolders()
        await reloadTracksFromDatabase()
    }

    func rescanAll(force: Bool = false) async {
        resolveSavedFolders()
        guard !activeRootURLs.isEmpty else { return }
        await scanFolders(activeRootURLs, forceFullRescan: force)
    }

    func reloadTracksFromDatabase() async {
        let snapshots = await scanner.fetchAllTrackSnapshots()
        self.allTracks = snapshots
        refreshFolderSummaries()
        rebuildDerivedCollections()
    }

    // MARK: - Private Folder Resolution & Scanning

    private func resolveSavedFolders() {
        let context = modelContainer.mainContext
        let saved = (try? context.fetch(FetchDescriptor<LibraryFolder>(
            sortBy: [SortDescriptor(\.dateAdded)]
        ))) ?? []

        var urls: [URL] = []
        var summaries: [FolderSummary] = []

        for folder in saved {
            if let resolved = BookmarkManager.shared.resolveAndStartAccess(
                bookmarkData: folder.bookmarkData,
                fallbackPath: folder.path
            ) {
                if let refreshed = resolved.refreshedBookmark {
                    folder.bookmarkData = refreshed
                }
                let accessible = FileManager.default.fileExists(atPath: resolved.url.path)
                if accessible {
                    urls.append(resolved.url)
                }
                summaries.append(FolderSummary(
                    path: folder.path,
                    displayName: folder.displayName,
                    trackCount: folder.trackCount,
                    lastScanned: folder.lastScanned,
                    isAccessible: accessible
                ))
            } else {
                summaries.append(FolderSummary(
                    path: folder.path,
                    displayName: folder.displayName,
                    trackCount: folder.trackCount,
                    lastScanned: folder.lastScanned,
                    isAccessible: false
                ))
            }
        }

        try? context.save()
        self.activeRootURLs = urls
        self.rootFolders = summaries
    }

    private func refreshFolderSummaries() {
        let context = modelContainer.mainContext
        let saved = (try? context.fetch(FetchDescriptor<LibraryFolder>(
            sortBy: [SortDescriptor(\.dateAdded)]
        ))) ?? []

        self.rootFolders = saved.map { folder in
            FolderSummary(
                path: folder.path,
                displayName: folder.displayName,
                trackCount: folder.trackCount,
                lastScanned: folder.lastScanned,
                isAccessible: FileManager.default.fileExists(atPath: folder.path)
            )
        }
    }

    private func scanFolders(_ urls: [URL], forceFullRescan: Bool = false) async {
        guard !urls.isEmpty else { return }
        scanProgress = ScanProgress(totalFilesFound: 0, processedFiles: 0, currentFileName: "Discovering audio files...", isScanning: true)
        await scanner.scanFolders(urls, forceFullRescan: forceFullRescan) { [weak self] progress in
            guard progress.isScanning else { return }
            Task { @MainActor [weak self] in
                self?.scanProgress = progress
            }
        }
        await reloadTracksFromDatabase()
        scanProgress = .idle
    }

    // MARK: - In-App Playlists (SwiftData only, nothing written to user music folders)

    func loadPlaylists() {
        let context = modelContainer.mainContext
        let descriptor = FetchDescriptor<PlaylistRecord>(
            sortBy: [SortDescriptor(\.dateModified, order: .reverse)]
        )
        let records = (try? context.fetch(descriptor)) ?? []
        self.playlists = records.map(PlaylistItem.init(record:))
    }

    @discardableResult
    func createPlaylist(name: String, initialTracks: [TrackItem] = []) -> PlaylistItem? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var seen = Set<String>()
        let uniquePaths = initialTracks.compactMap { track -> String? in
            guard seen.insert(track.filePath).inserted else { return nil }
            return track.filePath
        }

        let context = modelContainer.mainContext
        let record = PlaylistRecord(name: trimmed, trackPaths: uniquePaths)
        context.insert(record)
        try? context.save()
        loadPlaylists()
        return PlaylistItem(record: record)
    }

    func renamePlaylist(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let context = modelContainer.mainContext
        let descriptor = FetchDescriptor<PlaylistRecord>(predicate: #Predicate { $0.id == id })
        if let record = try? context.fetch(descriptor).first {
            record.name = trimmed
            record.dateModified = .now
            try? context.save()
            loadPlaylists()
        }
    }

    func deletePlaylist(id: UUID) {
        let context = modelContainer.mainContext
        let descriptor = FetchDescriptor<PlaylistRecord>(predicate: #Predicate { $0.id == id })
        if let record = try? context.fetch(descriptor).first {
            context.delete(record)
            try? context.save()
            loadPlaylists()
        }
    }

    func addTracks(_ tracks: [TrackItem], toPlaylist id: UUID) {
        guard !tracks.isEmpty else { return }
        let context = modelContainer.mainContext
        let descriptor = FetchDescriptor<PlaylistRecord>(predicate: #Predicate { $0.id == id })
        guard let record = try? context.fetch(descriptor).first else { return }

        var existing = record.trackPaths
        var existingSet = Set(existing)
        for track in tracks {
            if existingSet.insert(track.filePath).inserted {
                existing.append(track.filePath)
            }
        }
        record.trackPaths = existing
        try? context.save()
        loadPlaylists()
    }

    func removeTrack(at index: Int, fromPlaylist id: UUID) {
        let context = modelContainer.mainContext
        let descriptor = FetchDescriptor<PlaylistRecord>(predicate: #Predicate { $0.id == id })
        guard let record = try? context.fetch(descriptor).first else { return }

        var paths = record.trackPaths
        guard paths.indices.contains(index) else { return }
        paths.remove(at: index)
        record.trackPaths = paths
        try? context.save()
        loadPlaylists()
    }

    func moveTracks(inPlaylist id: UUID, from source: IndexSet, to destination: Int) {
        let context = modelContainer.mainContext
        let descriptor = FetchDescriptor<PlaylistRecord>(predicate: #Predicate { $0.id == id })
        guard let record = try? context.fetch(descriptor).first else { return }

        var paths = record.trackPaths
        paths.move(fromOffsets: source, toOffset: destination)
        record.trackPaths = paths
        try? context.save()
        loadPlaylists()
    }

    func tracks(for playlist: PlaylistItem) -> [TrackItem] {
        playlist.trackPaths.compactMap { tracksByPath[$0] }
    }

    func promptCreatePlaylist(with tracks: [TrackItem] = []) {
        pendingNewPlaylistTracks = tracks
    }

    // MARK: - Derived Views (Folder Hierarchy, Flat Folders, Albums, Artists, Songs)

    private func rebuildDerivedCollections() {
        var map: [String: TrackItem] = [:]
        map.reserveCapacity(allTracks.count)
        for track in allTracks {
            map[track.filePath] = track
        }
        tracksByPath = map
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let baseTracks: [TrackItem]
        if query.isEmpty {
            baseTracks = allTracks
        } else {
            baseTracks = allTracks.filter {
                $0.title.localizedCaseInsensitiveContains(query)
                    || $0.artist.localizedCaseInsensitiveContains(query)
                    || $0.album.localizedCaseInsensitiveContains(query)
                    || $0.folderName.localizedCaseInsensitiveContains(query)
                    || $0.fileName.localizedCaseInsensitiveContains(query)
            }
        }

        filteredSongs = Self.sortTracks(baseTracks, order: sortOrder, ascending: sortAscending)
        folderHierarchyRoots = Self.buildFolderHierarchy(
            roots: rootFolders,
            tracks: baseTracks,
            trackOrder: sortOrder,
            trackAscending: sortAscending,
            collectionOrder: collectionSortOrder,
            collectionAscending: collectionSortAscending
        )
        flatFolders = Self.buildFlatFolders(
            tracks: baseTracks,
            trackOrder: sortOrder,
            trackAscending: sortAscending,
            collectionOrder: collectionSortOrder,
            collectionAscending: collectionSortAscending
        )
        albums = Self.buildAlbums(
            tracks: baseTracks,
            trackOrder: sortOrder,
            trackAscending: sortAscending,
            collectionOrder: collectionSortOrder,
            collectionAscending: collectionSortAscending
        )
        artists = Self.buildArtists(
            albums: albums,
            tracks: baseTracks,
            trackOrder: sortOrder,
            trackAscending: sortAscending,
            collectionOrder: collectionSortOrder,
            collectionAscending: collectionSortAscending
        )
    }

    func collectAllTracks(in node: FolderNode) -> [TrackItem] {
        var result = node.directTracks
        for child in node.subfolders {
            result.append(contentsOf: collectAllTracks(in: child))
        }
        return result
    }

    func sortedPlaylists(_ items: [PlaylistItem]) -> [PlaylistItem] {
        let sorted = items.sorted { lhs, rhs in
            switch collectionSortOrder {
            case .name:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .trackCount:
                if lhs.trackPaths.count != rhs.trackPaths.count {
                    return lhs.trackPaths.count < rhs.trackPaths.count
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .dateModified:
                if lhs.dateModified != rhs.dateModified {
                    return lhs.dateModified < rhs.dateModified
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
        return collectionSortAscending ? sorted : sorted.reversed()
    }

    static func sortTracks(_ tracks: [TrackItem], order: TrackSortOrder, ascending: Bool) -> [TrackItem] {
        let sorted = tracks.sorted { lhs, rhs in
            switch order {
            case .trackNumber:
                if lhs.album != rhs.album {
                    return lhs.album.localizedStandardCompare(rhs.album) == .orderedAscending
                }
                if lhs.discNumber != rhs.discNumber {
                    return lhs.discNumber < rhs.discNumber
                }
                if lhs.trackNumber != rhs.trackNumber {
                    if lhs.trackNumber == 0 { return false }
                    if rhs.trackNumber == 0 { return true }
                    return lhs.trackNumber < rhs.trackNumber
                }
                return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
            case .title:
                let cmp = lhs.title.localizedStandardCompare(rhs.title)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
            case .fileName:
                return lhs.fileName.localizedStandardCompare(rhs.fileName) == .orderedAscending
            case .artist:
                let cmp = lhs.effectiveArtist.localizedStandardCompare(rhs.effectiveArtist)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            case .album:
                let cmp = lhs.effectiveAlbum.localizedStandardCompare(rhs.effectiveAlbum)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            case .duration:
                if abs(lhs.duration - rhs.duration) > 0.01 {
                    return lhs.duration < rhs.duration
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            case .dateModified:
                if lhs.modificationDate != rhs.modificationDate {
                    return lhs.modificationDate < rhs.modificationDate
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            case .sampleRate:
                let lScore = lhs.sampleRateHz * max(1, lhs.bitDepth)
                let rScore = rhs.sampleRateHz * max(1, rhs.bitDepth)
                if lScore != rScore { return lScore < rScore }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
        return ascending ? sorted : sorted.reversed()
    }

    private static func buildFolderHierarchy(
        roots: [FolderSummary],
        tracks: [TrackItem],
        trackOrder: TrackSortOrder,
        trackAscending: Bool,
        collectionOrder: CollectionSortOrder,
        collectionAscending: Bool
    ) -> [FolderNode] {
        final class MutableNode {
            let name: String
            let fullPath: String
            let rootPath: String
            let relativePath: String
            var children: [String: MutableNode] = [:]
            var directTracks: [TrackItem] = []

            init(name: String, fullPath: String, rootPath: String, relativePath: String) {
                self.name = name
                self.fullPath = fullPath
                self.rootPath = rootPath
                self.relativePath = relativePath
            }

            func freeze(
                trackOrder: TrackSortOrder,
                trackAscending: Bool,
                collectionOrder: CollectionSortOrder,
                collectionAscending: Bool
            ) -> FolderNode {
                let sortedTracks = LibraryStore.sortTracks(directTracks, order: trackOrder, ascending: trackAscending)
                let rawChildren = children.values.map {
                    $0.freeze(
                        trackOrder: trackOrder,
                        trackAscending: trackAscending,
                        collectionOrder: collectionOrder,
                        collectionAscending: collectionAscending
                    )
                }
                let sortedChildren = rawChildren.sorted { lhs, rhs in
                    let asc: Bool
                    switch collectionOrder {
                    case .name:
                        asc = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                    case .trackCount:
                        if lhs.totalTrackCount != rhs.totalTrackCount {
                            asc = lhs.totalTrackCount < rhs.totalTrackCount
                        } else {
                            asc = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                        }
                    case .dateModified:
                        if lhs.latestModificationDate != rhs.latestModificationDate {
                            asc = lhs.latestModificationDate < rhs.latestModificationDate
                        } else {
                            asc = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                        }
                    }
                    return collectionAscending ? asc : !asc
                }

                let total = sortedTracks.count + sortedChildren.reduce(0) { $0 + $1.totalTrackCount }
                let art = sortedTracks.compactMap(\.artworkKey).first
                    ?? sortedChildren.compactMap(\.representativeArtworkKey).first
                let latestMod = max(
                    sortedTracks.map(\.modificationDate).max() ?? .distantPast,
                    sortedChildren.map(\.latestModificationDate).max() ?? .distantPast
                )

                return FolderNode(
                    id: fullPath,
                    name: name,
                    fullPath: fullPath,
                    rootPath: rootPath,
                    relativePath: relativePath,
                    subfolders: sortedChildren,
                    directTracks: sortedTracks,
                    totalTrackCount: total,
                    representativeArtworkKey: art,
                    latestModificationDate: latestMod
                )
            }
        }

        var rootNodes: [String: MutableNode] = [:]
        for root in roots {
            let stdRootPath = URL(fileURLWithPath: root.path, isDirectory: true).standardizedFileURL.path
            rootNodes[stdRootPath] = MutableNode(
                name: root.displayName,
                fullPath: stdRootPath,
                rootPath: stdRootPath,
                relativePath: ""
            )
        }

        for track in tracks {
            let stdTrackRoot = URL(fileURLWithPath: track.folderRootPath, isDirectory: true).standardizedFileURL.path
            let rootNode: MutableNode
            if let existing = rootNodes[stdTrackRoot] {
                rootNode = existing
            } else {
                let name = URL(fileURLWithPath: stdTrackRoot).lastPathComponent
                let created = MutableNode(
                    name: name,
                    fullPath: stdTrackRoot,
                    rootPath: stdTrackRoot,
                    relativePath: ""
                )
                rootNodes[stdTrackRoot] = created
                rootNode = created
            }

            if track.relativeFolderPath.isEmpty {
                rootNode.directTracks.append(track)
            } else {
                let segments = track.relativeFolderPath.split(separator: "/").map(String.init)
                var current = rootNode
                var builtRel = ""
                var builtFull = track.folderRootPath

                for segment in segments {
                    builtRel = builtRel.isEmpty ? segment : "\(builtRel)/\(segment)"
                    builtFull = (builtFull as NSString).appendingPathComponent(segment)
                    if let child = current.children[segment] {
                        current = child
                    } else {
                        let child = MutableNode(
                            name: segment,
                            fullPath: builtFull,
                            rootPath: track.folderRootPath,
                            relativePath: builtRel
                        )
                        current.children[segment] = child
                        current = child
                    }
                }
                current.directTracks.append(track)
            }
        }

        return rootNodes.values
            .map {
                $0.freeze(
                    trackOrder: trackOrder,
                    trackAscending: trackAscending,
                    collectionOrder: collectionOrder,
                    collectionAscending: collectionAscending
                )
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func buildFlatFolders(
        tracks: [TrackItem],
        trackOrder: TrackSortOrder,
        trackAscending: Bool,
        collectionOrder: CollectionSortOrder,
        collectionAscending: Bool
    ) -> [FlatFolderGroup] {
        var grouped: [String: [TrackItem]] = [:]
        for track in tracks {
            let folderPath = (track.filePath as NSString).deletingLastPathComponent
            grouped[folderPath, default: []].append(track)
        }

        let groups = grouped.map { folderPath, items in
            let sorted = sortTracks(items, order: trackOrder, ascending: trackAscending)
            let url = URL(fileURLWithPath: folderPath)
            let folderName = url.lastPathComponent
            let parentHint = url.deletingLastPathComponent().lastPathComponent
            let art = sorted.compactMap(\.artworkKey).first
            let latestMod = sorted.map(\.modificationDate).max() ?? .distantPast
            return FlatFolderGroup(
                folderPath: folderPath,
                folderName: folderName,
                parentHint: parentHint,
                tracks: sorted,
                artworkKey: art,
                latestModificationDate: latestMod
            )
        }

        let sortedGroups = groups.sorted { lhs, rhs in
            switch collectionOrder {
            case .name:
                return lhs.folderName.localizedStandardCompare(rhs.folderName) == .orderedAscending
            case .trackCount:
                if lhs.tracks.count != rhs.tracks.count {
                    return lhs.tracks.count < rhs.tracks.count
                }
                return lhs.folderName.localizedStandardCompare(rhs.folderName) == .orderedAscending
            case .dateModified:
                if lhs.latestModificationDate != rhs.latestModificationDate {
                    return lhs.latestModificationDate < rhs.latestModificationDate
                }
                return lhs.folderName.localizedStandardCompare(rhs.folderName) == .orderedAscending
            }
        }
        return collectionAscending ? sortedGroups : sortedGroups.reversed()
    }

    private static func buildAlbums(
        tracks: [TrackItem],
        trackOrder: TrackSortOrder,
        trackAscending: Bool,
        collectionOrder: CollectionSortOrder,
        collectionAscending: Bool
    ) -> [AlbumGroup] {
        var grouped: [String: [TrackItem]] = [:]
        for track in tracks {
            let key = "\(track.effectiveAlbumArtist.lowercased())::\(track.effectiveAlbum.lowercased())"
            grouped[key, default: []].append(track)
        }

        let groups = grouped.values.map { items in
            let sorted = sortTracks(items, order: trackOrder, ascending: trackAscending)
            let rep = sorted[0]
            let year = sorted.map(\.year).first(where: { $0 > 0 }) ?? 0
            let art = sorted.compactMap(\.artworkKey).first
            let color = sorted.compactMap(\.dominantColorHex).first
            return AlbumGroup(
                title: rep.effectiveAlbum,
                albumArtist: rep.effectiveAlbumArtist,
                year: year,
                tracks: sorted,
                artworkKey: art,
                dominantColorHex: color
            )
        }

        let sortedGroups = groups.sorted { lhs, rhs in
            switch collectionOrder {
            case .name:
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            case .trackCount:
                if lhs.tracks.count != rhs.tracks.count {
                    return lhs.tracks.count < rhs.tracks.count
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            case .dateModified:
                let lDate = lhs.tracks.map(\.modificationDate).max() ?? .distantPast
                let rDate = rhs.tracks.map(\.modificationDate).max() ?? .distantPast
                if lDate != rDate { return lDate < rDate }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
        return collectionAscending ? sortedGroups : sortedGroups.reversed()
    }

    private static func buildArtists(
        albums: [AlbumGroup],
        tracks: [TrackItem],
        trackOrder: TrackSortOrder,
        trackAscending: Bool,
        collectionOrder: CollectionSortOrder,
        collectionAscending: Bool
    ) -> [ArtistGroup] {
        var tracksByArtist: [String: [TrackItem]] = [:]
        var displayNameByKey: [String: String] = [:]

        for track in tracks {
            let artistName = track.effectiveAlbumArtist
            let key = artistName.lowercased()
            displayNameByKey[key] = displayNameByKey[key] ?? artistName
            tracksByArtist[key, default: []].append(track)
        }

        var albumsByArtist: [String: [AlbumGroup]] = [:]
        for album in albums {
            albumsByArtist[album.albumArtist.lowercased(), default: []].append(album)
        }

        let groups = tracksByArtist.map { key, artistTracks in
            let name = displayNameByKey[key] ?? "Unknown Artist"
            let artistAlbums = albumsByArtist[key] ?? []
            let art = artistAlbums.compactMap(\.artworkKey).first ?? artistTracks.compactMap(\.artworkKey).first
            return ArtistGroup(
                name: name,
                albums: artistAlbums,
                tracks: sortTracks(artistTracks, order: trackOrder, ascending: trackAscending),
                artworkKey: art
            )
        }

        let sortedGroups = groups.sorted { lhs, rhs in
            switch collectionOrder {
            case .name:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .trackCount:
                if lhs.tracks.count != rhs.tracks.count {
                    return lhs.tracks.count < rhs.tracks.count
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .dateModified:
                let lDate = lhs.tracks.map(\.modificationDate).max() ?? .distantPast
                let rDate = rhs.tracks.map(\.modificationDate).max() ?? .distantPast
                if lDate != rDate { return lDate < rDate }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
        return collectionAscending ? sortedGroups : sortedGroups.reversed()
    }
}
