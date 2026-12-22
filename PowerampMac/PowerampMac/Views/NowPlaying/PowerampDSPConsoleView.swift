//
//  PowerampDSPConsoleView.swift
//  PowerampMac
//
//  Full-pane Poweramp-matched Dark Matte DSP Console replacing the cramped inline drawer.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum DSPConsoleTab: Int, CaseIterable, Identifiable {
    case equalizer = 0
    case stereoOutput = 1
    case reverb = 2

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .equalizer: "EQ / Tone"
        case .stereoOutput: "Stereo / Output"
        case .reverb: "Reverb"
        }
    }
}

struct PowerampDSPConsoleView: View {
    @Bindable var playerStore: PlayerStore
    let track: TrackItem
    let isLibraryVisible: Bool
    let accentColor: Color
    @Binding var selectedTab: DSPConsoleTab
    let onReturnToAlbumArt: () -> Void

    @State private var numericInputCoordinator = PowerampNumericInputCoordinator()

    var body: some View {
        GeometryReader { geo in
            let isCompactWidth = geo.size.width < 430
            let isCompactHeight = geo.size.height < 560
            let horizontalPad: CGFloat = isCompactWidth ? 14 : 22

            VStack(spacing: 0) {
                // Top Header: Back affordance + 3-Icon Segmented Tab Bar + Close
                topHeaderBar(horizontalPad: horizontalPad, isCompactWidth: isCompactWidth, isCompactHeight: isCompactHeight)

                // Live Poweramp-style DSP Signal Chain Readout Strip
                PowerampDSPStatusStrip(playerStore: playerStore)
                    .padding(.horizontal, horizontalPad)
                    .padding(.top, isCompactHeight ? 6 : 8)
                    .padding(.bottom, 4)

                // Active Tab Stage
                ZStack {
                    switch selectedTab {
                    case .equalizer:
                        DSPEqualizerScaffoldView(playerStore: playerStore)
                            .transition(.opacity.combined(with: .scale(scale: 0.985)))
                    case .stereoOutput:
                        StereoWidthControlView(playerStore: playerStore)
                            .transition(.opacity.combined(with: .scale(scale: 0.985)))
                    case .reverb:
                        ReverbControlView(playerStore: playerStore)
                            .transition(.opacity.combined(with: .scale(scale: 0.985)))
                    }
                }
                .animation(.interpolatingSpring(stiffness: 380, damping: 34), value: selectedTab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

                // Persistent Bottom Mini-Player Strip (click artwork/title to jump back to Album Art)
                DSPConsoleMiniPlayerStrip(
                    playerStore: playerStore,
                    track: track,
                    accentColor: accentColor,
                    isCompactWidth: isCompactWidth,
                    onJumpToNowPlaying: onReturnToAlbumArt
                )
                .padding(.horizontal, isCompactWidth ? 10 : 16)
                .padding(.bottom, isCompactHeight ? 10 : 14)
                .padding(.top, 4)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .background(PowerampConsolePalette.consoleBackground)
            .environment(\.numericInputCoordinator, numericInputCoordinator)
            .overlay {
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
    }

    private func topHeaderBar(horizontalPad: CGFloat, isCompactWidth: Bool, isCompactHeight: Bool) -> some View {
        HStack(spacing: 10) {
            Button(action: onReturnToAlbumArt) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 11, weight: .bold))
                    if !isCompactWidth {
                        Text("Player")
                            .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    }
                }
                .foregroundStyle(.white.opacity(0.86))
                .padding(.horizontal, isCompactWidth ? 9 : 11)
                .frame(height: 32)
                .background(Capsule().fill(PowerampConsolePalette.surfaceElevated))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .layoutPriority(2)
            .help("Back to Album Art (Esc)")

            Spacer(minLength: 4)

            // Poweramp 3-Icon Segmented Pill Bar
            PowerampSegmentedTabBar(
                selectedTab: $selectedTab,
                isEQActive: playerStore.isPEQDSPActive || playerStore.isToneDSPActive,
                isStereoActive: playerStore.isStereoDSPActive || playerStore.isBalanceActive || playerStore.monoEnabled,
                isReverbActive: playerStore.isReverbDSPActive
            )
            .frame(maxWidth: isCompactWidth ? 220 : 340)

            Spacer(minLength: 4)

            Button(action: onReturnToAlbumArt) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.76))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(PowerampConsolePalette.surfaceElevated))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .layoutPriority(2)
            .keyboardShortcut(
                numericInputCoordinator.isPresented ? nil : KeyboardShortcut(.escape, modifiers: [])
            )
            .help("Close DSP Console")
        }
        .padding(.leading, isLibraryVisible ? horizontalPad : 82)
        .padding(.trailing, horizontalPad)
        .padding(.top, isCompactHeight ? 10 : 14)
    }
}

// MARK: - 3-Icon Segmented Poweramp Tab Bar

private struct PowerampSegmentedTabBar: View {
    @Binding var selectedTab: DSPConsoleTab
    let isEQActive: Bool
    let isStereoActive: Bool
    let isReverbActive: Bool
    @Namespace private var tabNamespace

