//
//  PlaylistRecord.swift
//  PowerampMac
//

import Foundation
import SwiftData

@Model
nonisolated final class PlaylistRecord {
    @Attribute(.unique) var id: UUID
    var name: String
    var dateCreated: Date
    var dateModified: Date
    var trackPathsData: Data

    init(
        id: UUID = UUID(),
        name: String,
        dateCreated: Date = .now,
        dateModified: Date = .now,
        trackPaths: [String] = []
    ) {
        self.id = id
        self.name = name
        self.dateCreated = dateCreated
        self.dateModified = dateModified
        self.trackPathsData = (try? JSONEncoder().encode(trackPaths)) ?? Data()
    }

    var trackPaths: [String] {
        get {
            (try? JSONDecoder().decode([String].self, from: trackPathsData)) ?? []
        }
        set {
            trackPathsData = (try? JSONEncoder().encode(newValue)) ?? Data()
            dateModified = .now
        }
    }
}

nonisolated struct PlaylistItem: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String
    let dateCreated: Date
    let dateModified: Date
    let trackPaths: [String]

    init(record: PlaylistRecord) {
        self.id = record.id
        self.name = record.name
        self.dateCreated = record.dateCreated
        self.dateModified = record.dateModified
        self.trackPaths = record.trackPaths
    }
}
