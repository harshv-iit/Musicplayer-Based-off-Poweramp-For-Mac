//
//  SettingsView.swift
//  PowerampMac
//
//  Native macOS dark matte Settings window featuring Poweramp-style ReplayGain controls,
//  live Stage 1 math readout, and lyrics priority info.
//

import SwiftUI

struct SettingsView: View {
    @Bindable var playerStore: PlayerStore
    var onRebuildArtworkCache: (() -> Void)? = nil
    @State private var numericInputCoordinator = PowerampNumericInputCoordinator()
    @State private var showNewSubProfileAlert = false
    @State private var showRenameSubProfileAlert = false
    @State private var subProfileNameDraft = ""

    var body: some View {
        ZStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    header

                    outputProfilesCard

                    bitPerfectDACCard

                    replayGainCard

                    iso226LoudnessCard

                    fadeCrossfadeCard

                    lyricsCard

                    artworkCacheCard
                }
                .padding(20)
            }
            .frame(minWidth: 500, idealWidth: 540, minHeight: 540, idealHeight: 680)
            .background(PowerampConsolePalette.consoleBackground)
            .preferredColorScheme(.dark)
            .environment(\.numericInputCoordinator, numericInputCoordinator)
            .alert("New Sub-Profile", isPresented: $showNewSubProfileAlert) {
                TextField("e.g. Moondrop LAN", text: $subProfileNameDraft)
                Button("Create") {
                    let trimmed = subProfileNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    playerStore.outputProfileManager.addSubProfile(
                        name: trimmed,
                        snapshot: playerStore.captureCurrentDSPSnapshot()
                    )
                    subProfileNameDraft = ""
                }
                Button("Cancel", role: .cancel) {
                    subProfileNameDraft = ""
                }
            } message: {
                Text("Saves your current EQ, ISO 226, stereo, and reverb settings under the active output device.")
            }
            .alert("Rename Sub-Profile", isPresented: $showRenameSubProfileAlert) {
                TextField("Profile name", text: $subProfileNameDraft)
                Button("Save") {
                    guard let activeID = playerStore.outputProfileManager.activeSubProfile?.id else { return }
                    playerStore.outputProfileManager.renameSubProfile(id: activeID, newName: subProfileNameDraft)
                    subProfileNameDraft = ""
                }
                Button("Cancel", role: .cancel) {
                    subProfileNameDraft = ""
                }
            } message: {
                Text("Choose a new name for this sub-profile on the active output device.")
            }

            if let request = numericInputCoordinator.activeRequest {
                PowerampNumericInputDialog(
                    spec: request,
                    onDismiss: {
                        numericInputCoordinator.dismiss()
                    }
                )
                .id(request.id)
                .zIndex(50)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(PowerampConsolePalette.surfaceCard)
                    .frame(width: 34, height: 34)
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(PowerampConsolePalette.arcGreen)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
            )

            VStack(alignment: .leading, spacing: 1) {
                Text("Audio & Playback Settings")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text("ReplayGain Stage 1 preamp, ISO 226:2023 loudness, fade/crossfade transitions, and lyrics")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
            }

            Spacer()
        }
    }

    // MARK: - Bit-Perfect DAC Mode Section

    private var bitPerfectDACCard: some View {
        let status = playerStore.bitPerfectManager.status
        let isEnabled = status.isEnabled
        let badgeText: String = !isEnabled ? "DSP" : (status.hasExclusiveLock ? "BIT-PERFECT" : "DIRECT")
        let badgeColor: Color = !isEnabled
            ? .white.opacity(0.45)
            : (status.hasExclusiveLock ? PowerampConsolePalette.arcGreen : PowerampConsolePalette.arcCyan)
        let badgeBg: Color = !isEnabled
            ? Color.white.opacity(0.08)
            : badgeColor.opacity(0.16)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text("Bit-Perfect DAC")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)

                        Text(badgeText)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(badgeColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(badgeBg))
                    }

                    Text("Direct unity bypass (no DSP, fades, or software volume) with CoreAudio exclusive DAC lock")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.48))
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { playerStore.bitPerfectManager.isEnabled },
                    set: { playerStore.setBitPerfectEnabled($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(PowerampConsolePalette.arcGreen)
            }

            Divider().opacity(0.18)

            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Integer Mode (Physical Format)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(isEnabled ? 0.88 : 0.38))
                    Text("Switches the DAC stream to native integer PCM matching the track sample rate")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(isEnabled ? 0.44 : 0.26))
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { playerStore.bitPerfectManager.preferIntegerMode },
                    set: { playerStore.setBitPerfectIntegerMode($0) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(PowerampConsolePalette.arcCyan)
                .disabled(!isEnabled)
            }

            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Target DAC")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                    Text("Explicitly locks Hog Mode and engine output to this device")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.44))
                }

                Spacer()

                Picker("Target DAC", selection: Binding(
                    get: { playerStore.bitPerfectManager.selectedDeviceID },
                    set: { playerStore.setBitPerfectTargetDevice($0) }
                )) {
                    Text("System Default").tag(UInt32(0))
                    ForEach(playerStore.bitPerfectManager.availableOutputDevices) { device in
                        Text(device.name).tag(device.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 190)
            }
            .onAppear {
                playerStore.refreshBitPerfectOutputDevices()
            }

            HStack(spacing: 8) {
                readoutChip(
                    label: "LOCK",
                    value: status.hasExclusiveLock ? "EXCLUSIVE" : "SHARED",
                    valueColor: status.hasExclusiveLock ? PowerampConsolePalette.arcGreen : .white.opacity(0.72)
                )

                readoutChip(
                    label: "RATE",
                    value: status.rateReadout,
                    valueColor: status.isSampleRateExactMatch ? PowerampConsolePalette.arcGreen : PowerampConsolePalette.arcOrange
                )

                readoutChip(
                    label: "FORMAT",
                    value: status.activePhysicalFormatLabel,
                    valueColor: status.isIntegerFormatActive ? PowerampConsolePalette.arcCyan : .white.opacity(0.72)
                )

                readoutChip(
                    label: "PATH",
                    value: isEnabled ? "DIRECT" : "DSP",
                    valueColor: isEnabled ? PowerampConsolePalette.arcGreen : .white.opacity(0.72)
                )
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "hifispeaker.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(isEnabled ? PowerampConsolePalette.arcGreen : .white.opacity(0.45))
                    Text("Locked: \(status.activeDeviceName)  ·  Engine: \(status.boundEngineDeviceName)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.84))
                        .lineLimit(1)
                    if status.lastBindOSStatus != 0 {
                        Text("(err \(status.lastBindOSStatus))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(PowerampConsolePalette.arcOrange)
                    }
                }

                if let message = status.statusMessage, !message.isEmpty {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.48))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(PowerampConsolePalette.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
        )
    }

    // MARK: - Output Device Profiles Section

    private var outputProfilesCard: some View {
        let manager = playerStore.outputProfileManager
        let activeIdentity = manager.activeIdentity
        let activeRecord = manager.activeRecord
        let activeSub = manager.activeSubProfile
        let subProfiles = activeRecord?.subProfiles ?? []
        let savedDevices = manager.savedDevicesSorted

        return VStack(alignment: .leading, spacing: 14) {
            // Header row: Title + Active Badge + Reset to Flat
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text("Output Profiles")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)

                        Text(manager.autoSwitchEnabled ? "AUTO" : "MANUAL")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(manager.autoSwitchEnabled ? PowerampConsolePalette.arcGreen : Color.white.opacity(0.45))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(
                                    manager.autoSwitchEnabled
                                        ? PowerampConsolePalette.arcGreen.opacity(0.16)
                                        : Color.white.opacity(0.08)
                                )
                            )
                    }

                    Text("Per-device EQ, ISO 226, stereo & reverb profiles with sub-profiles for shared 3.5 mm jacks")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.48))
                }

                Spacer()

                Button("Reset to Flat") {
                    manager.resetActiveToFlat()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(PowerampConsolePalette.surfaceCard))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                .help("Reset active sub-profile to Safe Flat defaults")
            }

            // Active Hardware Endpoint Banner
            HStack(spacing: 10) {
                Image(systemName: "headphones")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PowerampConsolePalette.arcCyan)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(PowerampConsolePalette.arcCyan.opacity(0.14))
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text("ACTIVE OUTPUT")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .tracking(0.6)
                        .foregroundStyle(.white.opacity(0.42))
                    Text(activeIdentity?.displayLabel ?? "Detecting output...")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }

                Spacer()

                if let subName = activeSub?.name {
                    Text(subName)
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(PowerampConsolePalette.arcGreen)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(PowerampConsolePalette.arcGreen.opacity(0.14)))
                        .overlay(Capsule().strokeBorder(PowerampConsolePalette.arcGreen.opacity(0.32), lineWidth: 0.75))
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(hex: "#0D0E11"))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75)
            )

            // Sub-Profile Pills + One-Click Switching
            if !subProfiles.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("SUB-PROFILES")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .tracking(0.6)
                            .foregroundStyle(.white.opacity(0.48))

                        Spacer()

                        HStack(spacing: 6) {
                            Button("+ New") {
                                subProfileNameDraft = ""
                                showNewSubProfileAlert = true
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(PowerampConsolePalette.arcGreen)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(PowerampConsolePalette.arcGreen.opacity(0.14)))
                            .overlay(Capsule().strokeBorder(PowerampConsolePalette.arcGreen.opacity(0.32), lineWidth: 0.75))

                            Button("Rename") {
                                subProfileNameDraft = activeSub?.name ?? ""
                                showRenameSubProfileAlert = true
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(PowerampConsolePalette.surfaceCard))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
                            .disabled(activeSub == nil)

                            Button("Duplicate") {
                                guard let activeID = activeSub?.id else { return }
                                manager.duplicateSubProfile(id: activeID)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(PowerampConsolePalette.surfaceCard))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
                            .disabled(activeSub == nil)

                            Button("Delete") {
                                guard let activeID = activeSub?.id else { return }
                                manager.deleteSubProfile(id: activeID)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(subProfiles.count > 1 ? PowerampConsolePalette.arcOrange : .white.opacity(0.28))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(PowerampConsolePalette.surfaceCard))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75))
                            .disabled(subProfiles.count <= 1 || activeSub == nil)
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(subProfiles) { sub in
                                let isSelected = sub.id == activeSub?.id
                                Button {
                                    manager.selectSubProfile(id: sub.id)
                                } label: {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(isSelected ? PowerampConsolePalette.arcGreen : Color.white.opacity(0.25))
                                            .frame(width: 6, height: 6)
                                        Text(sub.name)
                                            .font(.system(size: 11.5, weight: isSelected ? .bold : .medium, design: .rounded))
                                            .foregroundStyle(isSelected ? .white : .white.opacity(0.72))
                                    }
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule().fill(
                                            isSelected
                                                ? PowerampConsolePalette.arcGreen.opacity(0.20)
                                                : PowerampConsolePalette.surfaceCard
                                        )
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            isSelected ? PowerampConsolePalette.arcGreen.opacity(0.55) : Color.white.opacity(0.12),
                                            lineWidth: 0.85
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            Divider().opacity(0.18)

            // Auto-Switch & Auto-Save Toggles
            HStack(spacing: 18) {
                Toggle(isOn: Binding(
                    get: { manager.autoSwitchEnabled },
                    set: { manager.autoSwitchEnabled = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Auto-Switch")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.88))
                        Text("Load profile on device change")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.42))
                    }
                }
                .toggleStyle(.switch)
                .tint(PowerampConsolePalette.arcGreen)

                Spacer()

                Toggle(isOn: Binding(
                    get: { manager.autoSaveEnabled },
                    set: { manager.autoSaveEnabled = $0 }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Auto-Save live tweaks")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.88))
                        Text("Persist EQ, stereo & reverb edits")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.42))
                    }
                }
                .toggleStyle(.switch)
                .tint(PowerampConsolePalette.arcCyan)
            }

            // Saved Hardware Endpoints Summary
            if !savedDevices.isEmpty {
                Divider().opacity(0.18)

                VStack(alignment: .leading, spacing: 6) {
                    Text("SAVED ENDPOINTS (\(savedDevices.count))")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .tracking(0.6)
                        .foregroundStyle(.white.opacity(0.48))

                    ForEach(savedDevices) { device in
                        let isCurrent = device.hardwareKey == activeIdentity?.hardwareKey
                        HStack(spacing: 8) {
                            Circle()
                                .fill(isCurrent ? PowerampConsolePalette.arcGreen : Color.white.opacity(0.22))
                                .frame(width: 6, height: 6)
                            Text(device.displayLabel)
                                .font(.system(size: 11.5, weight: isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? .white : .white.opacity(0.70))
                                .lineLimit(1)
                            Spacer()
                            Text("\(device.subProfiles.count) \(device.subProfiles.count == 1 ? "profile" : "profiles") · \(device.subProfiles.map(\.name).joined(separator: ", "))")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: 230, alignment: .trailing)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(PowerampConsolePalette.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
        )
    }

    // MARK: - ReplayGain Section

    private var replayGainCard: some View {
        let rg = playerStore.replayGainSettings
        let controlsDisabled = !rg.enabled

        return VStack(alignment: .leading, spacing: 14) {
            // Card title row: ReplayGain ON/OFF + Reset
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text("ReplayGain")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)

                        Text(rg.enabled ? "ON" : "OFF")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(rg.enabled ? PowerampConsolePalette.arcGreen : Color.white.opacity(0.45))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(
                                    rg.enabled
                                        ? PowerampConsolePalette.arcGreen.opacity(0.16)
                                        : Color.white.opacity(0.08)
                                )
                            )
                    }

                    Text("Normalized to −18 LUFS (Opus R128 +5.0 dB shift applied automatically)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.48))
                }

                Spacer()

                Button("Reset") {
                    playerStore.resetReplayGainSettings()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(PowerampConsolePalette.surfaceCard))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                .help("Reset ReplayGain controls to defaults")

                Toggle("", isOn: Binding(
                    get: { playerStore.replayGainSettings.enabled },
                    set: { playerStore.replayGainSettings.enabled = $0 }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(PowerampConsolePalette.arcGreen)
            }

            Divider().opacity(0.18)

            // Mode Picker
            HStack {
                Text("Mode")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(controlsDisabled ? 0.38 : 0.88))

                Spacer()

                Picker("ReplayGain Mode", selection: Binding(
                    get: { playerStore.replayGainSettings.mode },
                    set: { playerStore.replayGainSettings.mode = $0 }
                )) {
                    ForEach(ReplayGainMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 220)
                .disabled(controlsDisabled)
            }

            // RG Preamp Slider + Right-Click Numeric Readout
            preampSliderRow(
                title: "RG Preamp",
                subtitle: "Stacked on top of detected RG / R128 tag gain",
                value: Binding(
                    get: { playerStore.replayGainSettings.rgPreampDB },
                    set: { playerStore.replayGainSettings.rgPreampDB = $0 }
                ),
                disabled: controlsDisabled,
                accentColor: PowerampConsolePalette.arcGreen
            )

            // No-RG (Untagged) Preamp Slider + Right-Click Numeric Readout
            preampSliderRow(
                title: "No-RG Preamp",
                subtitle: "Applied only when RG is enabled and file has no usable tag",
                value: Binding(
                    get: { playerStore.replayGainSettings.untaggedPreampDB },
                    set: { playerStore.replayGainSettings.untaggedPreampDB = $0 }
                ),
                disabled: controlsDisabled,
                accentColor: PowerampConsolePalette.arcCyan
            )

            // Prevent Clipping (Peak) Toggle
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Prevent Clipping (Peak)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(controlsDisabled ? 0.38 : 0.88))
                    Text("Clamps net Stage 1 gain to ≤ −20·log10(peak) when peak tag > 0")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(controlsDisabled ? 0.28 : 0.48))
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { playerStore.replayGainSettings.preventClipping },
                    set: { playerStore.replayGainSettings.preventClipping = $0 }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(PowerampConsolePalette.arcOrange)
                .disabled(controlsDisabled)
            }

            Divider().opacity(0.18)

            // Compact Live Active Track Breakdown Readout
            activeTrackReadout
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(PowerampConsolePalette.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
        )
    }

    private func preampSliderRow(
        title: String,
        subtitle: String,
        value: Binding<Double>,
        disabled: Bool,
        accentColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(disabled ? 0.38 : 0.88))
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(disabled ? 0.26 : 0.44))
                }

                Spacer()

                Text(formatSignedDB(value.wrappedValue))
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(disabled ? .white.opacity(0.32) : .white)
                    .frame(minWidth: 74, alignment: .trailing)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(PowerampConsolePalette.surfaceCard)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                disabled ? Color.white.opacity(0.06) : accentColor.opacity(0.35),
                                lineWidth: 0.75
                            )
                    )
                    .powerampNumericInput(
                        coordinator: numericInputCoordinator,
                        enabled: !disabled
                    ) {
                        PowerampNumericInputConfig.decibels(
                            title: title,
                            minDB: ReplayGainSettings.minPreampDB,
                            maxDB: ReplayGainSettings.maxPreampDB,
                            showsVolumeJumpWarning: true
                        ).makeSpec(
                            fallbackTitle: title,
                            currentInternalValue: value.wrappedValue,
                            internalRange: ReplayGainSettings.minPreampDB...ReplayGainSettings.maxPreampDB,
                            onCommitInternal: { newVal in
                                value.wrappedValue = newVal
                            }
                        )
                    }
                    .help("Right-click to type an exact dB value (−16.0 to +16.0 dB)")
            }

            HStack(spacing: 8) {
                Text("−16")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.34))
                    .frame(width: 24, alignment: .leading)

                Slider(
                    value: value,
                    in: ReplayGainSettings.minPreampDB...ReplayGainSettings.maxPreampDB,
                    step: 0.1
                )
                .tint(accentColor)
                .disabled(disabled)

                Text("+16")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.34))
                    .frame(width: 24, alignment: .trailing)
            }
        }
    }

    private var activeTrackReadout: some View {
        let b = playerStore.currentReplayGainBreakdown
        let trackTitle = playerStore.currentTrack?.title

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("ACTIVE TRACK STAGE 1 MATH")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.48))

                Spacer()

                if let trackTitle {
                    Text(trackTitle)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 240, alignment: .trailing)
                } else {
                    Text("No track loaded")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.36))
                }
            }

            HStack(spacing: 8) {
                readoutChip(
                    label: "TAG",
                    value: b.hasUsableTag && b.rawTagGainDB != nil
                        ? "\(b.selectedTagSource) \(formatSignedDB(b.rawTagGainDB!))"
                        : b.selectedTagSource,
                    valueColor: b.isEnabled ? .white : .white.opacity(0.45)
                )

                readoutChip(
                    label: "USER",
                    value: formatSignedDB(b.userPreampDB),
                    valueColor: b.isEnabled && abs(b.userPreampDB) >= 0.05
                        ? PowerampConsolePalette.arcCyan
                        : .white.opacity(0.72)
                )

                readoutChip(
                    label: "PEAK",
                    value: b.peak.map { String(format: "%.4f", $0) } ?? "—",
                    valueColor: b.wasClipped ? PowerampConsolePalette.arcOrange : .white.opacity(0.78)
                )
            }

            HStack(spacing: 8) {
                readoutChip(
                    label: "CLAMP",
                    value: b.wasClipped ? formatSignedDB(b.clippingClampDB) : "0.0 dB",
                    valueColor: b.wasClipped ? PowerampConsolePalette.arcOrange : .white.opacity(0.55)
                )

                readoutChip(
                    label: "NET STAGE 1",
                    value: "\(formatSignedDB(b.finalGainDB))  (\(String(format: "%.3f×", b.linearGain)))",
                    valueColor: !b.isEnabled
                        ? .white.opacity(0.45)
                        : (b.wasClipped ? PowerampConsolePalette.arcOrange : PowerampConsolePalette.arcGreen)
                )
            }

            if b.isOpusR128 && abs(b.opusHeaderOutputGainDB) >= 0.005 {
                Text(String(format: "Includes OpusHead output_gain %+.2f dB once (never double-applied).", b.opusHeaderOutputGainDB))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.42))
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(hex: "#0D0E11"))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75)
        )
    }

    private func readoutChip(label: String, value: String, valueColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .tracking(0.5)
                .foregroundStyle(.white.opacity(0.38))
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.white.opacity(0.04))
        )
    }

    // MARK: - ISO 226:2023 Adaptive Loudness Section

    private var iso226LoudnessCard: some View {
        let iso = playerStore.iso226Settings
        let readout = playerStore.currentISO226Readout
        let controlsDisabled = !iso.enabled

        return VStack(alignment: .leading, spacing: 14) {
            // Card header row: Title + ON/OFF badge + Reset + Master switch
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text("Adaptive Loudness (ISO 226:2023)")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)

                        Text(iso.enabled ? (readout.isHeadroomActive ? "HEADROOM" : "ON") : "OFF")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(
                                !iso.enabled
                                    ? Color.white.opacity(0.45)
                                    : (readout.isHeadroomActive ? PowerampConsolePalette.arcOrange : PowerampConsolePalette.arcGreen)
                            )
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(
                                    !iso.enabled
                                        ? Color.white.opacity(0.08)
                                        : (readout.isHeadroomActive ? PowerampConsolePalette.arcOrange : PowerampConsolePalette.arcGreen).opacity(0.16)
                                )
                            )
                    }

                    Text("Stage 3 equal-loudness compensation fitted with 4 cascaded 64-bit RBJ biquads")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.48))
                }

                Spacer()

                Button("Reset") {
                    playerStore.resetISO226Settings()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(PowerampConsolePalette.surfaceCard))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                .help("Reset Adaptive Loudness controls to defaults")

                Toggle("", isOn: Binding(
                    get: { playerStore.iso226Settings.enabled },
                    set: { playerStore.iso226Settings.enabled = $0 }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(PowerampConsolePalette.arcGreen)
            }

            Divider().opacity(0.18)

            // Compact live curve preview (20 Hz – 20 kHz, log axis, 0 dB midline)
            ISO226CurvePreviewView(
                points: playerStore.iso226CurvePoints,
                enabled: iso.enabled,
                isHeadroomActive: readout.isHeadroomActive
            )
            .frame(height: 92)

            // Live Status Readout
            iso226StatusReadout(readout: readout)

            Divider().opacity(0.18)

            // Mode Picker
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Compensation Mode")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(controlsDisabled ? 0.38 : 0.88))
                    Text("Quiet Only boosts below reference; Bidirectional also cuts above")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(controlsDisabled ? 0.26 : 0.44))
                }

                Spacer()

                Picker("Compensation Mode", selection: Binding(
                    get: { playerStore.iso226Settings.compensationMode },
                    set: { playerStore.iso226Settings.compensationMode = $0 }
                )) {
                    ForEach(ISO226CompensationMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 260)
                .disabled(controlsDisabled)
            }

            Divider().opacity(0.18)

            // Tracking Toggles
            Text("LEVEL TRACKING")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(controlsDisabled ? 0.28 : 0.48))

            isoToggleRow(
                title: "Use Manual SPL Override",
                subtitle: "Overrides dynamic volume tracking with a fixed listening level",
                isOn: Binding(
                    get: { playerStore.iso226Settings.useManualSPL },
                    set: { playerStore.iso226Settings.useManualSPL = $0 }
                ),
                disabled: controlsDisabled,
                tint: PowerampConsolePalette.arcOrange
            )

            if iso.useManualSPL {
                isoNumericSliderRow(
                    title: "Manual SPL",
                    subtitle: "Fixed assumed listening level",
                    value: Binding(
                        get: { playerStore.iso226Settings.manualSPL },
                        set: { playerStore.iso226Settings.manualSPL = $0 }
                    ),
                    range: ISO226LoudnessSettings.manualSPLRange,
                    step: 0.5,
                    unitSuffix: "dB SPL",
                    readoutText: String(format: "%.1f dB", iso.manualSPL),
                    minLabel: "40",
                    maxLabel: "110",
                    maxDecimals: 1,
                    disabled: controlsDisabled,
                    accentColor: PowerampConsolePalette.arcOrange
                )
            } else {
                isoToggleRow(
                    title: "Track App Volume",
                    subtitle: "Includes PowerampMac Master Volume (dB)",
                    isOn: Binding(
                        get: { playerStore.iso226Settings.trackAppVolume },
                        set: { playerStore.iso226Settings.trackAppVolume = $0 }
                    ),
                    disabled: controlsDisabled,
                    tint: PowerampConsolePalette.arcGreen
                )

                isoToggleRow(
                    title: "Track macOS System Volume",
                    subtitle: "Reads active output device volume via CoreAudio (0 dB if fixed/unavailable)",
                    isOn: Binding(
                        get: { playerStore.iso226Settings.trackSystemVolume },
                        set: { playerStore.iso226Settings.trackSystemVolume = $0 }
                    ),
                    disabled: controlsDisabled,
                    tint: PowerampConsolePalette.arcCyan
                )

                isoToggleRow(
                    title: "Track ReplayGain Delta",
                    subtitle: "RG ON: uses RG Preamp + Clipping Clamp; RG OFF: uses raw tag delta",
                    isOn: Binding(
                        get: { playerStore.iso226Settings.trackReplayGain },
                        set: { playerStore.iso226Settings.trackReplayGain = $0 }
                    ),
                    disabled: controlsDisabled,
                    tint: PowerampConsolePalette.arcGreen
                )
            }

            Divider().opacity(0.18)

            // Core Sliders
            Text("CURVE CALIBRATION")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(controlsDisabled ? 0.28 : 0.48))

            isoNumericSliderRow(
                title: "Calibration SPL",
                subtitle: "Peak 0 dBFS sine sensitivity (pair with Program Offset for average music SPL)",
                value: Binding(
                    get: { playerStore.iso226Settings.calibrationSPL },
                    set: { playerStore.iso226Settings.calibrationSPL = $0 }
                ),
                range: ISO226LoudnessSettings.calibrationSPLRange,
                step: 0.5,
                unitSuffix: "dB",
                readoutText: String(format: "%.1f dB", iso.calibrationSPL),
                minLabel: "70",
                maxLabel: "130",
                maxDecimals: 1,
                disabled: controlsDisabled || iso.useManualSPL,
                accentColor: PowerampConsolePalette.arcCyan
            )

            isoNumericSliderRow(
                title: "Program Offset",
                subtitle: "Music crest / LUFS offset relative to 0 dBFS sine (default −18.0 dB)",
                value: Binding(
                    get: { playerStore.iso226Settings.programOffsetDB },
                    set: { playerStore.iso226Settings.programOffsetDB = $0 }
                ),
                range: ISO226LoudnessSettings.programOffsetDBRange,
                step: 0.5,
                unitSuffix: "dB",
                readoutText: formatSignedDB(iso.programOffsetDB),
                minLabel: "−30",
                maxLabel: "0",
                maxDecimals: 1,
                disabled: controlsDisabled || iso.useManualSPL,
                accentColor: PowerampConsolePalette.arcCyan
            )

            isoNumericSliderRow(
                title: "Reference Phon",
                subtitle: "Neutral flat anchor contour (default 83 phon)",
                value: Binding(
                    get: { playerStore.iso226Settings.referencePhon },
                    set: { playerStore.iso226Settings.referencePhon = $0 }
                ),
                range: ISO226LoudnessSettings.referencePhonRange,
                step: 0.5,
                unitSuffix: "phon",
                readoutText: String(format: "%.1f phon", iso.referencePhon),
                minLabel: "60",
                maxLabel: "95",
                maxDecimals: 1,
                disabled: controlsDisabled,
                accentColor: PowerampConsolePalette.arcGreen
            )

            isoNumericSliderRow(
                title: "Strength",
                subtitle: "Overall compensation intensity scaling",
                value: Binding(
                    get: { playerStore.iso226Settings.strengthPercent },
                    set: { playerStore.iso226Settings.strengthPercent = $0 }
                ),
                range: ISO226LoudnessSettings.strengthPercentRange,
                step: 1.0,
                unitSuffix: "%",
                readoutText: String(format: "%.0f%%", iso.strengthPercent),
                minLabel: "0%",
                maxLabel: "150%",
                maxDecimals: 0,
                disabled: controlsDisabled,
                accentColor: PowerampConsolePalette.arcGreen
            )

            isoNumericSliderRow(
                title: "Smoothing",
                subtitle: "Click-free coefficient & gain transition time",
                value: Binding(
                    get: { playerStore.iso226Settings.smoothingMs },
                    set: { playerStore.iso226Settings.smoothingMs = $0 }
                ),
                range: ISO226LoudnessSettings.smoothingMsRange,
                step: 5.0,
                unitSuffix: "ms",
                readoutText: "\(Int(iso.smoothingMs.rounded())) ms",
                minLabel: "10",
                maxLabel: "250",
                maxDecimals: 0,
                disabled: controlsDisabled,
                accentColor: PowerampConsolePalette.arcCyan
            )

            Divider().opacity(0.18)

            // Band Customization
            Text("BAND CUSTOMIZATION")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(controlsDisabled ? 0.28 : 0.48))

            isoToggleRow(
                title: "Low-End Compensation (< 1 kHz)",
                subtitle: "Applies 60 Hz shelf & 220 Hz low-mid peaking compensation",
                isOn: Binding(
                    get: { playerStore.iso226Settings.bassEnabled },
                    set: { playerStore.iso226Settings.bassEnabled = $0 }
                ),
                disabled: controlsDisabled,
                tint: PowerampConsolePalette.arcGreen
            )

            isoNumericSliderRow(
                title: "Bass Scale",
                subtitle: "Scales low-end ISO 226 compensation independently",
                value: Binding(
                    get: { playerStore.iso226Settings.bassScalePercent },
                    set: { playerStore.iso226Settings.bassScalePercent = $0 }
                ),
                range: ISO226LoudnessSettings.bandScalePercentRange,
                step: 1.0,
                unitSuffix: "%",
                readoutText: String(format: "%.0f%%", iso.bassScalePercent),
                minLabel: "0%",
                maxLabel: "150%",
                maxDecimals: 0,
                disabled: controlsDisabled || !iso.bassEnabled,
                accentColor: PowerampConsolePalette.arcGreen
            )

            isoToggleRow(
                title: "High-End Compensation (> 1 kHz)",
                subtitle: "Applies 3.15 kHz presence & 10 kHz air shelf compensation",
                isOn: Binding(
                    get: { playerStore.iso226Settings.trebleEnabled },
                    set: { playerStore.iso226Settings.trebleEnabled = $0 }
                ),
                disabled: controlsDisabled,
                tint: PowerampConsolePalette.arcCyan
            )

            isoNumericSliderRow(
                title: "Treble Scale",
                subtitle: "Scales high-end ISO 226 compensation independently",
                value: Binding(
                    get: { playerStore.iso226Settings.trebleScalePercent },
                    set: { playerStore.iso226Settings.trebleScalePercent = $0 }
                ),
                range: ISO226LoudnessSettings.bandScalePercentRange,
                step: 1.0,
                unitSuffix: "%",
                readoutText: String(format: "%.0f%%", iso.trebleScalePercent),
                minLabel: "0%",
                maxLabel: "150%",
                maxDecimals: 0,
                disabled: controlsDisabled || !iso.trebleEnabled,
                accentColor: PowerampConsolePalette.arcCyan
            )

            Divider().opacity(0.18)

            // Safety Controls
            Text("SAFETY & HEADROOM")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(controlsDisabled ? 0.28 : 0.48))

            isoToggleRow(
                title: "Auto-Headroom Protection",
                subtitle: "Pulls gain down when boost exceeds upstream negative headroom (App Vol, Stage 1 RG, PEQ preamp; never fed back into SPL)",
                isOn: Binding(
                    get: { playerStore.iso226Settings.autoHeadroom },
                    set: { playerStore.iso226Settings.autoHeadroom = $0 }
                ),
                disabled: controlsDisabled,
                tint: PowerampConsolePalette.arcOrange
            )

            isoNumericSliderRow(
                title: "Max Boost",
                subtitle: "Upper gain clamp for quiet listening compensation",
                value: Binding(
                    get: { playerStore.iso226Settings.maxBoostDB },
                    set: { playerStore.iso226Settings.maxBoostDB = $0 }
                ),
                range: ISO226LoudnessSettings.maxBoostDBRange,
                step: 0.5,
                unitSuffix: "dB",
                readoutText: formatSignedDB(iso.maxBoostDB),
                minLabel: "0",
                maxLabel: "+18",
                maxDecimals: 1,
                showsVolumeJumpWarning: true,
                disabled: controlsDisabled,
                accentColor: PowerampConsolePalette.arcOrange
            )

            isoNumericSliderRow(
                title: "Max Cut",
                subtitle: "Lower gain clamp for loud listening compensation",
                value: Binding(
                    get: { playerStore.iso226Settings.maxCutDB },
                    set: { playerStore.iso226Settings.maxCutDB = $0 }
                ),
                range: ISO226LoudnessSettings.maxCutDBRange,
                step: 0.5,
                unitSuffix: "dB",
                readoutText: formatSignedDB(iso.maxCutDB),
                minLabel: "−12",
                maxLabel: "0",
                maxDecimals: 1,
                disabled: controlsDisabled,
                accentColor: PowerampConsolePalette.arcCyan
            )
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(PowerampConsolePalette.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
        )
    }

    private func iso226StatusReadout(readout: ISO226Readout) -> some View {
        let sysSourceText: String = readout.systemVolAvailable
            ? String(format: "%@ %.1f dB", readout.systemVolDBSource.label, readout.systemVolDB)
            : "Fixed / Unavailable"

        let formulaLine: String = readout.useManualSPL
            ? String(format: "Manual SPL override: %.1f dB SPL", readout.estimatedSPL)
            : String(
                format: "Est. SPL = %.1f + (%.1f) + (%.1f) + (%.1f) + (%.1f) = %.1f dB",
                readout.calibrationSPL,
                readout.programOffsetDB,
                readout.effectiveAppVolDB,
                readout.effectiveSysVolDB,
                readout.effectiveRGDeltaDB,
                readout.estimatedSPL
            )

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("LIVE ISO 226:2023 READOUT")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.48))

                Spacer()

                Text(sysSourceText)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(
                        readout.systemVolAvailable
                            ? PowerampConsolePalette.arcCyan.opacity(0.85)
                            : .white.opacity(0.42)
                    )
                    .lineLimit(1)
            }

            HStack(spacing: 8) {
                readoutChip(
                    label: readout.useManualSPL ? "MANUAL SPL" : "EST. SPL",
                    value: String(format: "%.1f dB", readout.estimatedSPL),
                    valueColor: readout.enabled ? .white : .white.opacity(0.45)
                )

                readoutChip(
                    label: "REF PHON",
                    value: String(format: "%.1f", readout.referencePhon),
                    valueColor: readout.enabled ? .white.opacity(0.88) : .white.opacity(0.45)
                )

                readoutChip(
                    label: "MODE",
                    value: readout.mode.shortName,
                    valueColor: readout.enabled ? PowerampConsolePalette.arcCyan : .white.opacity(0.45)
                )

                readoutChip(
                    label: "HEADROOM",
                    value: formatSignedDB(readout.autoHeadroomDB),
                    valueColor: readout.isHeadroomActive ? PowerampConsolePalette.arcOrange : .white.opacity(0.55)
                )
            }

            HStack(spacing: 8) {
                readoutChip(
                    label: "SUB ~60 Hz",
                    value: formatSignedDB(readout.subDeltaDB),
                    valueColor: readout.enabled && abs(readout.subDeltaDB) >= 0.05
                        ? PowerampConsolePalette.arcGreen
                        : .white.opacity(0.52)
                )

                readoutChip(
                    label: "PRES ~3.15k",
                    value: formatSignedDB(readout.presenceDeltaDB),
                    valueColor: readout.enabled && abs(readout.presenceDeltaDB) >= 0.05
                        ? PowerampConsolePalette.arcCyan
                        : .white.opacity(0.52)
                )

                readoutChip(
                    label: "AIR ~10 kHz",
                    value: formatSignedDB(readout.airDeltaDB),
                    valueColor: readout.enabled && abs(readout.airDeltaDB) >= 0.05
                        ? PowerampConsolePalette.arcCyan
                        : .white.opacity(0.52)
                )
            }

            Text(formulaLine)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.white.opacity(readout.enabled ? 0.56 : 0.34))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(hex: "#0D0E11"))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75)
        )
    }

    private func isoToggleRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        disabled: Bool,
        tint: Color
    ) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(disabled ? 0.38 : 0.88))
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(disabled ? 0.26 : 0.44))
            }

            Spacer()

            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(tint)
                .disabled(disabled)
        }
    }

    private func isoNumericSliderRow(
        title: String,
        subtitle: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        unitSuffix: String,
        readoutText: String,
        minLabel: String,
        maxLabel: String,
        maxDecimals: Int,
        showsVolumeJumpWarning: Bool = false,
        disabled: Bool,
        accentColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(disabled ? 0.38 : 0.88))
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(disabled ? 0.26 : 0.44))
                }

                Spacer()

                Text(readoutText)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(disabled ? .white.opacity(0.32) : .white)
                    .frame(minWidth: 78, alignment: .trailing)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(PowerampConsolePalette.surfaceCard)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                disabled ? Color.white.opacity(0.06) : accentColor.opacity(0.35),
                                lineWidth: 0.75
                            )
                    )
                    .powerampNumericInput(
                        coordinator: numericInputCoordinator,
                        enabled: !disabled
                    ) {
                        let minFmt = PowerampNumericInputParser.formatEditable(range.lowerBound, maxDecimals: maxDecimals)
                        let maxFmt = PowerampNumericInputParser.formatEditable(range.upperBound, maxDecimals: maxDecimals)
                        let config = PowerampNumericInputConfig(
                            title: title,
                            displayScale: 1.0,
                            unitSuffix: unitSuffix,
                            rangeCaption: "Valid range: \(minFmt) – \(maxFmt) \(unitSuffix)",
                            showsVolumeJumpWarning: showsVolumeJumpWarning,
                            maxDecimals: maxDecimals
                        )
                        return config.makeSpec(
                            fallbackTitle: title,
                            currentInternalValue: value.wrappedValue,
                            internalRange: range,
                            onCommitInternal: { newVal in
                                value.wrappedValue = min(range.upperBound, max(range.lowerBound, newVal))
                            }
                        )
                    }
                    .help("Right-click to type an exact value (\(minLabel) to \(maxLabel))")
            }

            HStack(spacing: 8) {
                Text(minLabel)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.34))
                    .frame(minWidth: 32, alignment: .leading)

                Slider(
                    value: value,
                    in: range,
                    step: step
                )
                .tint(accentColor)
                .disabled(disabled)

                Text(maxLabel)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.34))
                    .frame(minWidth: 38, alignment: .trailing)
            }
        }
    }

    // MARK: - Fade, Crossfade & Gapless Section

    private var fadeCrossfadeCard: some View {
        let fc = playerStore.fadeCrossfadeSettings

        return VStack(alignment: .leading, spacing: 14) {
            // Header row + Reset
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text("Fade, Crossfade & Gapless")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)

                        Text(fc.autoAdvanceMode.displayName.uppercased())
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(fc.autoAdvanceMode == .gapless ? PowerampConsolePalette.arcGreen : PowerampConsolePalette.arcCyan)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(
                                    (fc.autoAdvanceMode == .gapless ? PowerampConsolePalette.arcGreen : PowerampConsolePalette.arcCyan).opacity(0.16)
                                )
                            )
                    }

                    Text("Bit-accurate lock-free fade envelope and zero-mixer overlap crossfade")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.48))
                }

                Spacer()

                Button("Reset") {
                    playerStore.resetFadeCrossfadeSettings()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.75))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(PowerampConsolePalette.surfaceCard))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75))
                .help("Reset Fade, Crossfade & Gapless controls to defaults")
            }

            Divider().opacity(0.18)

            // Auto-Advance Mode Picker
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Auto-Advance Mode")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                    Text("End-of-track transition behavior")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.44))
                }

                Spacer()

                Picker("Auto-Advance Mode", selection: Binding(
                    get: { playerStore.fadeCrossfadeSettings.autoAdvanceMode },
                    set: { playerStore.fadeCrossfadeSettings.autoAdvanceMode = $0 }
                )) {
                    ForEach(AutoAdvanceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 260)
            }

            // Contextual Auto Duration Slider
            if fc.autoAdvanceMode == .crossfade {
                durationSliderRow(
                    title: "Auto Crossfade Length",
                    subtitle: "Clamped safely to ≤ 40% of either track's duration",
                    value: Binding(
                        get: { playerStore.fadeCrossfadeSettings.autoCrossfadeMs },
                        set: { playerStore.fadeCrossfadeSettings.autoCrossfadeMs = $0 }
                    ),
                    range: FadeCrossfadeSettings.autoCrossfadeMsRange,
                    step: 50,
                    disabled: false,
                    accentColor: PowerampConsolePalette.arcCyan
                )
            } else if fc.autoAdvanceMode == .fade {
                durationSliderRow(
                    title: "Auto Fade Length",
                    subtitle: "Fade out A → fade in B with zero overlap",
                    value: Binding(
                        get: { playerStore.fadeCrossfadeSettings.autoFadeMs },
                        set: { playerStore.fadeCrossfadeSettings.autoFadeMs = $0 }
                    ),
                    range: FadeCrossfadeSettings.autoFadeMsRange,
                    step: 50,
                    disabled: false,
                    accentColor: PowerampConsolePalette.arcCyan
                )
            }

            // Keep Same Album Gapless Toggle
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep same album gapless")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                    Text("Overrides auto fade/crossfade with seamless gapless between tracks of the same album")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.48))
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { playerStore.fadeCrossfadeSettings.keepSameAlbumGapless },
                    set: { playerStore.fadeCrossfadeSettings.keepSameAlbumGapless = $0 }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(PowerampConsolePalette.arcGreen)
            }

            Divider().opacity(0.18)

            // Manual Track Change Mode Picker
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Manual Track Change")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                    Text("Next / Previous, swipe, or track row selection")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.44))
                }

                Spacer()

                Picker("Manual Track Change", selection: Binding(
                    get: { playerStore.fadeCrossfadeSettings.manualChangeMode },
                    set: { playerStore.fadeCrossfadeSettings.manualChangeMode = $0 }
                )) {
                    ForEach(ManualTrackChangeMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 220)
            }

            durationSliderRow(
                title: "Manual Transition Length",
                subtitle: "Fade or crossfade duration on manual track switches",
                value: Binding(
                    get: { playerStore.fadeCrossfadeSettings.manualDurationMs },
                    set: { playerStore.fadeCrossfadeSettings.manualDurationMs = $0 }
                ),
                range: FadeCrossfadeSettings.manualDurationMsRange,
                step: 25,
                disabled: fc.manualChangeMode == .noFade,
                accentColor: PowerampConsolePalette.arcOrange
            )

            Divider().opacity(0.18)

            // Play / Pause / Stop Fade Toggle + Slider
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Play / Pause / Stop Fade")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                    Text("Applied post-reverb so wet tails fade smoothly without ringing")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.44))
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { playerStore.fadeCrossfadeSettings.playPauseStopFadeEnabled },
                    set: { playerStore.fadeCrossfadeSettings.playPauseStopFadeEnabled = $0 }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(PowerampConsolePalette.arcGreen)
            }

            durationSliderRow(
                title: "Play / Pause / Stop Duration",
                subtitle: "Ramp length for pause, resume, and stop",
                value: Binding(
                    get: { playerStore.fadeCrossfadeSettings.playPauseStopFadeMs },
                    set: { playerStore.fadeCrossfadeSettings.playPauseStopFadeMs = $0 }
                ),
                range: FadeCrossfadeSettings.playPauseStopFadeMsRange,
                step: 10,
                disabled: !fc.playPauseStopFadeEnabled,
                accentColor: PowerampConsolePalette.arcGreen
            )

            // Seek Fade Toggle + Slider
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Seek Fade")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                    Text("Short click-free fade-out and fade-in on timeline seeks")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.44))
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { playerStore.fadeCrossfadeSettings.seekFadeEnabled },
                    set: { playerStore.fadeCrossfadeSettings.seekFadeEnabled = $0 }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(PowerampConsolePalette.arcCyan)
            }

            durationSliderRow(
                title: "Seek Fade Duration",
                subtitle: "Ramp length per side on seeks while playing",
                value: Binding(
                    get: { playerStore.fadeCrossfadeSettings.seekFadeMs },
                    set: { playerStore.fadeCrossfadeSettings.seekFadeMs = $0 }
                ),
                range: FadeCrossfadeSettings.seekFadeMsRange,
                step: 10,
                disabled: !fc.seekFadeEnabled,
                accentColor: PowerampConsolePalette.arcCyan
            )

            Divider().opacity(0.18)

            // Crossfade Curve Picker
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Crossfade Curve")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                    Text("Equal Power keeps constant energy (cos/sin); Linear blends evenly")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.44))
                }

                Spacer()

                Picker("Crossfade Curve", selection: Binding(
                    get: { playerStore.fadeCrossfadeSettings.crossfadeCurve },
                    set: { playerStore.fadeCrossfadeSettings.crossfadeCurve = $0 }
                )) {
                    ForEach(CrossfadeCurve.allCases) { curve in
                        Text(curve.displayName).tag(curve)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 200)
            }

            Text("Note: Crossfade between tracks with mismatched sample rates (e.g., 44.1 kHz ↔ 48 kHz) gracefully falls back to Fade-Out → Native Rate Switch → Fade-In to preserve bit-accurate hardware clocking.")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.40))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(PowerampConsolePalette.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
        )
    }

    private func durationSliderRow(
        title: String,
        subtitle: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        disabled: Bool,
        accentColor: Color
    ) -> some View {
        let minLabel = "\(Int(range.lowerBound.rounded()))"
        let maxLabel = "\(Int(range.upperBound.rounded()))"
        let readout = "\(Int(value.wrappedValue.rounded())) ms"

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(disabled ? 0.38 : 0.88))
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(disabled ? 0.26 : 0.44))
                }

                Spacer()

                Text(readout)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(disabled ? .white.opacity(0.32) : .white)
                    .frame(minWidth: 78, alignment: .trailing)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(PowerampConsolePalette.surfaceCard)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                disabled ? Color.white.opacity(0.06) : accentColor.opacity(0.35),
                                lineWidth: 0.75
                            )
                    )
                    .powerampNumericInput(
                        coordinator: numericInputCoordinator,
                        enabled: !disabled
                    ) {
                        Self.millisecondsConfig(title: title, range: range).makeSpec(
                            fallbackTitle: title,
                            currentInternalValue: value.wrappedValue.rounded(),
                            internalRange: range,
                            onCommitInternal: { newVal in
                                value.wrappedValue = min(range.upperBound, max(range.lowerBound, newVal.rounded()))
                            }
                        )
                    }
                    .help("Right-click to type an exact duration (\(minLabel) to \(maxLabel) ms)")
            }

            HStack(spacing: 8) {
                Text(minLabel)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.34))
                    .frame(minWidth: 32, alignment: .leading)

                Slider(
                    value: value,
                    in: range,
                    step: step
                )
                .tint(accentColor)
                .disabled(disabled)

                Text(maxLabel)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.34))
                    .frame(minWidth: 38, alignment: .trailing)
            }
        }
    }

    private static func millisecondsConfig(
        title: String,
        range: ClosedRange<Double>
    ) -> PowerampNumericInputConfig {
        let minInt = Int(range.lowerBound.rounded())
        let maxInt = Int(range.upperBound.rounded())
        return PowerampNumericInputConfig(
            title: title,
            displayScale: 1.0,
            unitSuffix: "ms",
            rangeCaption: "Valid range: \(minInt) – \(maxInt) ms",
            showsVolumeJumpWarning: false,
            maxDecimals: 0
        )
    }

    // MARK: - Lyrics Section

    private var lyricsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lyrics")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("Source priority: Embedded tags first → sidecar .lrc / .srt fallback")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.54))
                }

                Spacer()
            }

            Divider().opacity(0.18)

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Show source badge in lyrics view")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                    Text("Displays a subtle Embedded / .lrc / .srt pill next to the format badge")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.46))
                }

                Spacer()

                Toggle("", isOn: $playerStore.showLyricsSourceBadge)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .tint(PowerampConsolePalette.arcCyan)
            }

            Text("Supported embedded tags: FLAC & Ogg Vorbis/Opus (LYRICS, SYNCEDLYRICS, UNSYNCEDLYRICS) · MP3 ID3v2.3/v2.4 (SYLT, USLT, TXXX) · M4A/ALAC/MP4 (©lyr).")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.38))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(PowerampConsolePalette.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
        )
    }

    // MARK: - Artwork Cache Section

    private var artworkCacheCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Artwork Cache")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text("Clears cached 1024 px / 480 px covers and forces a full re-index from disk.")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.54))
                }

                Spacer()

                Button("Rebuild Cache") {
                    onRebuildArtworkCache?()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(PowerampConsolePalette.surfaceCard))
                .overlay(Capsule().strokeBorder(PowerampConsolePalette.arcCyan.opacity(0.45), lineWidth: 0.85))
                .disabled(onRebuildArtworkCache == nil)
                .help("Clear ArtworkCache and re-extract embedded covers from all indexed folders")
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(PowerampConsolePalette.surfaceElevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
        )
    }

    private func formatSignedDB(_ value: Double) -> String {
        let normalized = abs(value) < 0.005 ? 0.0 : value
        return String(format: "%+.1f dB", normalized)
    }
}