    var body: some View {
        HStack(spacing: 0) {
            tabSegment(.equalizer, isEngineActive: isEQActive) { isSelected in
                Image(systemName: "slider.vertical.3")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white : Color.white.opacity(0.42))
            }

            tabSegment(.stereoOutput, isEngineActive: isStereoActive) { isSelected in
                PowerampKnobGlyph(isSelected: isSelected)
            }

            tabSegment(.reverb, isEngineActive: isReverbActive) { isSelected in
                PowerampReverbGlyph(isSelected: isSelected)
            }
        }
        .padding(4)
        .frame(height: 40)
        .background(Capsule().fill(Color(hex: "#121316")))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75))
    }

    private func tabSegment<Icon: View>(
        _ tab: DSPConsoleTab,
        isEngineActive: Bool,
        @ViewBuilder icon: (Bool) -> Icon
    ) -> some View {
        let isSelected = selectedTab == tab
        return Button {
            withAnimation(.interpolatingSpring(stiffness: 420, damping: 34)) {
                selectedTab = tab
            }
        } label: {
            ZStack(alignment: .topTrailing) {
                if isSelected {
                    Capsule()
                        .fill(Color.white.opacity(0.11))
                        .matchedGeometryEffect(id: "dspConsoleActiveTabPill", in: tabNamespace)
                }

                HStack {
                    Spacer(minLength: 0)
                    icon(isSelected)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if isEngineActive {
                    Circle()
                        .fill(PowerampConsolePalette.arcGreen)
                        .frame(width: 5, height: 5)
                        .padding(.top, 5)
                        .padding(.trailing, 10)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(tab.title)
    }
}

private struct PowerampKnobGlyph: View {
    let isSelected: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(isSelected ? Color.white : Color.white.opacity(0.46))
                .frame(width: 17, height: 17)
            Circle()
                .fill(Color(hex: "#121316"))
                .frame(width: 3.4, height: 3.4)
                .offset(y: -4.5)
                .rotationEffect(.degrees(-40))
        }
    }
}

private struct PowerampReverbGlyph: View {
    let isSelected: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(isSelected ? Color.white : Color.white.opacity(0.46))
                .frame(width: 22, height: 16)
            Circle()
                .strokeBorder(Color(hex: "#121316"), lineWidth: 1.5)
                .frame(width: 11, height: 11)
            Circle()
                .fill(Color(hex: "#121316"))
                .frame(width: 4.5, height: 4.5)
        }
    }
}

// MARK: - Live DSP Status Strip

struct PowerampDSPStatusStrip: View {
    @Bindable var playerStore: PlayerStore

    var body: some View {
        let isLimiting = playerStore.isPlaying && playerStore.liveLimiterGainReductionDB < -0.05
        let rgEnabled = playerStore.replayGainSettings.enabled
        let rgBreakdown = playerStore.currentReplayGainBreakdown
        let rgLabel: String = {
            guard rgEnabled else { return "RG" }
            if rgBreakdown.hasUsableTag {
                return String(format: "RG %+.1f", rgBreakdown.finalGainDB)
            }
            if abs(rgBreakdown.finalGainDB) >= 0.05 {
                return String(format: "RG %+.1f", rgBreakdown.finalGainDB)
            }
            return "RG \(playerStore.replayGainSettings.mode.shortName)"
        }()
        let rgColor: Color = {
            if !rgEnabled { return Color.white.opacity(0.24) }
            if rgBreakdown.wasClipped { return PowerampConsolePalette.arcOrange }
            if rgBreakdown.hasUsableTag || abs(rgBreakdown.finalGainDB) >= 0.05 {
                return PowerampConsolePalette.arcGreen
            }
            return Color.white.opacity(0.62)
        }()

        let isoEnabled = playerStore.isISO226Active
        let isoHeadroomActive = playerStore.isISO226HeadroomActive
        let isoLabel: String = {
            guard isoEnabled else { return "ISO" }
            if isoHeadroomActive {
                return String(format: "ISO %.1f", playerStore.currentISO226Readout.autoHeadroomDB)
            }
            return "ISO"
        }()
        let isoColor: Color = {
            if !isoEnabled { return Color.white.opacity(0.24) }
            if isoHeadroomActive { return PowerampConsolePalette.arcOrange }
            return PowerampConsolePalette.arcGreen
        }()

        let eqIsLinear = playerStore.eqPhaseMode == .linearPhase
        let eqIsMS = playerStore.isMidSidePEQActive
        let eqLabel: String = {
            switch (eqIsLinear, eqIsMS) {
            case (true, true): return "LP·MS"
            case (true, false): return "LP EQ"
            case (false, true): return "EQ·MS"
            case (false, false): return "EQ"
            }
        }()
        HStack(spacing: 9) {
            statusToken(rgLabel, active: rgEnabled, color: rgColor)
            statusToken(
                eqLabel,
                active: playerStore.isPEQDSPActive,
                color: eqIsLinear ? PowerampConsolePalette.arcCyan : PowerampConsolePalette.arcGreen
            )
            statusToken("TONE", active: playerStore.isToneDSPActive, color: PowerampConsolePalette.arcOrange)
            statusToken(isoLabel, active: isoEnabled, color: isoColor)
            statusToken(
                isLimiting
                    ? String(format: "LMT %.1fdB", playerStore.liveLimiterGainReductionDB)
                    : "LMT",
                active: true,
                color: isLimiting ? PowerampConsolePalette.arcOrange : Color.white.opacity(0.88)
            )
            statusToken("STX", active: playerStore.isStereoDSPActive, color: PowerampConsolePalette.arcGreen)
            statusToken("REV", active: playerStore.isReverbDSPActive, color: PowerampConsolePalette.arcCyan)

            if playerStore.monoEnabled {
                statusToken("MONO", active: true, color: PowerampConsolePalette.arcGreen)
            }
            if playerStore.isBalanceActive {
                statusToken("BAL", active: true, color: PowerampConsolePalette.arcCyan)
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            Text(String(format: "%.1f db", playerStore.currentISO226Readout.estimatedSPL))
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(playerStore.isISO226Active ? 0.68 : 0.36))
                .lineLimit(1)
                .fixedSize()
                .contentTransition(.numericText())
        }
        .padding(.vertical, 4)
    }

    private func statusToken(_ label: String, active: Bool, color: Color) -> some View {
        Text(label)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .tracking(0.5)
            .foregroundStyle(active ? color : Color.white.opacity(0.24))
    }
}

// MARK: - Tab 1: Live 64-Bit RBJ Parametric EQ & Tone Console

struct DSPEqualizerScaffoldView: View {
    @Bindable var playerStore: PlayerStore
    @Environment(\.numericInputCoordinator) private var numericInputCoordinator

    @State private var showSavePresetAlert = false
    @State private var showRenamePresetAlert = false
    @State private var presetNameDraft = ""
    @State private var renameTargetPresetID: String?

