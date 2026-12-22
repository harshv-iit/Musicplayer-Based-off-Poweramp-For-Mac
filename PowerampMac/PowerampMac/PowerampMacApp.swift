//
//  PowerampMacApp.swift
//  PowerampMac
//

import SwiftData
import SwiftUI

@main
struct PowerampMacApp: App {
    private let sharedModelContainer: ModelContainer
    @State private var libraryStore: LibraryStore
    @State private var playerStore: PlayerStore

    init() {
        let schema = Schema([
            LibraryFolder.self,
            TrackRecord.self,
            PlaylistRecord.self
        ])
        let modelConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)

        let container: ModelContainer
        do {
            container = try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }

        self.sharedModelContainer = container
        let libStore = LibraryStore(modelContainer: container)
        let plyStore = PlayerStore()
        plyStore.attachScanner(libStore.scanner)

        _libraryStore = State(initialValue: libStore)
        _playerStore = State(initialValue: plyStore)
    }

    var body: some Scene {
        WindowGroup {
            MainWindowView(libraryStore: libraryStore, playerStore: playerStore)
                .task {
                    await libraryStore.bootstrap()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 1180, height: 740)
        .modelContainer(sharedModelContainer)
        .commands {
            CommandMenu("Playback") {
                Button(playerStore.isPlaying ? "Pause" : "Play") {
                    playerStore.togglePlayPause()
                }
                .keyboardShortcut("p", modifiers: .command)

                Button("Next Track") {
                    playerStore.skipToNext()
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)

                Button("Previous Track") {
                    playerStore.skipToPrevious()
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)

                Divider()

                Button("Toggle Shuffle") {
                    playerStore.toggleShuffle()
                }
                .keyboardShortcut("s", modifiers: .command)

                Button("Cycle Repeat Mode") {
                    playerStore.cycleRepeatMode()
                }
                .keyboardShortcut("r", modifiers: .command)
            }

            CommandMenu("Library") {
                Button("Add Music Folder...") {
                    libraryStore.presentAddFolderPanel()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("Rescan Folders") {
                    Task {
                        await libraryStore.rescanAll()
                    }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button("Force Full Re-Index") {
                    Task {
                        await libraryStore.rescanAll(force: true)
                    }
                }
            }
        }

        Settings {
            SettingsView(playerStore: playerStore) {
                Task {
                    await ArtworkCache.shared.clearCache()
                    await libraryStore.rescanAll(force: true)
                }
            }
        }
    }
}
