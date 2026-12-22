//
//  StereoWidthControlView.swift
//  PowerampMac
//
//  Poweramp-matched Tab 2: Full-pane Stereo / Output Console
//  (Balance, M/S Stereo Expand + Bypass, Mono, Master Volume, Reset).
//

import SwiftUI

struct StereoWidthControlView: View {
    @Bindable var playerStore: PlayerStore

    var body: some View {
        GeometryReader { geo in
            let availW = max(240, geo.size.width)
            let availH = max(240, geo.size.height)
            let isNarrow = availW < 450

            let widthLimitKnob = (availW - (isNarrow ? 56 : 110)) / 2.55
            let heightLimitKnob = (availH - 170) / 2.3
            let primaryKnobSize = min(116, max(64, min(widthLimitKnob, heightLimitKnob)))
            let volumeKnobSize = min(132, primaryKnobSize * 1.14)
            let rowSpacing: CGFloat = availH < 420 ? 16 : 26

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: rowSpacing) {
                    // Row 1: Balance (-1.00...1.00) & Stereo Expand (0%...100% M/S width)
                    HStack(spacing: isNarrow ? 18 : 38) {
                        PowerampRotaryKnob(
                            title: "Balance",
                            value: $playerStore.balance,
                            range: -1.0...1.0,
                            defaultValue: 0.0,
                            knobSize: primaryKnobSize,
                            arcColor: PowerampConsolePalette.arcCyan,
                            isActive: playerStore.isBalanceActive,
                            isDisabled: false,
                            isBipolar: true,
                            stepPrecision: 0.01,
                            valueFormatter: { val in
                                if abs(val) < 0.005 { return "0.00" }
                                return String(format: "%+.2f", val)
                            },
                            dialHelp: "L/R balance (-1.00 to +1.00). Double-click centers.",
                            numericInput: .balance()
                        )
                        .frame(maxWidth: .infinity)

                        PowerampRotaryKnob(
                            title: "Stereo Expand",
                            value: Binding(
                                get: { playerStore.stereoExpandNormalized },
                                set: { playerStore.stereoExpandNormalized = $0 }
                            ),
                            range: 0.0...1.0,
                            defaultValue: 0.0,
                            knobSize: primaryKnobSize,
                            arcColor: PowerampConsolePalette.arcGreen,
                            isActive: !playerStore.stereoWidthBypassed,
                            isDisabled: false,
                            isBipolar: false,
                            stepPrecision: 0.01,
                            valueFormatter: { val in
                                "\(Int((val * 100.0).rounded()))%"
                            },
                            dialHelp: "M/S width (0% unity – 100% wide)",
                            numericInput: .percent(title: "Stereo Expand", showsVolumeJumpWarning: true)
                        )
                        .frame(maxWidth: .infinity)
                    }

                    // Compact M/S Bypass + Live Correlation Telemetry Strip
                    stereoTelemetryRow(isNarrow: isNarrow)

                    // Row 2: Mono Toggle | Large Centered Master Volume | Reset
                    HStack(alignment: .center, spacing: isNarrow ? 12 : 26) {
                        PowerampPillButton(
                            title: "Mono",
                            isActive: playerStore.monoEnabled,
                            activeColor: PowerampConsolePalette.arcGreen,
                            horizontalPadding: isNarrow ? 14 : 20
                        ) {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                playerStore.monoEnabled.toggle()
                            }
                        }
                        .help("Fold stereo L/R into true center Mono")

                        Spacer(minLength: 4)

                        PowerampRotaryKnob(
                            title: "Volume",
                            value: Binding(
                                get: { Double(playerStore.volume) },
                                set: { playerStore.volume = Float($0) }
                            ),
                            range: 0.0...1.0,
                            defaultValue: 1.0,
                            knobSize: volumeKnobSize,
                            arcColor: PowerampConsolePalette.arcGreen,
                            isActive: playerStore.volume > 0.001,
                            isDisabled: false,
                            isBipolar: false,
                            stepPrecision: 0.01,
                            valueFormatter: { val in
                                "\(Int((val * 100.0).rounded()))%"
                            },
                            dialHelp: "Master volume (float headroom before 0 dBFS limiter)",
                            numericInput: .percent(title: "Volume", showsVolumeJumpWarning: true)
                        )

                        Spacer(minLength: 4)

                        PowerampPillButton(
                            title: "Reset",
                            isActive: false,
                            horizontalPadding: isNarrow ? 14 : 20
                        ) {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                playerStore.resetStereoAndOutputControls()
                            }
                        }
                        .help("Reset Balance, Stereo Expand, M/S Bypass, and Mono to unity defaults")
                    }
                }
                .frame(maxWidth: 580)
                .frame(minHeight: availH, alignment: .center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, isNarrow ? 14 : 24)
                .padding(.vertical, 6)
            }
        }
    }

    private func stereoTelemetryRow(isNarrow: Bool) -> some View {
        let hasLive = playerStore.isPlaying && playerStore.hasStereoSignal
        let liveRText = hasLive ? String(format: "%+.2f", playerStore.liveStereoCorrelation) : "—"
        let liveSMText: String = {
            guard hasLive else { return "—" }
            let sm = playerStore.liveStereoSideMidDB
            if sm <= -39.5 { return "≤-40 dB" }
            if sm >= 39.5 { return "≥+40 dB" }
            if abs(sm) < 0.05 { return "0.0 dB" }
            return String(format: "%+.1f dB", sm)
        }()

        let targetGains = playerStore.stereoTargetGains
        let targetDeltaDB = playerStore.stereoSideMidDeltaDB
        let targetDeltaText = abs(targetDeltaDB) < 0.05 ? "0.0 dB" : String(format: "%+.1f dB", targetDeltaDB)
        let midText = String(format: "%.2f×", targetGains.midGain)
        let sideText = String(format: "%.2f×", targetGains.sideGain)

        return VStack(spacing: 6) {
            // Line 1: M/S Bypass toggle button + Live post-DSP track telemetry
            HStack(spacing: isNarrow ? 8 : 12) {
                Button {
                    withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                        playerStore.stereoWidthBypassed.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(playerStore.stereoWidthBypassed ? Color.white.opacity(0.28) : PowerampConsolePalette.arcGreen)
                            .frame(width: 5.5, height: 5.5)
                        Text(playerStore.stereoWidthBypassed ? "M/S BYPASSED" : "M/S ACTIVE")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .tracking(0.4)
                    }
                    .foregroundStyle(.white.opacity(playerStore.stereoWidthBypassed ? 0.55 : 0.90))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(
                            playerStore.stereoWidthBypassed
                                ? Color.white.opacity(0.05)
                                : PowerampConsolePalette.arcGreen.opacity(0.14)
                        )
                    )
                    .overlay(
                        Capsule().strokeBorder(
                            playerStore.stereoWidthBypassed
                                ? Color.white.opacity(0.14)
                                : PowerampConsolePalette.arcGreen.opacity(0.45),
                            lineWidth: 0.85
                        )
                    )
                }
                .buttonStyle(.plain)
                .help("Toggle M/S Stereo Expand bypass")

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    Text("LIVE")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .tracking(0.4)
                        .foregroundStyle(.white.opacity(0.42))
                    Text("r \(liveRText)")
                        .foregroundStyle(correlationColor)
                    Text("·")
                        .foregroundStyle(.white.opacity(0.25))
                    Text("S/M \(liveSMText)")
                        .foregroundStyle(.white.opacity(hasLive ? 0.78 : 0.42))
                }
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(PowerampConsolePalette.surfaceElevated))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
                .help("Post-DSP live track correlation and Side/Mid ratio")
            }

            // Line 2: Explicit Target M/S gain law (derived purely from knob + bypass, distinct from Live track telemetry)
            HStack(spacing: 6) {
                Text(playerStore.stereoWidthBypassed ? "TARGET (BYPASSED)" : "TARGET")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .tracking(0.4)
                    .foregroundStyle(.white.opacity(0.40))

                if isNarrow {
                    Text("M \(midText) · S \(sideText) (\(targetDeltaText))")
                } else {
                    Text("Mid \(midText) · Side \(sideText) · S/M \(targetDeltaText)")
                }
            }
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(playerStore.stereoWidthBypassed ? 0.36 : 0.68))
            .padding(.horizontal, 11)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(Color.white.opacity(0.04)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.09), lineWidth: 0.7))
            .help("Target Mid/Side gains applied by the Stereo Expand knob")
        }
    }

    private var correlationColor: Color {
        let r = playerStore.liveStereoCorrelation
        if !playerStore.isPlaying || !playerStore.hasStereoSignal {
            return .white.opacity(0.42)
        }
        if r < 0.0 {
            return Color(hex: "#FF5C5C")
        } else if r < 0.35 {
            return Color(hex: "#FFB347")
        }
        return PowerampConsolePalette.arcGreen
    }
}