    @State private var showAutoEQPasteSheet = false
    @State private var autoEQPasteDraft = ""
    @State private var showAutoEQFileImporter = false
    @State private var importFeedbackMessage: String?
    @State private var importWarnings: [String] = []
    @State private var showImportFeedbackAlert = false

    var body: some View {
        GeometryReader { geo in
            let availW = max(240, geo.size.width)
            let availH = max(240, geo.size.height)
            let isNarrow = availW < 450
            let cardHeight = min(340, max(210, availH * 0.56))
            let toneKnobSize = min(84, max(48, (availH - cardHeight - 125) * 0.65))
            let isLimiting = playerStore.isPlaying && playerStore.liveLimiterGainReductionDB < -0.05

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 12) {
                    // Pinned Preamp + Scrollable Parametric Band Cards
                    HStack(spacing: 8) {
                        preampFaderColumn(height: cardHeight)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(playerStore.peqBands) { band in
                                    PEQBandCardView(
                                        band: band,
                                        isEQEnabled: playerStore.eqEnabled,
                                        height: cardHeight,
                                        width: isNarrow ? 174 : 196,
                                        numericInputCoordinator: numericInputCoordinator,
                                        onUpdate: { mutate in
                                            playerStore.updatePEQBand(id: band.id, mutate)
                                        },
                                        onCycleColor: {
                                            playerStore.cyclePEQBandColor(id: band.id)
                                        },
                                        onDelete: {
                                            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                                                playerStore.deletePEQBand(id: band.id)
                                            }
                                        }
                                    )
                                }

                                // Quick Add Band tile at end of strip
                                if playerStore.peqBands.count < PEQConstants.maxBands {
                                    Button {
                                        withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                                            playerStore.addPEQBand()
                                        }
                                    } label: {
                                        VStack(spacing: 6) {
                                            Image(systemName: "plus")
                                                .font(.system(size: 16, weight: .bold))
                                            Text("Band")
                                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                        }
                                        .foregroundStyle(.white.opacity(0.68))
                                        .frame(width: 48, height: cardHeight)
                                        .background(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .fill(Color(hex: "#111215"))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .help("Add Parametric EQ Band (\(playerStore.peqBands.count)/\(PEQConstants.maxBands))")
                                }
                            }
                        }
                    }

                    // Live Magnitude Response Graph
                    PEQResponseGraphView(
                        parameters: playerStore.peqParameters,
                        sampleRate: playerStore.peqDisplaySampleRate
                    )
                    .frame(height: 56)

                    // Bottom Section: Equ / Tone / Limit Pill Column | Pref + Overflow Menu + Bass / Treble Knobs
                    HStack(alignment: .center, spacing: isNarrow ? 10 : 18) {
                        VStack(spacing: 8) {
                            let isLinear = playerStore.eqPhaseMode == .linearPhase
                            PowerampPillButton(
                                title: isLinear ? "LP Equ" : "Equ",
                                isActive: playerStore.eqEnabled,
                                activeColor: isLinear ? PowerampConsolePalette.arcCyan : PowerampConsolePalette.arcGreen,
                                horizontalPadding: 14,
                                height: 30
                            ) {
                                withAnimation(.interpolatingSpring(stiffness: 420, damping: 32)) {
                                    playerStore.eqEnabled.toggle()
                                }
                            }
                            .onDirectRightClick(enabled: true) {
                                withAnimation(.interpolatingSpring(stiffness: 420, damping: 32)) {
                                    playerStore.toggleEQPhaseMode()
                                }
                            }
                            .help("Click to toggle EQ on/off • Right-click to switch Minimum-Phase / Linear-Phase EQ")

                            PowerampPillButton(
                                title: "Tone",
                                isActive: playerStore.toneEnabled,
                                activeColor: PowerampConsolePalette.arcOrange,
                                horizontalPadding: 14,
                                height: 30
                            ) {
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.85)) {
                                    playerStore.toneEnabled.toggle()
                                }
                            }
                            .help("Toggle Independent Bass (100 Hz) & Treble (10 kHz) Tone Shelves")

