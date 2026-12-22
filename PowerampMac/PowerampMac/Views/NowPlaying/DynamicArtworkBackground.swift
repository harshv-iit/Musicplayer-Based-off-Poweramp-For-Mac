//
//  DynamicArtworkBackground.swift
//  PowerampMac
//

import AppKit
import SwiftUI

struct DynamicArtworkBackground: View {
    let artwork: NSImage?
    let palette: ArtworkPalette

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)

            ZStack {
                Color(hex: "#080A0F")

                RadialGradient(
                    colors: [
                        Color(hex: palette.primaryHex).opacity(0.75),
                        Color(hex: palette.secondaryHex).opacity(0.45),
                        Color.clear
                    ],
                    center: .topLeading,
                    startRadius: 40,
                    endRadius: max(w, h) * 0.95
                )

                RadialGradient(
                    colors: [
                        Color(hex: palette.accentHex).opacity(0.32),
                        Color(hex: palette.primaryHex).opacity(0.25),
                        Color.clear
                    ],
                    center: .bottomTrailing,
                    startRadius: 30,
                    endRadius: max(w, h) * 0.90
                )

                if let artwork {
                    Image(nsImage: artwork)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: w, height: h)
                        .scaleEffect(1.22)
                        .blur(radius: 80)
                        .saturation(1.22)
                        .opacity(0.42)
                }

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.28),
                        Color.black.opacity(0.46),
                        Color.black.opacity(0.68)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: w, height: h)
            .clipped()
            .drawingGroup()
        }
        .animation(.easeInOut(duration: 0.55), value: palette)
        .allowsHitTesting(false)
    }
}
