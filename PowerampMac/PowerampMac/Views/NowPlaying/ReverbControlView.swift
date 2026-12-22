//
//  ReverbControlView.swift
//  PowerampMac
//
//  Poweramp-matched Tab 3: Full-pane 7-Knob True-Stereo Dattorro Plate Reverb Console.
//

import SwiftUI

struct ReverbControlView: View {
    @Bindable var playerStore: PlayerStore

    @State private var showSavePresetAlert = false
    @State private var newPresetName = ""

    var body: some View {
        GeometryReader { geo in
            let availW = max(240, geo.size.width)
            let availH = max(240, geo.size.height)
            let isNarrow = availW < 450

            let widthLimitKnob = (availW - (isNarrow ? 36 : 72)) / 3.45
            let heightLimitKnob = (availH - 210) / 3.05
            let knobSize = min(108, max(56, min(widthLimitKnob, heightLimitKnob)))
            let mixKnobSize = min(114, knobSize * 1.06)
            let rowSpacing: CGFloat = availH < 430 ? 10 : 18
            let colSpacing: CGFloat = isNarrow ? 10 : min(34, max(14, (availW - knobSize * 3) / 4.2))

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: rowSpacing) {
                    // Row 1: Damp (green), Filter (green), Fade (green)
                    HStack(spacing: colSpacing) {
                        reverbKnob(
                            title: "Damp",
                            keyPath: \.damp,
                            knobSize: knobSize,
                            arcColor: PowerampConsolePalette.arcGreen,
                            help: "High-frequency tank damping (0.00 bright – 1.00 dark)"
                        )
                        reverbKnob(
                            title: "Filter",
                            keyPath: \.filter,
                            knobSize: knobSize,
                            arcColor: PowerampConsolePalette.arcGreen,
                            help: "Input bandwidth lowpass filter (0.00 warm – 1.00 full)"
                        )
                        reverbKnob(
                            title: "Fade",
                            keyPath: \.fade,
                            knobSize: knobSize,
                            arcColor: PowerampConsolePalette.arcGreen,
                            help: "Decay tail length (0.00 short – 1.00 long)",
                            showsVolumeJumpWarning: true
                        )
                    }

                    // Row 2: Pre-Delay (teal-green), Pre-Delay Mix (green), Size (orange)
                    HStack(spacing: colSpacing) {
                        reverbKnob(
                            title: "Pre-Delay",
                            keyPath: \.preDelay,
                            knobSize: knobSize,
                            arcColor: PowerampConsolePalette.arcTeal,
                            help: "True-stereo pre-delay time (0 – 120 ms)"
                        )
                        reverbKnob(
                            title: "Pre-Delay Mix",
                            keyPath: \.preDelayMix,
                            knobSize: knobSize,
                            arcColor: PowerampConsolePalette.arcGreen,
                            help: "Pre-Delay Mix: early diffused stereo reflection blend"
                        )
                        reverbKnob(
                            title: "Size",
                            keyPath: \.size,
                            knobSize: knobSize,
                            arcColor: PowerampConsolePalette.arcOrange,
                            help: "Plate tank dimensions scaled from 29,761 Hz"
                        )
                    }

                    // Action Pill Row: Reverb | Preset Picker | Save | Reset
                    actionPillRow(isNarrow: isNarrow)
                        .padding(.vertical, 2)

                    // Row 3: Centered Mix knob (cyan)
                    HStack {
                        Spacer()
                        reverbKnob(
                            title: "Mix",
                            keyPath: \.mix,
                            knobSize: mixKnobSize,
                            arcColor: PowerampConsolePalette.arcCyan,
                            help: "Dry / Wet crossfade (0.00 dry – 1.00 wet)",
                            showsVolumeJumpWarning: true
                        )
                        Spacer()
                    }
                }
                .frame(maxWidth: 640)
                .frame(minHeight: availH, alignment: .center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, isNarrow ? 12 : 20)
                .padding(.vertical, 6)
            }
        }
        .alert("Save Reverb Preset", isPresented: $showSavePresetAlert) {
            TextField("Preset Name", text: $newPresetName)
            Button("Save") {
                playerStore.saveCustomReverbPreset(name: newPresetName)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Save the current 7 reverb knob values locally.")
        }
    }

    private func actionPillRow(isNarrow: Bool) -> some View {
        let pad: CGFloat = isNarrow ? 10 : 16
        let spacing: CGFloat = isNarrow ? 6 : 10

        return HStack(spacing: spacing) {
            PowerampPillButton(
                title: "Reverb",
                isActive: playerStore.reverbEnabled,
                activeColor: PowerampConsolePalette.arcGreen,
                horizontalPadding: pad
            ) {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                    playerStore.reverbEnabled.toggle()
                }
            }
            .help("Toggle True-Stereo 64-bit Dattorro Plate Reverb")

            Menu {
                Section("Built-In Presets") {
                    ForEach(ReverbPreset.builtInPresets) { preset in
                        Button {
                            playerStore.selectReverbPreset(preset)
                        } label: {
                            HStack {
                                Text(preset.name)
                                if playerStore.activeMatchingReverbPreset?.id == preset.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                if !playerStore.customReverbPresets.isEmpty {
                    Section("Custom Presets") {
                        ForEach(playerStore.customReverbPresets) { preset in
                            Button {
                                playerStore.selectReverbPreset(preset)
                            } label: {
                                HStack {
                                    Text(preset.name)
                                    if playerStore.activeMatchingReverbPreset?.id == preset.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }

                Divider()

                Button("Save Current as Preset...") {
                    newPresetName = ""
                    showSavePresetAlert = true
                }

                Button("Reset Knobs to Preset") {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                        playerStore.resetReverbToActiveOrDefaultPreset()
                    }
                }

                if !playerStore.customReverbPresets.isEmpty {
                    Menu("Delete Custom Preset") {
                        ForEach(playerStore.customReverbPresets) { preset in
                            Button(preset.name, role: .destructive) {
                                playerStore.deleteCustomReverbPreset(id: preset.id)
                            }
                        }
                    }

                    Button("Clear All Custom Presets", role: .destructive) {
                        playerStore.resetAllCustomReverbPresets()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(playerStore.currentReverbPresetLabel)
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.60))
                }
                .foregroundStyle(.white.opacity(0.90))
                .padding(.horizontal, isNarrow ? 10 : 16)
                .frame(minWidth: isNarrow ? 92 : 124)
                .frame(height: 34)
                .background(Capsule().fill(PowerampConsolePalette.surfaceElevated))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 1.0))
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: false, vertical: true)
            .help("Select, save, or manage Plate Reverb presets")

            PowerampPillButton(
                title: "Save",
                isActive: false,
                horizontalPadding: pad
            ) {
                newPresetName = ""
                showSavePresetAlert = true
            }
            .help("Save current reverb knob settings as a custom preset")

            PowerampPillButton(
                title: "Reset",
                isActive: false,
                horizontalPadding: pad
            ) {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    playerStore.resetReverbToActiveOrDefaultPreset()
                }
            }
            .help("Reset reverb knobs to the active preset defaults")
        }
    }

    private func reverbKnob(
        title: String,
        keyPath: WritableKeyPath<ReverbParameters, Double>,
        knobSize: CGFloat,
        arcColor: Color,
        help: String,
        showsVolumeJumpWarning: Bool = false
    ) -> some View {
        PowerampRotaryKnob(
            title: title,
            value: Binding(
                get: { playerStore.reverbParameters[keyPath: keyPath] },
                set: { playerStore.reverbParameters[keyPath: keyPath] = $0 }
            ),
            range: 0.0...1.0,
            defaultValue: playerStore.defaultReverbValue(for: keyPath),
            knobSize: knobSize,
            arcColor: arcColor,
            isActive: playerStore.reverbEnabled,
            isDisabled: false,
            isBipolar: false,
            stepPrecision: 0.01,
            valueFormatter: { String(format: "%.2f", $0) },
            dialHelp: help,
            numericInput: .unitNormalized(title: title, showsVolumeJumpWarning: showsVolumeJumpWarning)
        )
        .frame(maxWidth: .infinity)
    }
}