                            PowerampPillButton(
                                title: isLimiting ? "Limit · Act" : "Limit",
                                isActive: true,
                                isDisabled: false,
                                activeColor: isLimiting ? PowerampConsolePalette.arcOrange : PowerampConsolePalette.arcGreen,
                                horizontalPadding: 14,
                                height: 30
                            ) {}
                            .help("0 dBFS stereo-linked safety limiter is active in the 64-bit audio chain")
                        }

                        VStack(spacing: 12) {
                            HStack(spacing: 8) {
                                presetMenuButton(isNarrow: isNarrow)
                                    .frame(maxWidth: .infinity)

                                overflowMenuButton
                            }

                            HStack(spacing: isNarrow ? 14 : 28) {
                                PowerampRotaryKnob(
                                    title: "Bass",
                                    value: Binding(
                                        get: { playerStore.toneBassDB },
                                        set: { playerStore.toneBassDB = $0 }
                                    ),
                                    range: PEQConstants.minToneDB...PEQConstants.maxToneDB,
                                    defaultValue: 0.0,
                                    knobSize: toneKnobSize,
                                    arcColor: PowerampConsolePalette.arcOrange,
                                    isActive: playerStore.toneEnabled,
                                    isDisabled: false,
                                    isBipolar: true,
                                    stepPrecision: 0.1,
                                    valueFormatter: { String(format: "%+.1f dB", $0) },
                                    dialHelp: "100 Hz low-shelf Bass Tone (-12 to +12 dB, double-click to reset)",
                                    numericInput: .decibels(
                                        title: "Bass Tone",
                                        minDB: PEQConstants.minToneDB,
                                        maxDB: PEQConstants.maxToneDB
                                    )
                                )

                                PowerampRotaryKnob(
                                    title: "Treble",
                                    value: Binding(
                                        get: { playerStore.toneTrebleDB },
                                        set: { playerStore.toneTrebleDB = $0 }
                                    ),
                                    range: PEQConstants.minToneDB...PEQConstants.maxToneDB,
                                    defaultValue: 0.0,
                                    knobSize: toneKnobSize,
                                    arcColor: PowerampConsolePalette.arcCyan,
                                    isActive: playerStore.toneEnabled,
                                    isDisabled: false,
                                    isBipolar: true,
                                    stepPrecision: 0.1,
                                    valueFormatter: { String(format: "%+.1f dB", $0) },
                                    dialHelp: "10 kHz high-shelf Treble Tone (-12 to +12 dB, double-click to reset)",
                                    numericInput: .decibels(
                                        title: "Treble Tone",
                                        minDB: PEQConstants.minToneDB,
                                        maxDB: PEQConstants.maxToneDB
                                    )
                                )
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: 700)
                .frame(minHeight: availH, alignment: .center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, isNarrow ? 12 : 20)
                .padding(.vertical, 6)
            }
        }
        .alert(
            playerStore.eqPhaseMode == .linearPhase ? "Save Linear-Phase EQ Preset" : "Save EQ Preset",
            isPresented: $showSavePresetAlert
        ) {
            TextField("Preset Name", text: $presetNameDraft)
            Button("Save") {
                playerStore.saveCustomPEQPreset(name: presetNameDraft)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(playerStore.eqPhaseMode == .linearPhase
                 ? "Save the current Preamp and bands to Linear-Phase presets."
                 : "Save the current Preamp and bands to Minimum-Phase presets.")
        }
        .alert(
            playerStore.eqPhaseMode == .linearPhase ? "Rename Linear-Phase EQ Preset" : "Rename EQ Preset",
            isPresented: $showRenamePresetAlert
        ) {
            TextField("New Name", text: $presetNameDraft)
            Button("Rename") {
                if let id = renameTargetPresetID {
                    playerStore.renameCustomPEQPreset(id: id, newName: presetNameDraft)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("AutoEQ Import", isPresented: $showImportFeedbackAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            let summary = importFeedbackMessage ?? ""
            if importWarnings.isEmpty {
                Text(summary)
            } else {
                Text(summary + "\n\nWarnings:\n" + importWarnings.prefix(6).joined(separator: "\n"))
            }
        }
        .sheet(isPresented: $showAutoEQPasteSheet) {
            AutoEQPasteSheet(
                text: $autoEQPasteDraft,
                onCancel: { showAutoEQPasteSheet = false },
                onImport: {
                    let result = playerStore.importAutoEQ(text: autoEQPasteDraft)
                    showAutoEQPasteSheet = false
                    presentImportFeedback(result)
                }
            )
        }
        .fileImporter(
            isPresented: $showAutoEQFileImporter,
            allowedContentTypes: [.plainText, .text],
            allowsMultipleSelection: false
        ) { outcome in
            switch outcome {
            case .success(let urls):
                guard let url = urls.first else { return }
                let didAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didAccess { url.stopAccessingSecurityScopedResource() }
                }
                do {
                    let content = try String(contentsOf: url, encoding: .utf8)
                    let result = playerStore.importAutoEQ(text: content)
                    presentImportFeedback(result)
                } catch {
                    importFeedbackMessage = "Could not read file: \(error.localizedDescription)"
                    importWarnings = []
                    showImportFeedbackAlert = true
                }
            case .failure(let error):
                importFeedbackMessage = "Import failed: \(error.localizedDescription)"
                importWarnings = []
                showImportFeedbackAlert = true
            }
        }
    }

    private func presentImportFeedback(_ result: AutoEQParseResult) {
        let preampText = result.preampDB.map { String(format: " Preamp %+.1f dB.", $0) } ?? ""
        if result.bands.isEmpty && result.preampDB == nil {
            importFeedbackMessage = "No valid AutoEQ filters or Preamp found."
        } else {
            importFeedbackMessage = "Imported \(result.bands.count) band\(result.bands.count == 1 ? "" : "s").\(preampText)"
        }
        importWarnings = result.warnings
        showImportFeedbackAlert = true
    }

    private func presetMenuButton(isNarrow: Bool) -> some View {
        Menu {
            Section("Built-In") {
                ForEach(PEQPreset.builtInPresets) { preset in
                    Button {
                        playerStore.selectPEQPreset(preset)
                    } label: {
                        HStack {
                            Text(preset.name)
                            if playerStore.activeMatchingPEQPreset?.id == preset.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            let modePresets = playerStore.activeCustomPEQPresets
            let modeTitle = playerStore.eqPhaseMode == .linearPhase ? "Linear-Phase Presets" : "Minimum-Phase Presets"
            if !modePresets.isEmpty {
                Section(modeTitle) {
                    ForEach(modePresets) { preset in
                        Button {
                            playerStore.selectPEQPreset(preset)
                        } label: {
                            HStack {
                                Text(preset.name)
                                if playerStore.activeMatchingPEQPreset?.id == preset.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }

            Divider()

            Button(playerStore.eqPhaseMode == .linearPhase ? "Save Linear-Phase Preset..." : "Save Current as Preset...") {
                presetNameDraft = ""
                showSavePresetAlert = true
            }

            if !modePresets.isEmpty {
                Menu("Rename Custom Preset") {
                    ForEach(modePresets) { preset in
                        Button(preset.name) {
                            renameTargetPresetID = preset.id
                            presetNameDraft = preset.name
                            showRenamePresetAlert = true
                        }
                    }
                }

                Menu("Delete Custom Preset") {
                    ForEach(modePresets) { preset in
                        Button(preset.name, role: .destructive) {
                            playerStore.deleteCustomPEQPreset(id: preset.id)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text("Pref · \(playerStore.currentPEQPresetLabel)")
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.60))
            }
            .foregroundStyle(.white.opacity(0.90))
            .padding(.horizontal, isNarrow ? 10 : 14)
            .frame(height: 32)
            .frame(maxWidth: .infinity)
            .background(Capsule().fill(PowerampConsolePalette.surfaceElevated))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 1.0))
        }
        .menuStyle(.borderlessButton)
        .help("Select, save, rename, or delete Parametric EQ presets")
    }

    private var overflowMenuButton: some View {
        Menu {
            Button {
                autoEQPasteDraft = ""
                showAutoEQPasteSheet = true
            } label: {
                Label("Import AutoEQ (Paste Text)...", systemImage: "doc.on.clipboard")
            }

            Button {
                showAutoEQFileImporter = true
            } label: {
                Label("Import AutoEQ (.txt File)...", systemImage: "doc.text")
            }

            Divider()

            Button {
                withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                    playerStore.addPEQBand()
                }
            } label: {
                Label("Add Band", systemImage: "plus")
            }
            .disabled(playerStore.peqBands.count >= PEQConstants.maxBands)

            Button {
                withAnimation(.interpolatingSpring(stiffness: 420, damping: 32)) {
                    playerStore.toggleLockAllPEQBands()
                }
            } label: {
                Label(
                    playerStore.areAllPEQBandsLocked ? "Unlock All Bands" : "Lock All Bands",
                    systemImage: playerStore.areAllPEQBandsLocked ? "lock.open" : "lock.fill"
                )
            }
            .disabled(playerStore.peqBands.isEmpty)

            Button {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    playerStore.resetPEQToFlat()
                }
            } label: {
                Label("Reset EQ to Flat", systemImage: "arrow.counterclockwise")
            }

            Button {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                    playerStore.resetToneControls()
                }
            } label: {
                Label("Reset Bass / Treble", systemImage: "dial.low")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white.opacity(0.88))
                .frame(width: 34, height: 32)
                .background(Capsule().fill(PowerampConsolePalette.surfaceElevated))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 1.0))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("AutoEQ import, add band, and reset actions")
    }

    private func preampFaderColumn(height: CGFloat) -> some View {
        let range = PEQConstants.minPreampDB...PEQConstants.maxPreampDB
        let isActive = playerStore.eqEnabled
        return VStack(spacing: 6) {
            PEQVerticalFader(
                value: Binding(
                    get: { playerStore.eqPreampDB },
                    set: { playerStore.eqPreampDB = $0 }
                ),
                range: range,
                defaultValue: 0.0,
                accentColor: isActive ? PowerampConsolePalette.arcGreen : Color.white.opacity(0.35),
                isEnabled: true,
                thumbWidth: 28,
                thumbHeight: 32
            )
            .frame(maxHeight: .infinity)
            .help("EQ Preamp (-24 to +12 dB, double-click to reset to 0.0 dB)")

            VStack(spacing: 1) {
                Text("Preamp")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(isActive ? 0.80 : 0.55))
                Text(String(format: "%+.1f", playerStore.eqPreampDB))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(isActive ? 0.90 : 0.55))
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.45)))
            .powerampNumericInput(coordinator: numericInputCoordinator) {
                PowerampNumericInputConfig.decibels(
                    title: "EQ Preamp",
                    minDB: PEQConstants.minPreampDB,
                    maxDB: PEQConstants.maxPreampDB
                ).makeSpec(
                    fallbackTitle: "EQ Preamp",
                    currentInternalValue: playerStore.eqPreampDB,
                    internalRange: range,
                    onCommitInternal: { playerStore.eqPreampDB = $0 }
                )
            }
            .help("Right-click to type EQ Preamp (dB)")
        }
        .padding(.vertical, 10)
        .frame(width: 60, height: height)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(hex: "#111215"))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(isActive ? 0.14 : 0.08), lineWidth: 0.75)
        )
        .opacity(isActive ? 1.0 : 0.72)
    }
}

