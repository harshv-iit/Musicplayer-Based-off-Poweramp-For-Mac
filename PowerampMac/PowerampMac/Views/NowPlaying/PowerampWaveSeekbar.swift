//
//  PowerampWaveSeekbar.swift
//  PowerampMac
//

import SwiftUI

struct PowerampWaveSeekbar: View {
    let peaks: [Float]
    let currentTime: Double
    let duration: Double
    let accentColor: Color
    let isEnabled: Bool
    var barHeight: CGFloat = 58
    @Binding var isScrubbing: Bool
    @Binding var scrubbingPreviewTime: Double
    let onSeek: (Double) -> Void

    @State private var hoverFraction: Double?
    @State private var showRemainingTime = false

    private var displayedTime: Double {
        isScrubbing ? scrubbingPreviewTime : currentTime
    }

    private var progressFraction: Double {
        guard duration > 0 else { return 0 }
        if displayedTime >= duration - 0.001 {
            return 1.0
        }
        return min(1.0, max(0.0, displayedTime / duration))
    }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let height = geo.size.height

                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        let bars = peaks.isEmpty ? Self.fallbackBars : peaks
                        let count = bars.count
                        guard count > 0 else { return }

                        let desiredSpacing: CGFloat = 2.0
                        let totalDesiredSpacing = desiredSpacing * CGFloat(max(0, count - 1))
                        let barWidth = max(1.0, (size.width - totalDesiredSpacing) / CGFloat(count))
                        let spacing = count > 1
                            ? max(0.6, min(desiredSpacing, (size.width - barWidth * CGFloat(count)) / CGFloat(count - 1)))
                            : 0
                        let step = barWidth + spacing
                        let playheadX = CGFloat(progressFraction) * size.width
                        let hoverX = hoverFraction.map { CGFloat($0) * size.width }
                        let isComplete = progressFraction >= 1.0 - 1e-4

                        for i in 0..<count {
                            let x = CGFloat(i) * step
                            let rawAmp = CGFloat(min(1.0, max(0.0, bars[i])))
                            let shapedAmp = pow(rawAmp, 1.45)
                            let minBarH: CGFloat = 2.5
                            let maxBarH = max(minBarH + 4, size.height - 4)
                            let barH = minBarH + shapedAmp * (maxBarH - minBarH)
                            let y = (size.height - barH) * 0.5

                            let rect = CGRect(x: x, y: y, width: barWidth, height: barH)
                            let path = Path(roundedRect: rect, cornerRadius: barWidth * 0.5)

                            let barCenterX = x + barWidth * 0.5
                            let isPlayed = isComplete || barCenterX <= playheadX

                            if isPlayed {
                                context.fill(path, with: .color(accentColor))
                            } else if let hoverX, barCenterX <= hoverX {
                                context.fill(path, with: .color(accentColor.opacity(0.42)))
                            } else {
                                context.fill(path, with: .color(Color.white.opacity(0.22)))
                            }
                        }

                        // Crisp glowing playhead needle
                        if isEnabled {
                            let needleX = isComplete
                                ? max(1.25, size.width - 1.25)
                                : min(size.width - 1.25, max(1.25, playheadX))
                            let needleRect = CGRect(x: needleX - 1.25, y: 1, width: 2.5, height: size.height - 2)
                            let needlePath = Path(roundedRect: needleRect, cornerRadius: 1.25)
                            context.fill(needlePath, with: .color(.white))
                        }
                    }
                    .frame(height: height)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard isEnabled else {
                            hoverFraction = nil
                            return
                        }
                        switch phase {
                        case .active(let location):
                            hoverFraction = min(1.0, max(0.0, location.x / width))
                        case .ended:
                            hoverFraction = nil
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard isEnabled, duration > 0 else { return }
                                let frac = min(1.0, max(0.0, value.location.x / width))
                                isScrubbing = true
                                scrubbingPreviewTime = frac * duration
                            }
                            .onEnded { value in
                                guard isEnabled, duration > 0 else {
                                    isScrubbing = false
                                    return
                                }
                                let frac = min(1.0, max(0.0, value.location.x / width))
                                let target = frac * duration
                                isScrubbing = false
                                onSeek(target)
                            }
                    )

                    // Floating scrub/hover time pill
                    if isEnabled && (isScrubbing || hoverFraction != nil), duration > 0 {
                        let frac = isScrubbing ? progressFraction : (hoverFraction ?? progressFraction)
                        let previewSecs = frac * duration
                        let pillX = min(max(24, CGFloat(frac) * width), width - 24)

                        Text(AudioFormatFormatter.durationString(seconds: previewSecs))
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.78), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75))
                            .position(x: pillX, y: -10)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: barHeight)
            .padding(.top, 10)

            HStack {
                Text(AudioFormatFormatter.durationString(seconds: displayedTime))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))

                Spacer()

                Button {
                    showRemainingTime.toggle()
                } label: {
                    let rightText: String = {
                        if showRemainingTime && duration > 0 {
                            let rem = max(0, duration - displayedTime)
                            return "-\(AudioFormatFormatter.durationString(seconds: rem))"
                        }
                        return AudioFormatFormatter.durationString(seconds: duration)
                    }()
                    Text(rightText)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.60))
                }
                .buttonStyle(.plain)
                .help("Click to toggle remaining / total time")
            }
        }
    }

    private static let fallbackBars: [Float] = (0..<96).map { idx in
        let x = Double(idx) / 95.0
        return Float(0.24 + 0.45 * abs(sin(x * .pi * 5.0)) * sin(x * .pi))
    }
}
