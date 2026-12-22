//
//  LRCLIBClient.swift
//  PowerampMac
//
//  Lightweight pure-Swift client for LRCLIB (https://lrclib.net) online synced lyrics.
//  Zero external dependencies. Keeps local embedded/sidecar priority strictly intact.
//

import Foundation

nonisolated struct LRCLIBRecord: Codable, Equatable, Identifiable, Sendable {
    let id: Int
    let trackName: String
    let artistName: String
    let albumName: String?
    let duration: Double?
    let instrumental: Bool?
    let syncedLyrics: String?
    let plainLyrics: String?

    var hasSyncedLyrics: Bool {
        guard let text = syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !text.isEmpty
    }

    var hasPlainLyrics: Bool {
        guard let text = plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !text.isEmpty
    }

    var hasAnyLyrics: Bool {
        hasSyncedLyrics || hasPlainLyrics
    }

    var preferredLyricsText: String? {
        if hasSyncedLyrics { return syncedLyrics }
        if hasPlainLyrics { return plainLyrics }
        return nil
    }

    func durationDelta(from targetSeconds: Double?) -> Double? {
        guard let duration, let targetSeconds, duration > 0, targetSeconds > 0 else {
            return nil
        }
        return abs(duration - targetSeconds)
    }

    var formattedDuration: String? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        return AudioFormatFormatter.durationString(seconds: duration)
    }
}

nonisolated enum LRCLIBError: LocalizedError, Sendable {
    case invalidURL
    case badHTTPStatus(Int)
    case emptyLyrics
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            "Could not build LRCLIB request URL."
        case .badHTTPStatus(let code):
            "LRCLIB returned HTTP \(code)."
        case .emptyLyrics:
            "The selected LRCLIB entry does not contain lyrics text."
        case .writeFailed(let detail):
            "Could not save sidecar .lrc file: \(detail)"
        }
    }
}