// MARK: - PEQ Band Card

private struct PEQBandCardView: View {
    let band: PEQBand
    let isEQEnabled: Bool
    let height: CGFloat
    let width: CGFloat
    let numericInputCoordinator: PowerampNumericInputCoordinator?
    let onUpdate: ((inout PEQBand) -> Void) -> Void
    let onCycleColor: () -> Void
    let onDelete: () -> Void

    private var effectivelyActive: Bool {
        isEQEnabled && band.enabled
    }

    private var gainSupported: Bool {
        band.type.supportsGain
    }

    private var cardTint: Color {
        Color(hex: band.colorHex)
    }

    var body: some View {
        let gainRange = PEQConstants.minGainDB...PEQConstants.maxGainDB
        let freqRange = PEQConstants.minFreqHz...PEQConstants.maxFreqHz
        let qRange = PEQConstants.minQ...PEQConstants.maxQ
        let dialSize = min(62, max(44, (height - 112) * 0.44))

        HStack(spacing: 8) {
            // Left: Vertical Band Gain Fader + Gain Readout
            VStack(spacing: 5) {
                PEQVerticalFader(
                    value: Binding(
                        get: { band.gainDB },
                        set: { next in
                            guard !band.isLocked && gainSupported else { return }
                            onUpdate { $0.gainDB = next }
                        }
                    ),
                    range: gainRange,
                    defaultValue: 0.0,
                    accentColor: effectivelyActive && gainSupported ? Color.white.opacity(0.90) : Color.white.opacity(0.28),
                    isEnabled: !band.isLocked && gainSupported,
                    thumbWidth: 26,
                    thumbHeight: 28
                )
                .frame(maxHeight: .infinity)
                .opacity(gainSupported ? 1.0 : 0.35)

                VStack(spacing: 1) {
                    Text("Gain")
                        .font(.system(size: 8.5, weight: .bold))
                    Text(gainSupported ? String(format: "%+.1f", band.gainDB) : "—")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                }
                .foregroundStyle(.white.opacity(effectivelyActive && gainSupported ? 0.92 : 0.55))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.62)))
                .powerampNumericInput(
                    coordinator: numericInputCoordinator,
                    enabled: !band.isLocked && gainSupported
                ) {
                    PowerampNumericInputConfig.decibels(
                        title: "Band Gain (\(PEQConstants.formatFrequency(band.freqHz)) Hz)",
                        minDB: PEQConstants.minGainDB,
                        maxDB: PEQConstants.maxGainDB
                    ).makeSpec(
                        fallbackTitle: "Band Gain",
                        currentInternalValue: band.gainDB,
                        internalRange: gainRange,
                        onCommitInternal: { next in
                            onUpdate { $0.gainDB = next }
                        }
                    )
                }
                .help(gainSupported ? "Right-click to type Gain (dB)" : "Gain not used for \(band.type.displayName)")
            }
            .frame(width: 48)

            // Right: Routing/Type/Utilities + Q Dial + Freq Dial
            VStack(spacing: 6) {
                // Top Row: Routing toggle + Filter type menu
                HStack(spacing: 4) {
                    Button {
                        guard !band.isLocked else { return }
                        onUpdate { $0.routing = $0.routing.next }
                    } label: {
                        Text(band.routing.label)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(band.routing == .stereo ? .white.opacity(0.86) : PowerampConsolePalette.arcCyan)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.black.opacity(0.45)))
                    }
                    .buttonStyle(.plain)
                    .help("Cycle Channel Routing: L+R / M / S / L / R")

                    Menu {
                        ForEach(PEQFilterType.allCases) { type in
                            Button {
                                guard !band.isLocked else { return }
                                onUpdate { $0.type = type }
                            } label: {
                                HStack {
                                    Text("\(type.shortCode) · \(type.displayName)")
                                    if band.type == type {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: band.type.symbolName)
                                .font(.system(size: 9.5, weight: .bold))
                            Text(band.type.shortCode)
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                        }
                        .foregroundStyle(.white.opacity(0.90))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.45)))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(band.isLocked)
                    .help("Filter Type: \(band.type.displayName)")
                }

                // Q Mini Rotary Dial
                PEQMiniLogDial(
                    title: "Q",
                    value: Binding(
                        get: { band.q },
                        set: { next in
                            guard !band.isLocked else { return }
                            onUpdate { $0.q = next }
                        }
                    ),
                    range: qRange,
                    defaultValue: (band.type == .lowShelf || band.type == .highShelf) ? 0.707 : 1.40,
                    isEnabled: !band.isLocked,
                    dialSize: dialSize,
                    valueText: String(format: "%.2f", band.q),
                    numericInputCoordinator: numericInputCoordinator,
                    numericSpec: {
                        PowerampNumericInputConfig.qFactor(
                            title: "Band Q Factor",
                            minQ: PEQConstants.minQ,
                            maxQ: PEQConstants.maxQ
                        ).makeSpec(
                            fallbackTitle: "Q",
                            currentInternalValue: band.q,
                            internalRange: qRange,
                            onCommitInternal: { next in
                                onUpdate { $0.q = next }
                            }
                        )
                    }
                )

                // Freq Mini Rotary Dial
                PEQMiniLogDial(
                    title: "Freq",
                    value: Binding(
                        get: { band.freqHz },
                        set: { next in
                            guard !band.isLocked else { return }
                            onUpdate { $0.freqHz = next }
                        }
                    ),
                    range: freqRange,
                    defaultValue: 1_000.0,
                    isEnabled: !band.isLocked,
                    dialSize: dialSize,
                    valueText: PEQConstants.formatFrequency(band.freqHz),
                    numericInputCoordinator: numericInputCoordinator,
                    numericSpec: {
                        PowerampNumericInputConfig.frequencyHz(
                            title: "Band Frequency",
                            minHz: PEQConstants.minFreqHz,
                            maxHz: PEQConstants.maxFreqHz
                        ).makeSpec(
                            fallbackTitle: "Frequency",
                            currentInternalValue: band.freqHz,
                            internalRange: freqRange,
                            onCommitInternal: { next in
                                onUpdate { $0.freqHz = next }
                            }
                        )
                    }
                )

                // Utility Icon Row: Bypass | Color | Lock | Delete
                HStack(spacing: 6) {
                    Button {
                        onUpdate { $0.enabled.toggle() }
                    } label: {
                        Image(systemName: band.enabled ? "power.circle.fill" : "power.circle")
                            .font(.system(size: 12))
                            .foregroundStyle(band.enabled ? PowerampConsolePalette.arcGreen : .white.opacity(0.42))
                    }
                    .buttonStyle(.plain)
                    .help(band.enabled ? "Bypass band" : "Enable band")

                    Button(action: onCycleColor) {
                        Circle()
                            .fill(cardTint)
                            .frame(width: 11, height: 11)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.65), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Cycle band color")

                    Button {
                        onUpdate { $0.isLocked.toggle() }
                    } label: {
                        Image(systemName: band.isLocked ? "lock.fill" : "lock.open")
                            .font(.system(size: 10.5))
                            .foregroundStyle(band.isLocked ? PowerampConsolePalette.arcOrange : .white.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                    .help(band.isLocked ? "Unlock band" : "Lock band")

                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(band.isLocked ? 0.22 : 0.62))
                    }
                    .buttonStyle(.plain)
                    .disabled(band.isLocked)
                    .help("Delete band")
                }
                .padding(.top, 1)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 9)
        .frame(width: width, height: height)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(cardTint.opacity(effectivelyActive ? 0.72 : 0.34))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    band.isLocked
                        ? PowerampConsolePalette.arcOrange.opacity(0.45)
                        : Color.white.opacity(effectivelyActive ? 0.16 : 0.08),
                    lineWidth: 0.85
                )
        )
        .opacity(band.enabled ? (isEQEnabled ? 1.0 : 0.76) : 0.50)
    }
}

