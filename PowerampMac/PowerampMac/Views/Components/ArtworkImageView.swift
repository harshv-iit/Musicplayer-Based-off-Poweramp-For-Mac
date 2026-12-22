//
//  ArtworkImageView.swift
//  PowerampMac
//

import AppKit
import SwiftUI

struct ArtworkImageView: View {
    let artworkKey: String?
    var cornerRadius: CGFloat = 10
    var thumbnail: Bool = true
    var fallbackSymbol: String = "music.note"

    @State private var loadedImage: NSImage?
    @State private var loadedKey: String?

    var body: some View {
        // Color.clear strictly respects the parent's proposed bounds so non-square
        // artwork (e.g. 16:9 YouTube thumbnails) never overflows grid cells or rows.
        Color.clear
            .overlay {
                if let image = loadedImage, loadedKey == artworkKey {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.10),
                                Color.white.opacity(0.04)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: fallbackSymbol)
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.white.opacity(0.32))
                    }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
            )
            .task(id: artworkKey) {
                guard let key = artworkKey else {
                    loadedImage = nil
                    loadedKey = nil
                    return
                }
                if loadedKey == key, loadedImage != nil { return }
                let image = await ArtworkCache.shared.image(forKey: key, thumbnail: thumbnail)
                guard !Task.isCancelled else { return }
                loadedImage = image
                loadedKey = key
            }
    }
}