nonisolated enum LRCLIBClient {
    static let baseURLString = "https://lrclib.net/api"
    static let userAgent = "PowerampMac/1.0 (macOS Audio Player)"

    static func buildGetURL(
        trackName: String,
        artistName: String,
        albumName: String? = nil,
        durationSeconds: Double? = nil
    ) -> URL? {
        var components = URLComponents(string: "\(baseURLString)/get")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "track_name", value: trackName),
            URLQueryItem(name: "artist_name", value: artistName)
        ]
        if let album = albumName?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: album))
        }
        if let durationSeconds, durationSeconds.isFinite, durationSeconds > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(durationSeconds.rounded()))))
        }
        components?.queryItems = items
        return components?.url
    }

    static func buildSearchURL(
        query: String? = nil,
        trackName: String? = nil,
        artistName: String? = nil,
        albumName: String? = nil
    ) -> URL? {
        var components = URLComponents(string: "\(baseURLString)/search")
        var items: [URLQueryItem] = []

        if let q = query?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            items.append(URLQueryItem(name: "q", value: q))
        } else {
            if let track = trackName?.trimmingCharacters(in: .whitespacesAndNewlines), !track.isEmpty {
                items.append(URLQueryItem(name: "track_name", value: track))
            }
            if let artist = artistName?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty {
                items.append(URLQueryItem(name: "artist_name", value: artist))
            }
            if let album = albumName?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
                items.append(URLQueryItem(name: "album_name", value: album))
            }
        }

        guard !items.isEmpty else { return nil }
        components?.queryItems = items
        return components?.url
    }

    static func rankCandidates(_ records: [LRCLIBRecord], targetDuration: Double?) -> [LRCLIBRecord] {
        var seenIDs = Set<Int>()
        let unique = records.filter { record in
            guard record.hasAnyLyrics else { return false }
            return seenIDs.insert(record.id).inserted
        }
        return unique.sorted { lhs, rhs in
            if lhs.hasSyncedLyrics != rhs.hasSyncedLyrics {
                return lhs.hasSyncedLyrics && !rhs.hasSyncedLyrics
            }
            let dL = lhs.durationDelta(from: targetDuration) ?? .infinity
            let dR = rhs.durationDelta(from: targetDuration) ?? .infinity
            if abs(dL - dR) > 0.5 {
                return dL < dR
            }
            return lhs.id < rhs.id
        }
    }

    static func fetchExact(
        trackName: String,
        artistName: String,
        albumName: String? = nil,
        durationSeconds: Double? = nil,
        session: URLSession = .shared
    ) async throws -> LRCLIBRecord? {
        guard let url = buildGetURL(
            trackName: trackName,
            artistName: artistName,
            albumName: albumName,
            durationSeconds: durationSeconds
        ) else {
            throw LRCLIBError.invalidURL
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LRCLIBError.badHTTPStatus(0)
        }
        if http.statusCode == 404 {
            return nil
        }
        guard (200...299).contains(http.statusCode) else {
            throw LRCLIBError.badHTTPStatus(http.statusCode)
        }
        return try JSONDecoder().decode(LRCLIBRecord.self, from: data)
    }

    static func search(
        query: String? = nil,
        trackName: String? = nil,
        artistName: String? = nil,
        albumName: String? = nil,
        targetDuration: Double? = nil,
        session: URLSession = .shared
    ) async throws -> [LRCLIBRecord] {
        guard let url = buildSearchURL(
            query: query,
            trackName: trackName,
            artistName: artistName,
            albumName: albumName
        ) else {
            throw LRCLIBError.invalidURL
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LRCLIBError.badHTTPStatus(0)
        }
        guard (200...299).contains(http.statusCode) else {
            throw LRCLIBError.badHTTPStatus(http.statusCode)
        }
        let decoded = try JSONDecoder().decode([LRCLIBRecord].self, from: data)
        return rankCandidates(decoded, targetDuration: targetDuration)
    }

    /// Extracts the primary artist from comma/feat./& separated artist tags
    /// (e.g. "Daler Mehndi, Maragadamani, Mounima Chandrabose" -> "Daler Mehndi").
    static func primaryArtist(from rawArtist: String) -> String {
        let trimmed = rawArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "Unknown Artist" else { return "" }

        let separators = [",", ";", " feat. ", " feat ", " ft. ", " ft ", " & ", " / ", " x ", " X "]
        var candidate = trimmed
        for sep in separators {
            if let range = candidate.range(of: sep, options: .caseInsensitive) {
                let prefix = String(candidate[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty {
                    candidate = prefix
                }
            }
        }
        return candidate
    }

    /// Removes noisy bracketed suffixes (e.g. "(cover)", "(From \"Movie\")", "[Remix]") for fallback queries.
    static func cleanTitle(from rawTitle: String) -> String {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let stripped = trimmed
            .replacingOccurrences(of: #"\s*[\(\[][^\)\]]*(cover|official|audio|video|lyrics|ost|soundtrack|from\s|ver\.?|version)[^\)\]]*[\)\]]"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? trimmed : stripped
    }

    /// Tries exact match first, then primary-artist search, then title-only fallback
    /// (essential for soundtracks and tracks with multiple comma-separated artists).
    static func lookupBestMatches(
        for track: TrackItem,
        manualQuery: String? = nil,
        session: URLSession = .shared
    ) async throws -> [LRCLIBRecord] {
        if let manual = manualQuery?.trimmingCharacters(in: .whitespacesAndNewlines), !manual.isEmpty {
            return try await search(query: manual, targetDuration: track.duration, session: session)
        }

        let rawTitle = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = cleanTitle(from: rawTitle)
        let primary = primaryArtist(from: track.artist)
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeAlbum = (album.isEmpty || album == "Unknown Album") ? nil : album

        var collected: [LRCLIBRecord] = []

        // 1. Exact /get with primary artist + title
        if !title.isEmpty && !primary.isEmpty {
            if let exact = try? await fetchExact(
                trackName: title,
                artistName: primary,
                albumName: safeAlbum,
                durationSeconds: track.duration,
                session: session
            ), exact.hasAnyLyrics {
                collected.append(exact)
            }
        }

        // 2. Structured /search with track_name + primary artist
        if !title.isEmpty {
            if let results = try? await search(
                trackName: title,
                artistName: primary.isEmpty ? nil : primary,
                targetDuration: track.duration,
                session: session
            ) {
                collected.append(contentsOf: results)
            }
        }

        // 3. Free-text fallback: "<primaryArtist> <cleanTitle>"
        if collected.isEmpty && !title.isEmpty && !primary.isEmpty {
            if let results = try? await search(
                query: "\(primary) \(title)",
                targetDuration: track.duration,
                session: session
            ) {
                collected.append(contentsOf: results)
            }
        }

        // 4. Title-only fallback (critical when OST composer != vocalist tag)
        if collected.isEmpty && !title.isEmpty {
            collected = try await search(
                query: title,
                targetDuration: track.duration,
                session: session
            )
        }

        return rankCandidates(collected, targetDuration: track.duration)
    }

    // MARK: - Sidecar .lrc Writing

    static func sidecarLRCURL(for trackURL: URL) -> URL {
        trackURL.deletingPathExtension().appendingPathExtension("lrc")
    }

    @discardableResult
    static func saveSidecarLRC(_ lyricsText: String, nextTo trackURL: URL) throws -> URL {
        let trimmed = lyricsText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LRCLIBError.emptyLyrics
        }
        let destination = sidecarLRCURL(for: trackURL)
        do {
            try (trimmed + "\n").write(to: destination, atomically: true, encoding: .utf8)
            return destination
        } catch {
            throw LRCLIBError.writeFailed(error.localizedDescription)
        }
    }
}