// MARK: - Vertical Fader (Preamp / Band Gain)

private struct PEQVerticalFader: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    let accentColor: Color
    let isEnabled: Bool
    var thumbWidth: CGFloat = 26
    var thumbHeight: CGFloat = 30

    @State private var dragStartNorm: Double?

    private var span: Double { max(1e-9, range.upperBound - range.lowerBound) }

    private var clampedValue: Double {
        let safe = value.isFinite ? value : defaultValue
        return min(range.upperBound, max(range.lowerBound, safe))
    }

    private var normalized: Double {
        min(1.0, max(0.0, (clampedValue - range.lowerBound) / span))
    }

    private var zeroNorm: Double {
        min(1.0, max(0.0, (0.0 - range.lowerBound) / span))
    }

    var body: some View {
        GeometryReader { geo in
            let usableH = max(24.0, geo.size.height - thumbHeight)
            let thumbY = (1.0 - normalized) * usableH
            let zeroY = (1.0 - zeroNorm) * usableH + thumbHeight * 0.5
            let currentCenterY = thumbY + thumbHeight * 0.5

            ZStack(alignment: .top) {
                // Background track
                Capsule()
                    .fill(Color.white.opacity(0.16))
                    .frame(width: 2.5, height: max(12, usableH + 4))
                    .offset(y: (thumbHeight - 4) * 0.5)

                // Zero notch tick
                Rectangle()
                    .fill(Color.white.opacity(0.38))
                    .frame(width: 10, height: 1)
                    .offset(y: zeroY - 0.5)

                // Active fill from 0 dB to current thumb
                let fillTop = min(zeroY, currentCenterY)
                let fillHeight = abs(currentCenterY - zeroY)
                if fillHeight > 1.0 {
                    Capsule()
                        .fill(accentColor)
                        .frame(width: 3.0, height: fillHeight)
                        .offset(y: fillTop)
                }

                // Thumb cap
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(hex: "#26282C"))
                    .frame(width: thumbWidth, height: thumbHeight)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.white.opacity(isEnabled ? 0.28 : 0.12), lineWidth: 0.8)
                    )
                    .overlay(
                        Capsule()
                            .fill(accentColor)
                            .frame(width: 10, height: 2)
                    )
                    .offset(y: thumbY)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { gesture in
                        guard isEnabled else { return }
                        if dragStartNorm == nil {
                            dragStartNorm = normalized
                        }
                        let base = dragStartNorm ?? normalized
                        let delta = -Double(gesture.translation.height) / Double(usableH)
                        let nextNorm = min(1.0, max(0.0, base + delta))
                        let raw = range.lowerBound + nextNorm * span
                        value = (raw * 10.0).rounded() / 10.0
                    }
                    .onEnded { _ in
                        dragStartNorm = nil
                    }
            )
            .onTapGesture(count: 2) {
                guard isEnabled else { return }
                withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                    value = defaultValue
                }
            }
        }
    }
}

