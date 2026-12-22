//
//  MetadataEditorSheet.swift
//  PowerampMac
//
//  Dark matte container metadata inspector, editor, and lyrics injector sheet.
//  Opened by double right-clicking the album artwork in Now Playing.
//

import SwiftUI

private enum MetadataEditorTab: String, CaseIterable, Identifiable {
    case tags = "Tags & Details"
    case lyrics = "Lyrics"
    case raw = "Raw Tags"

    var id: String { rawValue }
}

struct MetadataEditorSheet: View {
    let track: TrackItem
    let loadedLyricsText: String?
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var document: AudioTagDocument?
    @State private var selectedTab: MetadataEditorTab = .tags
    @State private var rawSearchQuery = ""
    @State private var newTagKey = ""
    @State private var newTagValue = ""
    @State private var isSaving = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider().opacity(0.18)

            tabBar

            Divider().opacity(0.12)

            if let doc = document {
                Group {
                    switch selectedTab {
                    case .tags:
                        tagsTab(doc)
                    case .lyrics:
                        lyricsTab(doc)
                    case .raw:
                        rawTagsTab(doc)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.regular)
                        .tint(PowerampConsolePalette.arcCyan)
                    Text("Reading container tags...")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.55))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider().opacity(0.18)

            footer
        }
        .frame(minWidth: 640, idealWidth: 680, minHeight: 540, idealHeight: 620)
        .background(PowerampConsolePalette.consoleBackground)
        .preferredColorScheme(.dark)
        .task(id: track.filePath) {
            document = await AudioMetadataEditor.read(from: track.url, track: track)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            ArtworkImageView(artworkKey: track.artworkKey, cornerRadius: 9, thumbnail: true)
                .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(track.url.lastPathComponent)
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let doc = document {
                        Text(doc.formatName)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(PowerampConsolePalette.arcCyan)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(PowerampConsolePalette.arcCyan.opacity(0.16)))

                        Text(doc.canWrite ? "WRITABLE" : "READ-ONLY")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(doc.canWrite ? PowerampConsolePalette.arcGreen : PowerampConsolePalette.arcOrange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(
                                    (doc.canWrite ? PowerampConsolePalette.arcGreen : PowerampConsolePalette.arcOrange).opacity(0.16)
                                )
                            )
                    }
                }

                Text(document?.technicalSummary ?? track.formatBadgeText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)

                if let artSummary = document?.embeddedArtworkSummary {
                    Text(artSummary)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.42))
                }
            }

            Spacer()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
    }

    // MARK: - Tabs

    private var tabBar: some View {
        HStack(spacing: 8) {
            ForEach(MetadataEditorTab.allCases) { tab in
                let isSelected = selectedTab == tab
                let label: String = {
                    if tab == .raw, let count = document?.rawTags.count {
                        return "Raw Tags (\(count))"
                    }
                    return tab.rawValue
                }()
                Button {
                    selectedTab = tab
                } label: {
                    Text(label)
                        .font(.system(size: 12, weight: isSelected ? .bold : .medium, design: .rounded))
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.58))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule().fill(
                                isSelected ? PowerampConsolePalette.arcCyan.opacity(0.22) : Color.clear
                            )
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                isSelected ? PowerampConsolePalette.arcCyan.opacity(0.50) : Color.clear,
                                lineWidth: 0.75
                            )
                        )
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Tags & Details Tab

    private func tagsTab(_ doc: AudioTagDocument) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                if let reason = doc.readOnlyReason, !doc.canWrite {
                    Text(reason)
                        .font(.system(size: 11))
                        .foregroundStyle(PowerampConsolePalette.arcOrange)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(PowerampConsolePalette.arcOrange.opacity(0.12))
                        )
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    tagField("Title", binding(\.title), disabled: !doc.canWrite)
                    tagField("Artist", binding(\.artist), disabled: !doc.canWrite)
                    tagField("Album", binding(\.album), disabled: !doc.canWrite)
                    tagField("Album Artist", binding(\.albumArtist), disabled: !doc.canWrite)
                    tagField("Genre", binding(\.genre), disabled: !doc.canWrite)
                    tagField("Composer", binding(\.composer), disabled: !doc.canWrite)
                    tagField("Year / Date", binding(\.year), disabled: !doc.canWrite)
                    HStack(spacing: 10) {
                        tagField("Track #", binding(\.trackNumber), disabled: !doc.canWrite)
                        tagField("Disc #", binding(\.discNumber), disabled: !doc.canWrite)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("COMMENTS")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .tracking(0.6)
                        .foregroundStyle(.white.opacity(0.45))

                    TextEditor(text: binding(\.comment))
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .frame(minHeight: 74, maxHeight: 110)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(hex: "#0D0E11"))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                        )
                        .disabled(!doc.canWrite)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("FILE PATH")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .tracking(0.6)
                        .foregroundStyle(.white.opacity(0.45))
                    Text(doc.fileURL.path)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.55))
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            .padding(16)
        }
    }

    private func tagField(_ label: String, _ text: Binding<String>, disabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.45))

            TextField(label, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(disabled ? .white.opacity(0.55) : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(hex: "#0D0E11"))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                )
                .disabled(disabled)
        }
    }

    // MARK: - Lyrics Tab

    private func lyricsTab(_ doc: AudioTagDocument) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Embedded Container Lyrics")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(doc.formatName == "MP3 (ID3v2)" ? "Saved into ID3v2.4 USLT frame (UTF-8)" : "Saved into LYRICS Vorbis comment inside container")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.48))
                }

                Spacer()

                if let loaded = loadedLyricsText, !loaded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, doc.canWrite {
                    Button {
                        document?.lyrics = loaded
                        statusMessage = "Loaded active lyrics into editor. Click Save to File to inject."
                        errorMessage = nil
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.doc")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Use Current Lyrics")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(PowerampConsolePalette.arcCyan.opacity(0.24), in: Capsule())
                        .overlay(Capsule().strokeBorder(PowerampConsolePalette.arcCyan.opacity(0.5), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
            }

            TextEditor(text: binding(\.lyrics))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.white)
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(hex: "#0D0E11"))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                )
                .disabled(!doc.canWrite)
        }
        .padding(16)
    }

    // MARK: - Raw Tags Tab

    private func rawTagsTab(_ doc: AudioTagDocument) -> some View {
        let filtered = doc.rawTags.filter { field in
            let q = rawSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            return field.key.localizedCaseInsensitiveContains(q) || field.value.localizedCaseInsensitiveContains(q)
        }

        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                TextField("Filter raw tags...", text: $rawSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(hex: "#0D0E11"), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75))
            }

            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 6) {
                    ForEach(filtered) { field in
                        HStack(alignment: .top, spacing: 10) {
                            Text(field.key)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(PowerampConsolePalette.arcCyan)
                                .frame(width: 170, alignment: .leading)
                                .textSelection(.enabled)

                            Text(field.value)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(field.isBinarySummary ? .white.opacity(0.45) : .white.opacity(0.88))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)

                            if doc.canWrite && !field.isBinarySummary {
                                Button {
                                    document?.rawTags.removeAll { $0.id == field.id }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10))
                                        .foregroundStyle(PowerampConsolePalette.arcOrange.opacity(0.8))
                                }
                                .buttonStyle(.plain)
                                .help("Remove tag")
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color(hex: "#0D0E11"), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 0.7))
                    }
                }
            }

            if doc.canWrite && doc.formatName != "MP3 (ID3v2)" {
                HStack(spacing: 8) {
                    TextField("KEY (e.g. MOOD)", text: $newTagKey)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(width: 160)
                        .background(Color(hex: "#0D0E11"), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75))

                    TextField("Value", text: $newTagValue)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(Color(hex: "#0D0E11"), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75))

                    Button("+ Add") {
                        let k = newTagKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                        let v = newTagValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !k.isEmpty, !v.isEmpty else { return }
                        let nextOcc = (document?.rawTags.filter { $0.key == k }.count ?? 0)
                        document?.rawTags.append(EditableMetadataField(key: k, value: v, occurrenceIndex: nextOcc))
                        newTagKey = ""
                        newTagValue = ""
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(PowerampConsolePalette.arcGreen)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(PowerampConsolePalette.arcGreen.opacity(0.16), in: Capsule())
                    .overlay(Capsule().strokeBorder(PowerampConsolePalette.arcGreen.opacity(0.4), lineWidth: 0.75))
                }
            }
        }
        .padding(16)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if let err = errorMessage {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundStyle(PowerampConsolePalette.arcOrange)
                    .lineLimit(2)
            } else if let ok = statusMessage {
                Text(ok)
                    .font(.system(size: 11))
                    .foregroundStyle(PowerampConsolePalette.arcGreen)
                    .lineLimit(1)
            } else {
                Text("Writes atomically via temp file · Double right-click album art anytime to open")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.42))
            }

            Spacer()

            Button("Cancel") {
                dismiss()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color.white.opacity(0.08), in: Capsule())

            Button {
                saveChanges()
            } label: {
                HStack(spacing: 6) {
                    if isSaving {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                    }
                    Text(isSaving ? "Saving..." : "Save to File")
                        .font(.system(size: 12, weight: .bold, design: .rounded))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(
                    (document?.canWrite == true ? PowerampConsolePalette.arcGreen : Color.white.opacity(0.15)).opacity(0.85),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(isSaving || document?.canWrite != true)
        }
        .padding(14)
    }

    // MARK: - Helpers

    private func binding(_ keyPath: WritableKeyPath<AudioTagDocument, String>) -> Binding<String> {
        Binding(
            get: { document?[keyPath: keyPath] ?? "" },
            set: { document?[keyPath: keyPath] = $0 }
        )
    }

    private func saveChanges() {
        guard let doc = document else { return }
        isSaving = true
        errorMessage = nil
        statusMessage = nil
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try AudioMetadataEditor.write(doc, to: doc.fileURL)
                }.value
                isSaving = false
                statusMessage = "Saved to \(doc.fileURL.lastPathComponent)"
                onSaved()
                try? await Task.sleep(for: .milliseconds(350))
                dismiss()
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
