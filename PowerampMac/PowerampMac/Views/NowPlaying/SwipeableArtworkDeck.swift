//
//  SwipeableArtworkDeck.swift
//  PowerampMac
//

import AppKit
import SwiftUI

struct SwipeableArtworkDeck: View {
    let currentArtwork: NSImage?
    let previousArtwork: NSImage?
    let nextArtwork: NSImage?
    let trackID: String?
    let isPlaying: Bool
    let accentHex: String
    let canGoPrevious: Bool
    let canGoNext: Bool
    let hasSyncedLyrics: Bool
    let onSkipNext: () -> Void
    let onSkipPrevious: () -> Void
    let onSwipeUpForLyrics: () -> Void

    @State private var horizontalOffset: CGFloat = 0
    @State private var verticalOffset: CGFloat = 0
    @State private var pinchScale: CGFloat = 1.0
    @State private var dragAxis: DragAxis = .none
    @State private var isHovering = false
    @State private var transitionDirection: CGFloat = 0

    private enum DragAxis {
        case none
        case horizontal
        case vertical
    }

    private let skipThreshold: CGFloat = 88
    private let lyricsThreshold: CGFloat = 68

    var body: some View {
        GeometryReader { geo in
            let cardSize = max(48, min(geo.size.width, geo.size.height))
            let horizProgress = min(1.0, abs(horizontalOffset) / 140.0)
            let vertProgress = min(1.0, max(0, -verticalOffset) / 130.0)
            let showingNext = horizontalOffset < 0

            ZStack {
                // Underlying peek card for adjacent track artwork
                if abs(horizontalOffset) > 4 {
                    let peekImage = showingNext ? nextArtwork : previousArtwork
                    let canPeek = showingNext ? canGoNext : canGoPrevious
                    if canPeek {
                        artworkCard(image: peekImage, size: cardSize * (0.90 + 0.08 * horizProgress))
                            .opacity(0.25 + 0.65 * horizProgress)
                            .offset(x: showingNext ? (cardSize * 0.22 * (1 - horizProgress)) : (-cardSize * 0.22 * (1 - horizProgress)))
                    }
                }

                // Active artwork card
                artworkCard(image: currentArtwork, size: cardSize)
                    .overlay(alignment: .bottom) {
                        if hasSyncedLyrics && abs(horizontalOffset) < 6 && cardSize >= 150 {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.compact.up")
                                    .font(.system(size: 11, weight: .bold))
                                Text("Lyrics")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            .foregroundStyle(.white.opacity(0.92))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                            .padding(.bottom, 10)
                            .opacity(isHovering ? 1.0 : 0.72)
                        }
                    }
                    .scaleEffect(((isPlaying ? 1.0 : 0.96) - 0.04 * horizProgress - 0.14 * vertProgress) * pinchScale)
                    .offset(x: horizontalOffset, y: verticalOffset * 0.55)
                    .rotation3DEffect(
                        .degrees(Double(horizontalOffset / 18.0)),
                        axis: (x: 0, y: 1, z: 0),
                        perspective: 0.55
                    )
                    .opacity(Double(1.0 - 0.28 * horizProgress - 0.55 * vertProgress))
                    .shadow(color: Color(hex: accentHex).opacity(isPlaying ? 0.34 : 0.14), radius: (isPlaying ? 28 : 14) * pinchScale, y: 12)
                    .shadow(color: .black.opacity(0.50), radius: 20 * pinchScale, y: 10)
                    .overlay {
                        TrackpadSwipeRepresentable(
                            onHorizontalChanged: { deltaX in
                                verticalOffset = 0
                                horizontalOffset = dampedHorizontalOffset(deltaX)
                            },
                            onHorizontalEnded: { totalX, velocityHint in
                                handleHorizontalRelease(offset: totalX, velocity: velocityHint)
                            },
                            onVerticalChanged: { deltaY in
                                horizontalOffset = 0
                                verticalOffset = dampedVerticalOffset(deltaY)
                            },
                            onVerticalEnded: { totalY, velocityHint in
                                handleVerticalRelease(offset: totalY, velocity: velocityHint)
                            },
                            onMagnifyChanged: { delta in
                                let next = pinchScale * (1.0 + delta * 0.55)
                                pinchScale = min(1.22, max(0.86, next))
                            },
                            onMagnifyEnded: {
                                withAnimation(.spring(response: 0.36, dampingFraction: 0.72)) {
                                    pinchScale = 1.0
                                }
                            }
                        )
                    }
                    .gesture(
                        DragGesture(minimumDistance: 10)
                            .onChanged { value in
                                if dragAxis == .none {
                                    if abs(value.translation.width) >= abs(value.translation.height) {
                                        dragAxis = .horizontal
                                    } else {
                                        dragAxis = .vertical
                                    }
                                }
                                switch dragAxis {
                                case .horizontal:
                                    verticalOffset = 0
                                    horizontalOffset = dampedHorizontalOffset(value.translation.width)
                                case .vertical:
                                    horizontalOffset = 0
                                    verticalOffset = dampedVerticalOffset(value.translation.height)
                                case .none:
                                    break
                                }
                            }
                            .onEnded { value in
                                let axis = dragAxis
                                dragAxis = .none
                                switch axis {
                                case .horizontal:
                                    handleHorizontalRelease(
                                        offset: value.translation.width,
                                        velocity: value.predictedEndTranslation.width - value.translation.width
                                    )
                                case .vertical:
                                    handleVerticalRelease(
                                        offset: value.translation.height,
                                        velocity: value.predictedEndTranslation.height - value.translation.height
                                    )
                                case .none:
                                    break
                                }
                            }
                    )

                // Subtle hover skip arrows on left/right edges
                if isHovering && abs(horizontalOffset) < 6 && abs(verticalOffset) < 6 && cardSize >= 120 {
                    HStack {
                        if canGoPrevious {
                            edgeButton(systemName: "chevron.left") {
                                animateSkip(direction: 1, action: onSkipPrevious)
                            }
                        }
                        Spacer()
                        if canGoNext {
                            edgeButton(systemName: "chevron.right") {
                                animateSkip(direction: -1, action: onSkipNext)
                            }
                        }
                    }
                    .frame(width: max(40, cardSize - 16))
                    .transition(.opacity.animation(.easeInOut(duration: 0.18)))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onHover { hovering in
                withAnimation(.easeInOut(duration: 0.2)) {
                    isHovering = hovering
                }
            }
            .onChange(of: trackID) { _, _ in
                if transitionDirection != 0 {
                    horizontalOffset = -transitionDirection * 70
                    transitionDirection = 0
                }
                verticalOffset = 0
                withAnimation(.spring(response: 0.38, dampingFraction: 0.80)) {
                    horizontalOffset = 0
                }
            }
        }
    }

    private func artworkCard(image: NSImage?, size: CGFloat) -> some View {
        let corner = min(20, max(10, size * 0.06))
        return Color.clear
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color(hex: accentHex).opacity(0.30),
                                Color.white.opacity(0.06)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: "opticaldisc.fill")
                            .font(.system(size: max(28, size * 0.24), weight: .light))
                            .foregroundStyle(.white.opacity(0.32))
                    }
                }
            }
            .frame(width: size, height: size)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.28), Color.white.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
    }

    private func edgeButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.75))
        }
        .buttonStyle(.plain)
    }

    private func dampedHorizontalOffset(_ raw: CGFloat) -> CGFloat {
        if raw < 0 && !canGoNext {
            return raw * 0.22
        }
        if raw > 0 && !canGoPrevious {
            return raw * 0.22
        }
        return raw
    }

    private func dampedVerticalOffset(_ raw: CGFloat) -> CGFloat {
        // Allow upward swipe cleanly; gently resist downward pull on artwork
        if raw > 0 {
            return raw * 0.18
        }
        return max(-180, raw)
    }

    private func handleHorizontalRelease(offset: CGFloat, velocity: CGFloat) {
        let projected = offset + velocity * 0.14

        if (offset < -skipThreshold || projected < -135) && canGoNext {
            animateSkip(direction: -1, action: onSkipNext)
        } else if (offset > skipThreshold || projected > 135) && canGoPrevious {
            animateSkip(direction: 1, action: onSkipPrevious)
        } else {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
                horizontalOffset = 0
            }
        }
    }

    private func handleVerticalRelease(offset: CGFloat, velocity: CGFloat) {
        let projected = offset + velocity * 0.14
        if offset < -lyricsThreshold || projected < -115 {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                verticalOffset = 0
            }
            onSwipeUpForLyrics()
        } else {
            withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
                verticalOffset = 0
            }
        }
    }

    private func animateSkip(direction: CGFloat, action: @escaping () -> Void) {
        transitionDirection = direction
        withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
            horizontalOffset = direction * 180
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(90))
            action()
        }
    }
}