// MARK: - Compact Logarithmic Mini Dial (Q & Freq inside Band Card)

private struct PEQMiniLogDial: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    let isEnabled: Bool
    var dialSize: CGFloat = 46
    let valueText: String
    let numericInputCoordinator: PowerampNumericInputCoordinator?
    let numericSpec: () -> PowerampNumericInputSpec

    @State private var dragStartNorm: Double?

    private var logMin: Double { log(max(1e-6, range.lowerBound)) }
    private var logMax: Double { log(max(range.lowerBound + 1e-6, range.upperBound)) }
    private var logSpan: Double { max(1e-6, logMax - logMin) }

    private var normalized: Double {
        let clamped = min(range.upperBound, max(range.lowerBound, value.isFinite ? value : defaultValue))
        return min(1.0, max(0.0, (log(clamped) - logMin) / logSpan))
    }

    var body: some View {
        let outerRing = max(36, dialSize)
        let innerCap = outerRing * 0.78
        let strokeW = max(2.2, outerRing * 0.06)
        let tickW = max(2.2, outerRing * 0.058)
        let tickH = max(6.0, outerRing * 0.16)
        let tickOffset = -(innerCap * 0.31)

        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .trim(from: 0.0, to: 0.75)
                    .stroke(Color.white.opacity(0.14), style: StrokeStyle(lineWidth: strokeW, lineCap: .round))
                    .rotationEffect(.degrees(135))
                    .frame(width: outerRing, height: outerRing)

                Circle()
                    .trim(from: 0.0, to: max(0.005, normalized * 0.75))
                    .stroke(Color.white.opacity(isEnabled ? 0.88 : 0.30), style: StrokeStyle(lineWidth: strokeW, lineCap: .round))
                    .rotationEffect(.degrees(135))
                    .frame(width: outerRing, height: outerRing)

                Circle()
                    .fill(Color(hex: "#232528"))
                    .frame(width: innerCap, height: innerCap)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))

                Capsule()
                    .fill(Color.white.opacity(isEnabled ? 0.94 : 0.35))
                    .frame(width: tickW, height: tickH)
                    .offset(y: tickOffset)
                    .rotationEffect(.degrees(-135.0 + normalized * 270.0))
            }
            .frame(width: outerRing + 4, height: outerRing + 4)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { gesture in
                        guard isEnabled else { return }
                        if dragStartNorm == nil {
                            dragStartNorm = normalized
                        }
                        let base = dragStartNorm ?? normalized
                        let scale: Double = NSEvent.modifierFlags.contains(.shift) ? 380.0 : 140.0
                        let nextNorm = min(1.0, max(0.0, base - Double(gesture.translation.height) / scale))
                        let expVal = exp(logMin + nextNorm * logSpan)
                        value = min(range.upperBound, max(range.lowerBound, expVal))
                    }
                    .onEnded { _ in
                        dragStartNorm = nil
                    }
            )
            .onTapGesture(count: 2) {
                guard isEnabled else { return }
                withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
                    value = defaultValue
                }
            }

            Text("\(title) \(valueText)")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(isEnabled ? 0.88 : 0.45))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.55)))
                .powerampNumericInput(coordinator: numericInputCoordinator, enabled: isEnabled, spec: numericSpec)
                .help("Right-click to type \(title)")
        }
    }
}

// MARK: - Live Magnitude Response Graph

