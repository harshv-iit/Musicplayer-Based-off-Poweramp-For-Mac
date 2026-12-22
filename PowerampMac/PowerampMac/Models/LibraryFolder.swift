//
//  LibraryFolder.swift
//  PowerampMac
//

import Foundation
import SwiftData

@Model
nonisolated final class LibraryFolder {
    @Attribute(.unique) var path: String
    var displayName: String
    var bookmarkData: Data
    var dateAdded: Date
    var lastScanned: Date?
    var trackCount: Int

    init(
        path: String,
        displayName: String,
        bookmarkData: Data,
        dateAdded: Date = .now,
        lastScanned: Date? = nil,
        trackCount: Int = 0
    ) {
        self.path = path
        self.displayName = displayName
        self.bookmarkData = bookmarkData
        self.dateAdded = dateAdded
        self.lastScanned = lastScanned
        self.trackCount = trackCount
    }
}
