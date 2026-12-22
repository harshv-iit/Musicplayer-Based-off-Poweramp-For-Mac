//
//  BookmarkManager.swift
//  PowerampMac
//

import Foundation

@MainActor
final class BookmarkManager {
    static let shared = BookmarkManager()

    private var activeURLs: [String: (url: URL, isSecurityScoped: Bool)] = [:]

    private init() {}

    func createBookmark(for url: URL) throws -> Data {
        do {
            return try url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            if let readOnly = try? url.bookmarkData(
                options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            ) {
                return readOnly
            }
            // Fallback when running in non-sandboxed or test contexts where app-scope bookmarks aren't available.
            return try url.bookmarkData(
                options: [.minimalBookmark],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }
    }

    func resolveAndStartAccess(bookmarkData: Data, fallbackPath: String) -> (url: URL, refreshedBookmark: Data?)? {
        var isStale = false
        var resolvedURL: URL?
        var isSecurityScoped = false

        if let url = try? URL(
            resolvingBookmarkData: bookmarkData,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            resolvedURL = url
            isSecurityScoped = url.startAccessingSecurityScopedResource()
        } else if let url = try? URL(
            resolvingBookmarkData: bookmarkData,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            resolvedURL = url
        } else if FileManager.default.fileExists(atPath: fallbackPath) {
            resolvedURL = URL(fileURLWithPath: fallbackPath, isDirectory: true)
        }

        guard let url = resolvedURL else {
            return nil
        }

        let key = url.standardizedFileURL.path
        if let existing = activeURLs[key], existing.isSecurityScoped {
            // Keep existing access active; stop the redundant start if needed.
            if isSecurityScoped {
                url.stopAccessingSecurityScopedResource()
            }
        } else {
            activeURLs[key] = (url: url, isSecurityScoped: isSecurityScoped)
        }

        var refreshedData: Data?
        if isStale {
            refreshedData = try? createBookmark(for: url)
        }
        return (url, refreshedData)
    }

    func registerDirectAccess(for url: URL) {
        let key = url.standardizedFileURL.path
        let scoped = url.startAccessingSecurityScopedResource()
        if let existing = activeURLs[key], existing.isSecurityScoped, existing.url != url {
            existing.url.stopAccessingSecurityScopedResource()
        }
        activeURLs[key] = (url: url, isSecurityScoped: scoped)
    }

    func stopAccessing(path: String) {
        let key = URL(fileURLWithPath: path).standardizedFileURL.path
        if let entry = activeURLs.removeValue(forKey: key), entry.isSecurityScoped {
            entry.url.stopAccessingSecurityScopedResource()
        }
    }

    func stopAll() {
        for (_, entry) in activeURLs where entry.isSecurityScoped {
            entry.url.stopAccessingSecurityScopedResource()
        }
        activeURLs.removeAll()
    }
}