private struct PEQResponseGraphView: View {
    let parameters: PEQParameters
    let sampleRate: Double

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(hex: "#121316"))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
                )

            Canvas { context, size in
                let w = size.width
                let h = size.height
                let midY = h * 0.5
                let minFreq = 20.0
                let maxFreq = 20_000.0
                let maxDisplayDB = 18.0

                // Horizontal 0 dB & ±9 dB reference lines
                var zeroLine = Path()
                zeroLine.move(to: CGPoint(x: 6, y: midY))
                zeroLine.addLine(to: CGPoint(x: w - 6, y: midY))
                context.stroke(zeroLine, with: .color(.white.opacity(0.20)), lineWidth: 1)

                for db in [-12.0, -6.0, 6.0, 12.0] {
                    let y = midY - CGFloat(db / maxDisplayDB) * (h * 0.42)
                    var p = Path()
                    p.move(to: CGPoint(x: 6, y: y))
                    p.addLine(to: CGPoint(x: w - 6, y: y))
                    context.stroke(p, with: .color(.white.opacity(0.05)), lineWidth: 0.7)
                }

                // Vertical decade markers (100 Hz, 1 kHz, 10 kHz)
                for f in [100.0, 1_000.0, 10_000.0] {
                    let normX = (log10(f) - log10(minFreq)) / (log10(maxFreq) - log10(minFreq))
                    let x = 6 + CGFloat(normX) * (w - 12)
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: 4))
                    p.addLine(to: CGPoint(x: x, y: h - 4))
                    context.stroke(p, with: .color(.white.opacity(0.06)), lineWidth: 0.7)
                }

                let steps = max(80, Int(w / 2.0))
                var curvePath = Path()
                var fillPath = Path()

                for i in 0...steps {
                    let frac = Double(i) / Double(steps)
                    let freq = minFreq * pow(maxFreq / minFreq, frac)
                    let db = RBJBiquadCoefficients.totalMagnitudeDB(
                        parameters: parameters,
                        atFrequencyHz: freq,
                        sampleRate: sampleRate,
                        includePreamp: false
                    )
                    let clampedDB = min(maxDisplayDB, max(-maxDisplayDB, db))
                    let x = 6 + CGFloat(frac) * (w - 12)
                    let y = midY - CGFloat(clampedDB / maxDisplayDB) * (h * 0.42)

                    if i == 0 {
                        curvePath.move(to: CGPoint(x: x, y: y))
                        fillPath.move(to: CGPoint(x: x, y: midY))
                        fillPath.addLine(to: CGPoint(x: x, y: y))
                    } else {
                        curvePath.addLine(to: CGPoint(x: x, y: y))
                        fillPath.addLine(to: CGPoint(x: x, y: y))
                    }
                }
                fillPath.addLine(to: CGPoint(x: w - 6, y: midY))
                fillPath.closeSubpath()

                let isActive = parameters.eqEnabled || parameters.toneEnabled
                let lineColor = isActive ? PowerampConsolePalette.arcCyan : Color.white.opacity(0.32)
                context.fill(fillPath, with: .color(lineColor.opacity(isActive ? 0.16 : 0.05)))
                context.stroke(curvePath, with: .color(lineColor), lineWidth: isActive ? 1.8 : 1.1)
            }

            HStack {
                Text("20Hz")
                Spacer()
                Text(parameters.eqEnabled || parameters.toneEnabled
                     ? String(format: "%+.1f dB PRE", parameters.eqPreampDB)
                     : "BYPASSED")
                Spacer()
                Text("20kHz")
            }
            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white.opacity(0.30))
            .padding(.horizontal, 10)
            .padding(.bottom, 3)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .drawingGroup()
    }
}

// MARK: - AutoEQ Paste Sheet

private struct AutoEQPasteSheet: View {
    @Binding var text: String
    let onCancel: () -> Void
    let onImport: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import AutoEQ Profile")
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(.white)

            Text("Paste Equalizer APO / AutoEQ lines (Preamp: ... dB, Filter N: ON PK Fc ... Hz Gain ... dB Q ...).")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.66))

            TextEditor(text: $text)
                .font(.system(size: 11.5, design: .monospaced))
                .frame(minWidth: 420, minHeight: 200)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(hex: "#121316"))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
                )

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Import", action: onImport)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .background(Color(hex: "#1C1D20"))
    }
}

// MARK: - Persistent Bottom Mini-Player Strip

private struct DSPConsoleMiniPlayerStrip: View {
    @Bindable var playerStore: PlayerStore
    let track: TrackItem
    let accentColor: Color
    let isCompactWidth: Bool
    let onJumpToNowPlaying: () -> Void

    private var progressFraction: Double {
        guard playerStore.duration > 0 else { return 0 }
        return min(1.0, max(0.0, playerStore.currentTime / playerStore.duration))
    }

    var body: some View {
        VStack(spacing: 0) {
            // Thin hairline progress bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                    Rectangle()
                        .fill(accentColor)
                        .frame(width: max(0, geo.size.width * CGFloat(progressFraction)))
                        .animation(.linear(duration: 1.0 / 15.0), value: progressFraction)
                }
            }
            .frame(height: 2)

            HStack(spacing: 10) {
                // Clicking artwork or title/subtitle exits back to full album art
                Button(action: onJumpToNowPlaying) {
                    HStack(spacing: 10) {
                        ArtworkImageView(artworkKey: track.artworkKey, cornerRadius: 7, thumbnail: true)
                            .frame(width: 38, height: 38)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title)
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Text("\(track.effectiveArtist)  •  \(track.effectiveAlbum)")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.62))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Click to return to Now Playing album art")

                HStack(spacing: isCompactWidth ? 6 : 10) {
                    Button {
                        playerStore.skipToPrevious()
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.84))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .help("Previous Track")

                    Button {
                        playerStore.togglePlayPause()
                    } label: {
                        Image(systemName: playerStore.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    .help(playerStore.isPlaying ? "Pause" : "Play")

                    Button {
                        playerStore.skipToNext()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.84))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .help("Next Track")
                }
                .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(PowerampConsolePalette.surfaceElevated)
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
        )
    }
}