// MARK: - Live ISO 226:2023 Curve Preview Canvas

private struct ISO226CurvePreviewView: View {
    let points: [ISO226CurvePoint]
    let enabled: Bool
    let isHeadroomActive: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(hex: "#0D0E11"))

            Canvas { context, size in
                let padL: CGFloat = 28
                let padR: CGFloat = 10
                let padT: CGFloat = 10
                let padB: CGFloat = 18
                let plotW = max(1, size.width - padL - padR)
                let plotH = max(1, size.height - padT - padB)

                let minDB: Double = -12.0
                let maxDB: Double = 18.0
                let logMin = log10(20.0)
                let logMax = log10(20_000.0)

                func xPos(_ freq: Double) -> CGFloat {
                    let t = (log10(max(20.0, min(20_000.0, freq))) - logMin) / (logMax - logMin)
                    return padL + CGFloat(t) * plotW
                }

                func yPos(_ db: Double) -> CGFloat {
                    let clamped = max(minDB, min(maxDB, db))
                    let t = (clamped - minDB) / (maxDB - minDB)
                    return padT + plotH * CGFloat(1.0 - t)
                }

                // Vertical log grid lines
                let gridFreqs: [(Double, String)] = [
                    (20, "20"), (100, "100"), (1000, "1k"), (10000, "10k"), (20000, "20k")
                ]
                for (f, label) in gridFreqs {
                    let x = xPos(f)
                    var vPath = Path()
                    vPath.move(to: CGPoint(x: x, y: padT))
                    vPath.addLine(to: CGPoint(x: x, y: padT + plotH))
                    context.stroke(vPath, with: .color(Color.white.opacity(f == 1000 ? 0.14 : 0.06)), lineWidth: 0.75)

                    let txt = Text(label)
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundColor(.white.opacity(0.36))
                    context.draw(txt, at: CGPoint(x: x, y: padT + plotH + 9))
                }

                // Horizontal dB lines (+12, +6, 0, -6)
                for db in [-6.0, 0.0, 6.0, 12.0] {
                    let y = yPos(db)
                    var hPath = Path()
                    hPath.move(to: CGPoint(x: padL, y: y))
                    hPath.addLine(to: CGPoint(x: padL + plotW, y: y))
                    let opacity = db == 0.0 ? 0.24 : 0.06
                    context.stroke(hPath, with: .color(Color.white.opacity(opacity)), lineWidth: db == 0.0 ? 1.0 : 0.7)

                    let label = db == 0 ? "0" : String(format: "%+.0f", db)
                    let txt = Text(label)
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundColor(.white.opacity(0.34))
                    context.draw(txt, at: CGPoint(x: padL - 13, y: y))
                }

                guard !points.isEmpty else { return }

                // Dashed raw ISO 226 target curve
                var targetPath = Path()
                for (idx, pt) in points.enumerated() {
                    let p = CGPoint(x: xPos(pt.freqHz), y: yPos(pt.targetDB))
                    if idx == 0 {
                        targetPath.move(to: p)
                    } else {
                        targetPath.addLine(to: p)
                    }
                }
                context.stroke(
                    targetPath,
                    with: .color(Color.white.opacity(enabled ? 0.24 : 0.12)),
                    style: StrokeStyle(lineWidth: 1.0, dash: [3, 3])
                )

                // Solid fitted 4-band biquad curve + subtle fill to 0 dB midline
                let lineColor = !enabled
                    ? Color.white.opacity(0.35)
                    : (isHeadroomActive ? PowerampConsolePalette.arcOrange : PowerampConsolePalette.arcGreen)

                var fitPath = Path()
                var fillPath = Path()
                let zeroY = yPos(0.0)
                for (idx, pt) in points.enumerated() {
                    let p = CGPoint(x: xPos(pt.freqHz), y: yPos(pt.fittedDB))
                    if idx == 0 {
                        fitPath.move(to: p)
                        fillPath.move(to: CGPoint(x: p.x, y: zeroY))
                        fillPath.addLine(to: p)
                    } else {
                        fitPath.addLine(to: p)
                        fillPath.addLine(to: p)
                    }
                }
                if let last = points.last {
                    fillPath.addLine(to: CGPoint(x: xPos(last.freqHz), y: zeroY))
                    fillPath.closeSubpath()
                    context.fill(fillPath, with: .color(lineColor.opacity(enabled ? 0.14 : 0.04)))
                }
                context.stroke(
                    fitPath,
                    with: .color(lineColor),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                )
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75)
        )
    }
}
