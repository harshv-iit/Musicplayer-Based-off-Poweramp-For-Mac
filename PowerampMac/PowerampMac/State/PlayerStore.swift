//
//  PlayerStore.swift
//  PowerampMac
//

import AppKit
import CoreAudio
import Foundation
import Observation

@MainActor
@Observable
final class PlayerStore {
    private let audioPlayer = AudioEnginePlayer()
    private let nowPlayingService = NowPlayingService()
    private var scanner: LibraryScanner?

    private(set) var queue: [TrackItem] = []
    private var unshuffledQueue: [TrackItem] = []
    private(set) var currentIndex: Int?

    private(set) var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            if isPlaying {
                startTelemetryTimer()
            } else {
                stopTelemetryTimer()
                clearLiveTelemetry()
            }
        }
    }
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    var isScrubbing = false
    var scrubbingPreviewTime: Double = 0

    var isShuffled = false
    var repeatMode: RepeatMode = .off
    var volume: Float = 1.0 {
        didSet {
            audioPlayer.volume = volume
        }
    }

    private(set) var currentArtwork: NSImage?
    private(set) var previousArtwork: NSImage?
    private(set) var nextArtwork: NSImage?
    private(set) var currentPalette: ArtworkPalette = .defaultDark
    private(set) var currentWaveformPeaks: [Float] = []
    private(set) var currentLyrics: [LyricLine] = []
    private(set) var currentLyricsSource: LyricsSource = .none
    private(set) var lrclibCandidates: [LRCLIBRecord] = []
    private(set) var isSearchingLRCLIB = false
    private(set) var lrclibErrorMessage: String?
    private(set) var activeLRCLIBRecord: LRCLIBRecord?
    private(set) var lastSavedLRCLIBPath: String?
    private(set) var lastErrorMessage: String?

    var showLyricsSourceBadge: Bool = true {
        didSet {
            guard !isInitializing else { return }
            UserDefaults.standard.set(showLyricsSourceBadge, forKey: Self.showLyricsSourceBadgeKey)
        }
    }

    var replayGainSettings: ReplayGainSettings = .default {
        didSet {
            let clean = replayGainSettings.sanitized()
            if clean != replayGainSettings {
                replayGainSettings = clean
                return
            }
            guard !isInitializing else { return }
            clean.save()
            audioPlayer.replayGainSettings = clean
        }
    }

    var fadeCrossfadeSettings: FadeCrossfadeSettings = .default {
        didSet {
            let clean = fadeCrossfadeSettings.sanitized()
            if clean != fadeCrossfadeSettings {
                fadeCrossfadeSettings = clean
                return
            }
            guard !isInitializing else { return }
            clean.save()
            audioPlayer.fadeCrossfadeSettings = clean
        }
    }

    var iso226Settings: ISO226LoudnessSettings = .default {
        didSet {
            let clean = iso226Settings.sanitized()
            if clean != iso226Settings {
                iso226Settings = clean
                return
            }
            guard !isInitializing else { return }
            clean.save()
            audioPlayer.iso226Settings = clean
            notifyDSPSnapshotChanged()
        }
    }

    private(set) var currentReplayGainBreakdown: ReplayGainBreakdown = .off
    private(set) var currentISO226Readout: ISO226Readout = .defaultOff

    var isISO226Active: Bool {
        iso226Settings.enabled
    }

    var isISO226HeadroomActive: Bool {
        iso226Settings.enabled && currentISO226Readout.isHeadroomActive
    }

    var iso226CurvePoints: [ISO226CurvePoint] {
        currentISO226Readout.curvePoints
    }

    var isReplayGainActive: Bool {
        guard replayGainSettings.enabled else { return false }
        return currentReplayGainBreakdown.hasUsableTag
            || abs(currentReplayGainBreakdown.finalGainDB) >= 0.05
            || replayGainSettings.untaggedPreampDB != 0.0
    }

    var isReplayGainClippingClamped: Bool {
        replayGainSettings.enabled && currentReplayGainBreakdown.wasClipped
    }

    var stereoWidth: Double = 0.0 {
        didSet {
            let clamped = StereoWidthGainLaw.clamped(stereoWidth)
            if abs(clamped - stereoWidth) > 1e-9 {
                stereoWidth = clamped
                return
            }
            UserDefaults.standard.set(clamped, forKey: Self.stereoWidthKey)
            audioPlayer.updateStereoWidth(clamped, bypassed: stereoWidthBypassed)
            notifyDSPSnapshotChanged()
        }
    }

    var stereoWidthBypassed: Bool = false {
        didSet {
            guard !isInitializing else { return }
            UserDefaults.standard.set(stereoWidthBypassed, forKey: Self.stereoWidthBypassKey)
            audioPlayer.updateStereoWidth(stereoWidth, bypassed: stereoWidthBypassed)
            notifyDSPSnapshotChanged()
        }
    }

    /// Poweramp-style 0.0...1.0 (0%...100%) Stereo Expand control mapped to M/S width `0.0 ... -0.90`.
    var stereoExpandNormalized: Double {
        get {
            let maxExpand = abs(StereoWidthGainLaw.minSlider)
            guard maxExpand > 0 else { return 0.0 }
            return min(1.0, max(0.0, -stereoWidth / maxExpand))
        }
        set {
            stereoWidth = StereoWidthGainLaw.sliderValue(forExpandNormalized: newValue)
        }
    }

    var balance: Double = 0.0 {
        didSet {
            let clamped = balance.isFinite ? min(1.0, max(-1.0, balance)) : 0.0
            if abs(clamped - balance) > 1e-9 {
                balance = clamped
                return
            }
            guard !isInitializing else { return }
            UserDefaults.standard.set(clamped, forKey: Self.balanceKey)
            audioPlayer.updateBalance(Float(clamped))
            notifyDSPSnapshotChanged()
        }
    }

    var monoEnabled: Bool = false {
        didSet {
            guard !isInitializing else { return }
            UserDefaults.standard.set(monoEnabled, forKey: Self.monoEnabledKey)
            audioPlayer.updateMonoEnabled(monoEnabled)
            notifyDSPSnapshotChanged()
        }
    }

    var reverbEnabled: Bool = false {
        didSet {
            guard !isInitializing else { return }
            reverbPresetStore.saveEnabled(reverbEnabled)
            audioPlayer.updateReverb(parameters: reverbParameters, enabled: reverbEnabled)
            notifyDSPSnapshotChanged()
        }
    }

    var reverbParameters: ReverbParameters = .dailyDepth {
        didSet {
            let sanitized = reverbParameters.sanitized()
            if sanitized != reverbParameters {
                reverbParameters = sanitized
                return
            }
            guard !isInitializing else { return }
            reverbPresetStore.saveParameters(sanitized)
            audioPlayer.updateReverb(parameters: sanitized, enabled: reverbEnabled)
            notifyDSPSnapshotChanged()
        }
    }

    var selectedReverbPresetID: String? = ReverbPreset.dailyDepth.id {
        didSet {
            guard !isInitializing else { return }
            reverbPresetStore.saveSelectedPresetID(selectedReverbPresetID)
            notifyDSPSnapshotChanged()
        }
    }

    private(set) var customReverbPresets: [ReverbPreset] = []

    var allReverbPresets: [ReverbPreset] {
        ReverbPreset.builtInPresets + customReverbPresets
    }

    var activeMatchingReverbPreset: ReverbPreset? {
        if let id = selectedReverbPresetID,
           let selected = allReverbPresets.first(where: { $0.id == id }),
           selected.parameters.approximatelyEquals(reverbParameters) {
            return selected
        }
        return allReverbPresets.first(where: { $0.parameters.approximatelyEquals(reverbParameters) })
    }

    var currentReverbPresetLabel: String {
        if let match = activeMatchingReverbPreset {
            return match.name
        }
        if let id = selectedReverbPresetID,
           let selected = allReverbPresets.first(where: { $0.id == id }) {
            return "\(selected.name)*"
        }
        return "Custom"
    }

    var isReverbDSPActive: Bool {
        reverbEnabled && reverbParameters.mix > 1e-4
    }

    var isBalanceActive: Bool {
        abs(balance) >= 0.005
    }

    // MARK: - 64-Bit Parametric EQ & Independent Tone State

    var eqEnabled: Bool = false {
        didSet {
            guard !isInitializing else { return }
            syncPEQParameters()
        }
    }

    var eqPhaseMode: EQPhaseMode = .minimumPhase {
        didSet {
            guard !isInitializing else { return }
            UserDefaults.standard.set(eqPhaseMode.rawValue, forKey: Self.eqPhaseModeKey)
            audioPlayer.updateEQPhaseMode(eqPhaseMode)
            notifyDSPSnapshotChanged()
        }
    }

    func toggleEQPhaseMode() {
        eqPhaseMode = (eqPhaseMode == .minimumPhase) ? .linearPhase : .minimumPhase
    }

    var toneEnabled: Bool = false {
        didSet {
            guard !isInitializing else { return }
            syncPEQParameters()
        }
    }

    var eqPreampDB: Double = 0.0 {
        didSet {
            let clamped = PEQConstants.clampedPreampDB(eqPreampDB)
            if abs(clamped - eqPreampDB) > 1e-9 {
                eqPreampDB = clamped
                return
            }
            guard !isInitializing else { return }
            syncPEQParameters()
        }
    }

    var toneBassDB: Double = 0.0 {
        didSet {
            let clamped = PEQConstants.clampedToneDB(toneBassDB)
            if abs(clamped - toneBassDB) > 1e-9 {
                toneBassDB = clamped
                return
            }
            guard !isInitializing else { return }
            syncPEQParameters()
        }
    }

    var toneTrebleDB: Double = 0.0 {
        didSet {
            let clamped = PEQConstants.clampedToneDB(toneTrebleDB)
            if abs(clamped - toneTrebleDB) > 1e-9 {
                toneTrebleDB = clamped
                return
            }
            guard !isInitializing else { return }
            syncPEQParameters()
        }
    }

    var peqBands: [PEQBand] = PEQBand.defaultStarterBands {
        didSet {
            guard !isInitializing else { return }
            syncPEQParameters()
        }
    }

    var selectedPEQPresetID: String? = PEQPreset.flat.id {
        didSet {
            guard !isInitializing else { return }
            peqPresetStore.saveSelectedPresetID(selectedPEQPresetID)
            notifyDSPSnapshotChanged()
        }
    }

    var selectedLinearPEQPresetID: String? = PEQPreset.flat.id {
        didSet {
            guard !isInitializing else { return }
            if let id = selectedLinearPEQPresetID {
                UserDefaults.standard.set(id, forKey: Self.linearSelectedPresetIDKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.linearSelectedPresetIDKey)
            }
            notifyDSPSnapshotChanged()
        }
    }

    private(set) var customPEQPresets: [PEQPreset] = []
    private(set) var customLinearPEQPresets: [PEQPreset] = []

    var activeCustomPEQPresets: [PEQPreset] {
        eqPhaseMode == .linearPhase ? customLinearPEQPresets : customPEQPresets
    }

    var activeSelectedPEQPresetID: String? {
        get { eqPhaseMode == .linearPhase ? selectedLinearPEQPresetID : selectedPEQPresetID }
        set {
            if eqPhaseMode == .linearPhase {
                selectedLinearPEQPresetID = newValue
            } else {
                selectedPEQPresetID = newValue
            }
        }
    }

    var allPEQPresets: [PEQPreset] {
        PEQPreset.builtInPresets + activeCustomPEQPresets
    }

    var peqParameters: PEQParameters {
        PEQParameters(
            eqEnabled: eqEnabled,
            toneEnabled: toneEnabled,
            eqPreampDB: eqPreampDB,
            bassDB: toneBassDB,
            trebleDB: toneTrebleDB,
            bands: peqBands
        ).sanitized()
    }

    var peqDisplaySampleRate: Double {
        if let sr = currentTrack?.sampleRateHz, sr > 8_000 {
            return Double(sr)
        }
        return 48_000.0
    }

    var activeMatchingPEQPreset: PEQPreset? {
        let current = peqParameters
        if let id = activeSelectedPEQPresetID,
           let preset = allPEQPresets.first(where: { $0.id == id }) {
            let probe = PEQParameters(eqEnabled: true, toneEnabled: false, eqPreampDB: preset.preampDB, bassDB: 0, trebleDB: 0, bands: preset.bands)
            if current.matchesProfile(probe) {
                return preset
            }
        }
        return allPEQPresets.first { preset in
            let probe = PEQParameters(eqEnabled: true, toneEnabled: false, eqPreampDB: preset.preampDB, bassDB: 0, trebleDB: 0, bands: preset.bands)
            return current.matchesProfile(probe)
        }
    }

    var currentPEQPresetLabel: String {
        if let match = activeMatchingPEQPreset {
            return match.name
        }
        if let id = activeSelectedPEQPresetID,
           let selected = allPEQPresets.first(where: { $0.id == id }) {
            return "\(selected.name)*"
        }
        return "Custom"
    }

    var isPEQDSPActive: Bool {
        eqEnabled
    }

    var isToneDSPActive: Bool {
        toneEnabled && (abs(toneBassDB) >= 0.05 || abs(toneTrebleDB) >= 0.05)
    }

    var isAnyDSPActive: Bool {
        isPEQDSPActive || isToneDSPActive || isISO226Active || isStereoDSPActive || isReverbDSPActive || isBalanceActive || monoEnabled
    }

    private(set) var liveStereoCorrelation: Double = 0.0
    private(set) var liveStereoSideMidDB: Double = 0.0
    private(set) var hasStereoSignal: Bool = false
    private(set) var liveLimiterGainReductionDB: Double = 0.0

    var stereoTargetGains: (midGain: Float, sideGain: Float) {
        StereoWidthGainLaw.gains(forSlider: stereoWidth, bypassed: stereoWidthBypassed)
    }

    var stereoSideMidDeltaDB: Double {
        StereoWidthGainLaw.sideMidDeltaDB(forSlider: stereoWidth, bypassed: stereoWidthBypassed)
    }

    var isStereoDSPActive: Bool {
        !stereoWidthBypassed && abs(stereoWidth) >= 0.005
    }

    var lyricsFontScale: CGFloat = 1.0 {
        didSet {
            let clamped = min(1.85, max(0.75, lyricsFontScale))
            if clamped != lyricsFontScale {
                lyricsFontScale = clamped
                return
            }
            UserDefaults.standard.set(Double(clamped), forKey: Self.lyricsScaleKey)
        }
    }

    private static let lyricsScaleKey = "PowerampMac.lyricsFontScale"
    private static let showLyricsSourceBadgeKey = "PowerampMac.showLyricsSourceBadge"
    private static let stereoWidthKey = "PowerampMac.stereoWidth"
    private static let stereoWidthBypassKey = "PowerampMac.stereoWidthBypassed"
    private static let balanceKey = "PowerampMac.balance"
    private static let monoEnabledKey = "PowerampMac.monoEnabled"
    private static let eqPhaseModeKey = "PowerampMac.eqPhaseMode"
    private static let linearCustomPresetsKey = "PowerampMac.linearPhasePEQ.customPresets"
    private static let linearSelectedPresetIDKey = "PowerampMac.linearPhasePEQ.selectedPresetID"

    let outputProfileManager = OutputDeviceProfileManager()
    let bitPerfectManager = BitPerfectDACManager()
    private let reverbPresetStore = ReverbPresetStore()
    private let peqPresetStore = PEQPresetStore()
    private var isInitializing = true
    private var isApplyingOutputProfile = false

    private var lastMPUpdateTimestamp: TimeInterval = 0
    private var artworkLoadTask: Task<Void, Never>?
    private var waveformLoadTask: Task<Void, Never>?
    private var lyricsLoadTask: Task<Void, Never>?
    private var telemetryTimer: Timer?

    var activeLyricIndex: Int? {
        let time = isScrubbing ? scrubbingPreviewTime : currentTime
        return LyricsService.activeLineIndex(in: currentLyrics, at: time)
    }

    var currentTrack: TrackItem? {
        guard let idx = currentIndex, queue.indices.contains(idx) else { return nil }
        return queue[idx]
    }

    var nextTrack: TrackItem? {
        guard let nextIdx = computeNextIndex(after: currentIndex, userInitiated: false) else { return nil }
        return queue[nextIdx]
    }

    var previousTrack: TrackItem? {
        guard let prevIdx = computePreviousIndex(before: currentIndex) else { return nil }
        return queue[prevIdx]
    }

    init() {
        let savedLyricsScale = UserDefaults.standard.double(forKey: Self.lyricsScaleKey)
        if savedLyricsScale >= 0.75 && savedLyricsScale <= 1.85 {
            self.lyricsFontScale = CGFloat(savedLyricsScale)
        }
        if UserDefaults.standard.object(forKey: Self.stereoWidthKey) != nil {
            self.stereoWidth = StereoWidthGainLaw.clamped(UserDefaults.standard.double(forKey: Self.stereoWidthKey))
        }
        if UserDefaults.standard.object(forKey: Self.stereoWidthBypassKey) != nil {
            self.stereoWidthBypassed = UserDefaults.standard.bool(forKey: Self.stereoWidthBypassKey)
        }
        if UserDefaults.standard.object(forKey: Self.balanceKey) != nil {
            let savedBal = UserDefaults.standard.double(forKey: Self.balanceKey)
            self.balance = savedBal.isFinite ? min(1.0, max(-1.0, savedBal)) : 0.0
        }
        if UserDefaults.standard.object(forKey: Self.monoEnabledKey) != nil {
            self.monoEnabled = UserDefaults.standard.bool(forKey: Self.monoEnabledKey)
        }
        if UserDefaults.standard.object(forKey: Self.showLyricsSourceBadgeKey) != nil {
            self.showLyricsSourceBadge = UserDefaults.standard.bool(forKey: Self.showLyricsSourceBadgeKey)
        }
        self.replayGainSettings = ReplayGainSettings.load()
        self.fadeCrossfadeSettings = FadeCrossfadeSettings.load()
        self.iso226Settings = ISO226LoudnessSettings.load()

        let savedReverb = reverbPresetStore.loadState()
        self.reverbEnabled = savedReverb.enabled
        self.reverbParameters = savedReverb.parameters
        self.selectedReverbPresetID = savedReverb.selectedPresetID
        self.customReverbPresets = savedReverb.customPresets

        let savedPEQ = peqPresetStore.loadState()
        self.eqEnabled = savedPEQ.parameters.eqEnabled
        self.toneEnabled = savedPEQ.parameters.toneEnabled
        self.eqPreampDB = savedPEQ.parameters.eqPreampDB
        self.toneBassDB = savedPEQ.parameters.bassDB
        self.toneTrebleDB = savedPEQ.parameters.trebleDB
        self.peqBands = savedPEQ.parameters.bands
        self.selectedPEQPresetID = savedPEQ.selectedPresetID
        self.customPEQPresets = savedPEQ.customPresets

        if let rawPhase = UserDefaults.standard.string(forKey: Self.eqPhaseModeKey),
           let phase = EQPhaseMode(rawValue: rawPhase) {
            self.eqPhaseMode = phase
        }
        if let linearData = UserDefaults.standard.data(forKey: Self.linearCustomPresetsKey),
           let decoded = try? JSONDecoder().decode([PEQPreset].self, from: linearData) {
            self.customLinearPEQPresets = decoded
        }
        if let linearID = UserDefaults.standard.string(forKey: Self.linearSelectedPresetIDKey) {
            self.selectedLinearPEQPresetID = linearID
        }

        isInitializing = false
        audioPlayer.updateStereoWidth(stereoWidth, bypassed: stereoWidthBypassed)
        audioPlayer.updateBalance(Float(balance))
        audioPlayer.updateMonoEnabled(monoEnabled)
        audioPlayer.updateReverb(parameters: reverbParameters, enabled: reverbEnabled)
        audioPlayer.updateEQPhaseMode(eqPhaseMode)
        audioPlayer.updatePEQ(parameters: peqParameters)
        audioPlayer.replayGainSettings = replayGainSettings
        audioPlayer.fadeCrossfadeSettings = fadeCrossfadeSettings
        audioPlayer.iso226Settings = iso226Settings
        self.currentReplayGainBreakdown = audioPlayer.currentReplayGainBreakdown
        self.currentISO226Readout = audioPlayer.currentISO226Readout
        audioPlayer.bitPerfectModeEnabled = bitPerfectManager.isEnabled
        if bitPerfectManager.isEnabled {
            let initialDevice = SampleRateManager.queryDefaultOutputDeviceID()
            if initialDevice != kAudioObjectUnknown {
                audioPlayer.setOutputDevice(initialDevice)
            }
        }
        bindAudioEngine()
        audioPlayer.syncISO226(force: true)
        bindRemoteCommands()
        bindOutputProfileManager()
        syncBitPerfectState()
    }

    // MARK: - Bit-Perfect DAC Control

    func refreshBitPerfectOutputDevices() {
        bitPerfectManager.refreshAvailableOutputDevices()
    }

    func setBitPerfectTargetDevice(_ deviceID: AudioDeviceID) {
        bitPerfectManager.selectedDeviceID = deviceID
        if bitPerfectManager.isEnabled {
            setBitPerfectEnabled(true)
        }
    }

    func setBitPerfectEnabled(_ enabled: Bool) {
        bitPerfectManager.refreshAvailableOutputDevices()
        let trackSR = Double(currentTrack?.sampleRateHz ?? 0)
        let trackBits = currentTrack?.bitDepth ?? 0
        if enabled {
            let liveDefaultID = SampleRateManager.queryDefaultOutputDeviceID()
            let chosenID = bitPerfectManager.selectedDeviceID
            let targetDeviceID: AudioDeviceID = {
                if chosenID != kAudioObjectUnknown && BitPerfectDACManager.isDeviceAlive(chosenID) {
                    return chosenID
                }
                if liveDefaultID != kAudioObjectUnknown {
                    return liveDefaultID
                }
                return audioPlayer.sampleRateManager.currentDeviceID
            }()

            // Strict CoreAudio sequence:
            // 1. Stop AVAudioEngine before hogging so macOS doesn't bounce an open stream.
            let saved = audioPlayer.suspendForHardwareLock()

            // 2. Acquire Hog Mode + Integer Physical Format on the exact target DAC.
            bitPerfectManager.setEnabled(
                true,
                deviceID: targetDeviceID,
                trackSampleRate: trackSR,
                trackBitDepth: trackBits
            )

            // 3. Pin AVAudioEngine.outputNode to that exact same AudioDeviceID and verify readback.
            audioPlayer.bitPerfectModeEnabled = true
            let bindStatus = audioPlayer.setOutputDevice(targetDeviceID, force: true)
            let actualBoundID = audioPlayer.currentOutputUnitDeviceID()
            bitPerfectManager.setBindDiagnostics(actualBoundDeviceID: actualBoundID, status: bindStatus)

            // 4. Resume playback if it was running before the switch.
            if saved.wasPlaying {
                audioPlayer.seek(to: saved.savedTime)
                audioPlayer.play()
                isPlaying = audioPlayer.isPlaying
            }
        } else {
            let saved = audioPlayer.suspendForHardwareLock()
            let fallbackDeviceID = SampleRateManager.queryDefaultOutputDeviceID()
            bitPerfectManager.setEnabled(
                false,
                deviceID: fallbackDeviceID,
                trackSampleRate: trackSR,
                trackBitDepth: trackBits
            )
            audioPlayer.bitPerfectModeEnabled = false
            audioPlayer.clearBoundOutputDevice()
            bitPerfectManager.setBindDiagnostics(
                actualBoundDeviceID: audioPlayer.currentOutputUnitDeviceID(),
                status: noErr
            )
            if saved.wasPlaying {
                audioPlayer.seek(to: saved.savedTime)
                audioPlayer.play()
                isPlaying = audioPlayer.isPlaying
            }
        }
    }

    func setBitPerfectIntegerMode(_ prefer: Bool) {
        let deviceID = bitPerfectManager.lockedDeviceID != kAudioObjectUnknown
            ? bitPerfectManager.lockedDeviceID
            : (bitPerfectManager.selectedDeviceID != kAudioObjectUnknown
                ? bitPerfectManager.selectedDeviceID
                : SampleRateManager.queryDefaultOutputDeviceID())
        let trackSR = Double(currentTrack?.sampleRateHz ?? 0)
        let trackBits = currentTrack?.bitDepth ?? 0
        bitPerfectManager.setPreferIntegerMode(
            prefer,
            deviceID: deviceID,
            trackSampleRate: trackSR,
            trackBitDepth: trackBits
        )
    }

    func syncBitPerfectState() {
        bitPerfectManager.refreshAvailableOutputDevices()
        let chosenID = bitPerfectManager.selectedDeviceID
        let deviceID: AudioDeviceID = {
            if bitPerfectManager.lockedDeviceID != kAudioObjectUnknown && BitPerfectDACManager.isDeviceAlive(bitPerfectManager.lockedDeviceID) {
                return bitPerfectManager.lockedDeviceID
            }
            if chosenID != kAudioObjectUnknown && BitPerfectDACManager.isDeviceAlive(chosenID) {
                return chosenID
            }
            return SampleRateManager.queryDefaultOutputDeviceID()
        }()
        let trackSR = Double(currentTrack?.sampleRateHz ?? 0)
        let trackBits = currentTrack?.bitDepth ?? 0
        bitPerfectManager.syncForDeviceAndTrack(
            deviceID: deviceID,
            trackSampleRate: trackSR,
            trackBitDepth: trackBits
        )
        if bitPerfectManager.isEnabled && deviceID != kAudioObjectUnknown {
            let bindStatus = audioPlayer.setOutputDevice(deviceID)
            bitPerfectManager.setBindDiagnostics(
                actualBoundDeviceID: audioPlayer.currentOutputUnitDeviceID(),
                status: bindStatus
            )
        } else {
            bitPerfectManager.setBindDiagnostics(
                actualBoundDeviceID: audioPlayer.currentOutputUnitDeviceID(),
                status: noErr
            )
        }
    }

    // MARK: - Per-Output Device Profile Binding

    private func bindOutputProfileManager() {
        outputProfileManager.captureCurrentSnapshot = { [weak self] in
            guard let self else { return .safeFlat }
            return self.captureCurrentDSPSnapshot()
        }
        outputProfileManager.onApplyProfile = { [weak self] snapshot in
            self?.applyDSPSnapshot(snapshot)
        }
        audioPlayer.bindOutputDeviceChanged { [weak self] deviceID, deviceName in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.bitPerfectManager.isEnabled && self.bitPerfectManager.isHoldingActiveLock(onOtherThan: deviceID) {
                    return
                }
                self.outputProfileManager.handleObservedDeviceChanged(
                    deviceID: deviceID,
                    fallbackDeviceName: deviceName
                )
            }
        }
    }

    func captureCurrentDSPSnapshot() -> DSPProfileSnapshot {
        DSPProfileSnapshot(
            eq: EQProfileSnapshot(
                enabled: eqEnabled,
                selectedPresetID: selectedPEQPresetID,
                eqPreampDB: eqPreampDB,
                bands: peqBands,
                toneEnabled: toneEnabled,
                toneBassDB: toneBassDB,
                toneTrebleDB: toneTrebleDB
            ),
            iso226: iso226Settings.sanitized(),
            stereo: StereoProfileSnapshot(
                stereoWidth: stereoWidth,
                stereoWidthBypassed: stereoWidthBypassed,
                balance: balance,
                monoEnabled: monoEnabled
            ),
            reverb: ReverbProfileSnapshot(
                enabled: reverbEnabled,
                selectedPresetID: selectedReverbPresetID,
                parameters: reverbParameters.sanitized()
            )
        )
    }

    func applyDSPSnapshot(_ snapshot: DSPProfileSnapshot) {
        let wasApplying = isApplyingOutputProfile
        isApplyingOutputProfile = true
        let wasInit = isInitializing
        isInitializing = true
        defer {
            isInitializing = wasInit
            isApplyingOutputProfile = wasApplying
        }

        // EQ & Tone
        eqEnabled = snapshot.eq.enabled
        selectedPEQPresetID = snapshot.eq.selectedPresetID
        eqPreampDB = PEQConstants.clampedPreampDB(snapshot.eq.eqPreampDB)
        peqBands = Array(snapshot.eq.bands.prefix(PEQConstants.maxBands)).map { $0.sanitized() }
        toneEnabled = snapshot.eq.toneEnabled
        toneBassDB = PEQConstants.clampedToneDB(snapshot.eq.toneBassDB)
        toneTrebleDB = PEQConstants.clampedToneDB(snapshot.eq.toneTrebleDB)

        // ISO 226:2023
        let cleanISO = snapshot.iso226.sanitized()
        iso226Settings = cleanISO

        // Stereo / Spatial
        stereoWidth = StereoWidthGainLaw.clamped(snapshot.stereo.stereoWidth)
        stereoWidthBypassed = snapshot.stereo.stereoWidthBypassed
        balance = snapshot.stereo.balance.isFinite ? min(1.0, max(-1.0, snapshot.stereo.balance)) : 0.0
        monoEnabled = snapshot.stereo.monoEnabled

        // Reverb
        reverbEnabled = snapshot.reverb.enabled
        selectedReverbPresetID = snapshot.reverb.selectedPresetID
        reverbParameters = snapshot.reverb.parameters.sanitized()

        // Persist each subsystem cleanly
        UserDefaults.standard.set(stereoWidth, forKey: Self.stereoWidthKey)
        UserDefaults.standard.set(stereoWidthBypassed, forKey: Self.stereoWidthBypassKey)
        UserDefaults.standard.set(balance, forKey: Self.balanceKey)
        UserDefaults.standard.set(monoEnabled, forKey: Self.monoEnabledKey)
        cleanISO.save()
        reverbPresetStore.saveEnabled(reverbEnabled)
        reverbPresetStore.saveSelectedPresetID(selectedReverbPresetID)
        reverbPresetStore.saveParameters(reverbParameters)
        peqPresetStore.saveSelectedPresetID(selectedPEQPresetID)
        peqPresetStore.saveParameters(peqParameters)

        // Push to audio engine & force ISO 226 hardware dB / curve refresh
        audioPlayer.updateStereoWidth(stereoWidth, bypassed: stereoWidthBypassed)
        audioPlayer.updateBalance(Float(balance))
        audioPlayer.updateMonoEnabled(monoEnabled)
        audioPlayer.updateReverb(parameters: reverbParameters, enabled: reverbEnabled)
        audioPlayer.updatePEQ(parameters: peqParameters)
        audioPlayer.iso226Settings = cleanISO
        audioPlayer.syncISO226(force: true)
    }

    private func notifyDSPSnapshotChanged() {
        guard !isInitializing, !isApplyingOutputProfile else { return }
        outputProfileManager.recordLiveTweaks(captureCurrentDSPSnapshot())
    }

    func resetReplayGainSettings() {
        replayGainSettings = .default
    }

    func resetFadeCrossfadeSettings() {
        fadeCrossfadeSettings = .default
    }

    func resetISO226Settings() {
        iso226Settings = .default
    }

    func resetStereoWidth() {
        stereoWidth = 0.0
    }

    func resetStereoAndOutputControls() {
        balance = 0.0
        stereoWidth = 0.0
        stereoWidthBypassed = false
        monoEnabled = false
    }

    func selectReverbPreset(_ preset: ReverbPreset) {
        selectedReverbPresetID = preset.id
        reverbParameters = preset.parameters.sanitized()
    }

    func saveCustomReverbPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let existingIdx = customReverbPresets.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            let existingID = customReverbPresets[existingIdx].id
            customReverbPresets[existingIdx] = ReverbPreset(
                id: existingID,
                name: trimmed,
                parameters: reverbParameters.sanitized(),
                isBuiltIn: false
            )
            selectedReverbPresetID = existingID
        } else {
            let newPreset = ReverbPreset(
                id: "custom.\(UUID().uuidString)",
                name: trimmed,
                parameters: reverbParameters.sanitized(),
                isBuiltIn: false
            )
            customReverbPresets.append(newPreset)
            selectedReverbPresetID = newPreset.id
        }
        reverbPresetStore.saveCustomPresets(customReverbPresets)
    }

    func deleteCustomReverbPreset(id: String) {
        customReverbPresets.removeAll { $0.id == id }
        reverbPresetStore.saveCustomPresets(customReverbPresets)
        if selectedReverbPresetID == id {
            selectedReverbPresetID = ReverbPreset.dailyDepth.id
        }
    }

    func resetReverbToActiveOrDefaultPreset() {
        if let id = selectedReverbPresetID,
           let preset = allReverbPresets.first(where: { $0.id == id }) {
            reverbParameters = preset.parameters
        } else {
            selectReverbPreset(.dailyDepth)
        }
    }

    func resetAllCustomReverbPresets() {
        customReverbPresets = []
        reverbPresetStore.clearCustomPresets()
        selectReverbPreset(.dailyDepth)
    }

    func defaultReverbValue(for keyPath: WritableKeyPath<ReverbParameters, Double>) -> Double {
        if let id = selectedReverbPresetID,
           let preset = allReverbPresets.first(where: { $0.id == id }) {
            return preset.parameters[keyPath: keyPath]
        }
        return ReverbParameters.dailyDepth[keyPath: keyPath]
    }

    // MARK: - PEQ & AutoEQ Actions

    private func syncPEQParameters() {
        let params = peqParameters
        peqPresetStore.saveParameters(params)
        audioPlayer.updatePEQ(parameters: params)
        notifyDSPSnapshotChanged()
    }

    func addPEQBand() {
        guard peqBands.count < PEQConstants.maxBands else { return }
        let idx = peqBands.count
        let newBand = PEQBand(
            enabled: true,
            type: .peaking,
            freqHz: 1_000.0,
            gainDB: 0.0,
            q: 1.40,
            routing: .stereo,
            colorHex: PEQConstants.defaultColor(forIndex: idx),
            isLocked: false
        )
        peqBands.append(newBand)
    }

    func deletePEQBand(id: UUID) {
        peqBands.removeAll { $0.id == id }
    }

    func updatePEQBand(id: UUID, _ mutate: (inout PEQBand) -> Void) {
        guard let idx = peqBands.firstIndex(where: { $0.id == id }) else { return }
        var band = peqBands[idx]
        mutate(&band)
        peqBands[idx] = band.sanitized()
    }

    func cyclePEQBandColor(id: UUID) {
        updatePEQBand(id: id) { band in
            let palette = PEQConstants.defaultBandColors
            if let currentIdx = palette.firstIndex(where: { $0.caseInsensitiveCompare(band.colorHex) == .orderedSame }) {
                band.colorHex = palette[(currentIdx + 1) % palette.count]
            } else {
                band.colorHex = palette[0]
            }
        }
    }

    var areAllPEQBandsLocked: Bool {
        !peqBands.isEmpty && peqBands.allSatisfy(\.isLocked)
    }

    var isMidSidePEQActive: Bool {
        eqEnabled && peqBands.contains { $0.enabled && ($0.routing == .mid || $0.routing == .side) }
    }

    func toggleLockAllPEQBands() {
        guard !peqBands.isEmpty else { return }
        let shouldLock = !areAllPEQBandsLocked
        peqBands = peqBands.map { band in
            var copy = band
            copy.isLocked = shouldLock
            return copy
        }
    }

    func resetPEQToFlat() {
        activeSelectedPEQPresetID = PEQPreset.flat.id
        eqPreampDB = 0.0
        peqBands = PEQBand.defaultStarterBands
    }

    func resetToneControls() {
        toneBassDB = 0.0
        toneTrebleDB = 0.0
    }

    func selectPEQPreset(_ preset: PEQPreset) {
        activeSelectedPEQPresetID = preset.id
        isInitializing = true
        eqPreampDB = PEQConstants.clampedPreampDB(preset.preampDB)
        peqBands = Array(preset.bands.prefix(PEQConstants.maxBands)).map { $0.sanitized() }
        isInitializing = false
        syncPEQParameters()
    }

    private func persistLinearCustomPresets() {
        if let data = try? JSONEncoder().encode(customLinearPEQPresets) {
            UserDefaults.standard.set(data, forKey: Self.linearCustomPresetsKey)
        }
    }

    func saveCustomPEQPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let snapshotBands = Array(peqBands.prefix(PEQConstants.maxBands)).map { $0.sanitized() }
        let snapshotPreamp = PEQConstants.clampedPreampDB(eqPreampDB)

        if eqPhaseMode == .linearPhase {
            if let existingIdx = customLinearPEQPresets.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                let existingID = customLinearPEQPresets[existingIdx].id
                customLinearPEQPresets[existingIdx] = PEQPreset(
                    id: existingID,
                    name: trimmed,
                    preampDB: snapshotPreamp,
                    bands: snapshotBands,
                    isBuiltIn: false
                )
                selectedLinearPEQPresetID = existingID
            } else {
                let newPreset = PEQPreset(
                    id: "custom.linpeq.\(UUID().uuidString)",
                    name: trimmed,
                    preampDB: snapshotPreamp,
                    bands: snapshotBands,
                    isBuiltIn: false
                )
                customLinearPEQPresets.append(newPreset)
                selectedLinearPEQPresetID = newPreset.id
            }
            persistLinearCustomPresets()
        } else {
            if let existingIdx = customPEQPresets.firstIndex(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                let existingID = customPEQPresets[existingIdx].id
                customPEQPresets[existingIdx] = PEQPreset(
                    id: existingID,
                    name: trimmed,
                    preampDB: snapshotPreamp,
                    bands: snapshotBands,
                    isBuiltIn: false
                )
                selectedPEQPresetID = existingID
            } else {
                let newPreset = PEQPreset(
                    id: "custom.peq.\(UUID().uuidString)",
                    name: trimmed,
                    preampDB: snapshotPreamp,
                    bands: snapshotBands,
                    isBuiltIn: false
                )
                customPEQPresets.append(newPreset)
                selectedPEQPresetID = newPreset.id
            }
            peqPresetStore.saveCustomPresets(customPEQPresets)
        }
    }

    func renameCustomPEQPreset(id: String, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if eqPhaseMode == .linearPhase {
            guard let idx = customLinearPEQPresets.firstIndex(where: { $0.id == id }) else { return }
            customLinearPEQPresets[idx].name = trimmed
            persistLinearCustomPresets()
        } else {
            guard let idx = customPEQPresets.firstIndex(where: { $0.id == id }) else { return }
            customPEQPresets[idx].name = trimmed
            peqPresetStore.saveCustomPresets(customPEQPresets)
        }
    }

    func deleteCustomPEQPreset(id: String) {
        if eqPhaseMode == .linearPhase {
            customLinearPEQPresets.removeAll { $0.id == id }
            persistLinearCustomPresets()
            if selectedLinearPEQPresetID == id {
                selectedLinearPEQPresetID = PEQPreset.flat.id
            }
        } else {
            customPEQPresets.removeAll { $0.id == id }
            peqPresetStore.saveCustomPresets(customPEQPresets)
            if selectedPEQPresetID == id {
                selectedPEQPresetID = PEQPreset.flat.id
            }
        }
    }

    @discardableResult
    func importAutoEQ(text: String) -> AutoEQParseResult {
        let result = AutoEQParser.parse(text)
        guard !result.bands.isEmpty || result.preampDB != nil else {
            return result
        }
        isInitializing = true
        if let preamp = result.preampDB {
            eqPreampDB = PEQConstants.clampedPreampDB(preamp)
        }
        if !result.bands.isEmpty {
            peqBands = result.bands
            eqEnabled = true
        }
        activeSelectedPEQPresetID = nil
        isInitializing = false
        if eqPhaseMode == .minimumPhase {
            peqPresetStore.saveSelectedPresetID(nil)
        }
        syncPEQParameters()
        return result
    }

    func attachScanner(_ scanner: LibraryScanner) {
        self.scanner = scanner
    }

    // MARK: - Queue & Playback Actions

    func play(track: TrackItem, in contextTracks: [TrackItem]) {
        let baseQueue = contextTracks.isEmpty ? [track] : contextTracks
        unshuffledQueue = baseQueue

        if isShuffled {
            var remaining = baseQueue.filter { $0.filePath != track.filePath }
            remaining.shuffle()
            queue = [track] + remaining
            currentIndex = 0
        } else {
            queue = baseQueue
            currentIndex = baseQueue.firstIndex(where: { $0.filePath == track.filePath }) ?? 0
        }

        startCurrentTrack(startPaused: false, isManual: true)
    }

    func enqueueNext(_ track: TrackItem) {
        guard let idx = currentIndex, queue.indices.contains(idx) else {
            play(track: track, in: [track])
            return
        }
        queue.insert(track, at: idx + 1)
        unshuffledQueue.append(track)
        audioPlayer.updateNextTrack(nextTrack)
        refreshAdjacentArtworks()
    }

    func playAtQueueIndex(_ index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        startCurrentTrack(startPaused: false, isManual: true)
    }

    func togglePlayPause() {
        guard currentTrack != nil else { return }
        audioPlayer.togglePlayPause()
        isPlaying = audioPlayer.isPlaying
        nowPlayingService.updateElapsedTimeOnly(currentTime, isPlaying: isPlaying)
    }

    func playCurrent() {
        guard currentTrack != nil else { return }
        audioPlayer.play()
        isPlaying = audioPlayer.isPlaying
        nowPlayingService.updateElapsedTimeOnly(currentTime, isPlaying: isPlaying)
    }

    func pause() {
        audioPlayer.pause()
        isPlaying = false
        clearLiveTelemetry()
        nowPlayingService.updateElapsedTimeOnly(currentTime, isPlaying: false)
    }

    private func clearLiveTelemetry() {
        hasStereoSignal = false
        liveStereoCorrelation = 0.0
        liveStereoSideMidDB = 0.0
        liveLimiterGainReductionDB = 0.0
    }

    func skipToNext() {
        guard let nextIdx = computeNextIndex(after: currentIndex, userInitiated: true) else {
            if let first = queue.indices.first, repeatMode == .all {
                currentIndex = first
                startCurrentTrack(startPaused: false, isManual: true)
            }
            return
        }
        currentIndex = nextIdx
        startCurrentTrack(startPaused: false, isManual: true)
    }

    func skipToPrevious(forcePrevious: Bool = false) {
        guard currentTrack != nil else { return }
        if !forcePrevious && currentTime > 3.0 {
            seek(to: 0)
            return
        }
        guard let prevIdx = computePreviousIndex(before: currentIndex) else {
            seek(to: 0)
            return
        }
        currentIndex = prevIdx
        startCurrentTrack(startPaused: false, isManual: true)
    }

    func seek(to seconds: Double) {
        guard currentTrack != nil else { return }
        let clamped = max(0, min(seconds, duration))
        currentTime = clamped
        audioPlayer.seek(to: clamped)
        nowPlayingService.updateElapsedTimeOnly(clamped, isPlaying: isPlaying)
    }

    func toggleShuffle() {
        isShuffled.toggle()
        guard let current = currentTrack else { return }

        if isShuffled {
            var rest = unshuffledQueue.filter { $0.filePath != current.filePath }
            rest.shuffle()
            queue = [current] + rest
            currentIndex = 0
        } else {
            queue = unshuffledQueue
            currentIndex = queue.firstIndex(where: { $0.filePath == current.filePath }) ?? 0
        }

        audioPlayer.updateNextTrack(nextTrack)
        refreshAdjacentArtworks()
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
        audioPlayer.updateNextTrack(nextTrack)
        refreshAdjacentArtworks()
    }

    func dismissError() {
        lastErrorMessage = nil
    }

    // MARK: - Internal Playback Coordination

    private func startCurrentTrack(startPaused: Bool, isManual: Bool = false) {
        guard let track = currentTrack else { return }
        lastErrorMessage = nil
        duration = track.duration
        currentTime = 0

        if isManual {
            audioPlayer.transitionToTrack(track: track, nextTrack: nextTrack, startPaused: startPaused, isManual: true)
        } else {
            audioPlayer.loadAndPlay(track: track, nextTrack: nextTrack, startPaused: startPaused)
        }
        isPlaying = audioPlayer.isPlaying
        if audioPlayer.activeTrackFilePath == track.filePath, audioPlayer.duration > 0 {
            duration = audioPlayer.duration
        } else {
            duration = track.duration
        }

        loadArtworkAndPalette(for: track)
        loadWaveform(for: track)
        loadLyrics(for: track)
        syncBitPerfectState()
        refreshAdjacentArtworks()

        nowPlayingService.updateNowPlaying(
            track: track,
            elapsedTime: 0,
            duration: duration,
            isPlaying: isPlaying,
            artworkImage: currentArtwork
        )
    }

    private func handleTrackFinished(alreadyTransitionedToNext: Bool) {
        if alreadyTransitionedToNext, let nextIdx = computeNextIndex(after: currentIndex, userInitiated: false) {
            currentIndex = nextIdx
            guard let track = currentTrack else { return }

            isPlaying = audioPlayer.isPlaying
            currentTime = 0
            duration = audioPlayer.duration > 0 ? audioPlayer.duration : track.duration

            // Inform AudioEnginePlayer about the *new* track-after-next for continuous gapless chains.
            audioPlayer.updateNextTrack(nextTrack)

            loadArtworkAndPalette(for: track)
            loadWaveform(for: track)
            loadLyrics(for: track)
            syncBitPerfectState()
            refreshAdjacentArtworks()

            nowPlayingService.updateNowPlaying(
                track: track,
                elapsedTime: 0,
                duration: duration,
                isPlaying: isPlaying,
                artworkImage: currentArtwork
            )
            return
        }

        if repeatMode == .one, currentTrack != nil {
            startCurrentTrack(startPaused: false)
            return
        }

        if let nextIdx = computeNextIndex(after: currentIndex, userInitiated: false) {
            currentIndex = nextIdx
            startCurrentTrack(startPaused: false)
        } else {
            isPlaying = false
            currentTime = duration
            nowPlayingService.updateElapsedTimeOnly(duration, isPlaying: false)
        }
    }

    private func computeNextIndex(after index: Int?, userInitiated: Bool) -> Int? {
        guard let idx = index, !queue.isEmpty else { return nil }
        if !userInitiated && repeatMode == .one {
            return idx
        }
        let candidate = idx + 1
        if candidate < queue.count {
            return candidate
        }
        if repeatMode == .all {
            return 0
        }
        return nil
    }

    private func computePreviousIndex(before index: Int?) -> Int? {
        guard let idx = index, !queue.isEmpty else { return nil }
        let candidate = idx - 1
        if candidate >= 0 {
            return candidate
        }
        if repeatMode == .all {
            return queue.count - 1
        }
        return nil
    }

    // MARK: - Artwork, Palette & Waveform

    private func loadArtworkAndPalette(for track: TrackItem) {
        artworkLoadTask?.cancel()

        // Fast immediate color hint from database if available
        if let primary = track.dominantColorHex {
            currentPalette = ArtworkPalette(
                primaryHex: primary,
                secondaryHex: track.secondaryColorHex ?? ArtworkPalette.defaultDark.secondaryHex,
                accentHex: primary
            )
        } else {
            currentPalette = .defaultDark
        }

        guard let key = track.artworkKey else {
            currentArtwork = nil
            return
        }

        let trackPath = track.filePath
        artworkLoadTask = Task {
            let image = await ArtworkCache.shared.image(forKey: key, thumbnail: false)
            guard !Task.isCancelled, currentTrack?.filePath == trackPath else { return }
            self.currentArtwork = image
            if let image {
                self.currentPalette = ArtworkCache.extractPalette(from: image)
            }
            self.nowPlayingService.updateNowPlaying(
                track: track,
                elapsedTime: self.currentTime,
                duration: self.duration,
                isPlaying: self.isPlaying,
                artworkImage: image
            )
        }
    }

    private func refreshAdjacentArtworks() {
        let prevKey = previousTrack?.artworkKey
        let nextKey = nextTrack?.artworkKey

        Task {
            let prevImg: NSImage? = if let prevKey {
                await ArtworkCache.shared.image(forKey: prevKey, thumbnail: false)
            } else {
                nil
            }
            let nextImg: NSImage? = if let nextKey {
                await ArtworkCache.shared.image(forKey: nextKey, thumbnail: false)
            } else {
                nil
            }
            self.previousArtwork = prevImg
            self.nextArtwork = nextImg
        }
    }

    private func loadWaveform(for track: TrackItem) {
        waveformLoadTask?.cancel()

        if let cached = track.decodedWaveformPeaks {
            currentWaveformPeaks = cached
            return
        }

        // Immediate deterministic placeholder waveform so the Poweramp wavebar is always responsive.
        currentWaveformPeaks = Self.placeholderWaveform(seed: track.filePath, count: 96)

        let trackPath = track.filePath
        let trackURL = track.url
        waveformLoadTask = Task {
            guard let peaksData = await AudioMetadataExtractor.computeWaveformPeaks(for: trackURL, barCount: 96) else {
                return
            }
            guard !Task.isCancelled else { return }

            let peaks = peaksData.map { Float($0) / 255.0 }
            if currentTrack?.filePath == trackPath {
                self.currentWaveformPeaks = peaks
            }
            if let scanner {
                await scanner.saveWaveformPeaks(filePath: trackPath, data: peaksData)
            }
        }
    }

    private func loadLyrics(for track: TrackItem) {
        lyricsLoadTask?.cancel()
        currentLyrics = []
        currentLyricsSource = .none
        lrclibCandidates = []
        isSearchingLRCLIB = false
        lrclibErrorMessage = nil
        activeLRCLIBRecord = nil
        lastSavedLRCLIBPath = nil
        let trackPath = track.filePath
        let trackURL = track.url
        let trackTitle = track.title
        lyricsLoadTask = Task {
            let result = await LyricsService.loadLyrics(for: trackURL, trackTitle: trackTitle)
            guard !Task.isCancelled, currentTrack?.filePath == trackPath else { return }
            self.currentLyrics = result.lines
            self.currentLyricsSource = result.source
        }
    }

    // MARK: - LRCLIB Online Synced Lyrics

    func searchOnlineLyrics(for track: TrackItem, manualQuery: String? = nil) {
        let trackPath = track.filePath
        isSearchingLRCLIB = true
        lrclibErrorMessage = nil
        lastSavedLRCLIBPath = nil
        Task {
            do {
                let matches = try await LRCLIBClient.lookupBestMatches(for: track, manualQuery: manualQuery)
                guard currentTrack?.filePath == trackPath else { return }
                self.isSearchingLRCLIB = false
                self.lrclibCandidates = matches
                if matches.isEmpty {
                    self.lrclibErrorMessage = "No matches found on LRCLIB. Try adjusting the search query."
                }
            } catch {
                guard currentTrack?.filePath == trackPath else { return }
                self.isSearchingLRCLIB = false
                self.lrclibErrorMessage = error.localizedDescription
            }
        }
    }

    func applyLRCLIBRecord(_ record: LRCLIBRecord) {
        guard let text = record.preferredLyricsText else {
            lrclibErrorMessage = LRCLIBError.emptyLyrics.localizedDescription
            return
        }
        let parsed = LyricsService.parseEmbeddedLyricsText(text)
        guard !parsed.isEmpty else {
            lrclibErrorMessage = LRCLIBError.emptyLyrics.localizedDescription
            return
        }
        activeLRCLIBRecord = record
        currentLyrics = parsed
        currentLyricsSource = .online
        lrclibErrorMessage = nil
        lastSavedLRCLIBPath = nil
    }

    func saveActiveLRCLIBToSidecar() {
        guard let track = currentTrack,
              let record = activeLRCLIBRecord,
              let text = record.preferredLyricsText else {
            return
        }
        do {
            let savedURL = try LRCLIBClient.saveSidecarLRC(text, nextTo: track.url)
            currentLyricsSource = .lrc
            lastSavedLRCLIBPath = savedURL.lastPathComponent
            lrclibErrorMessage = nil
        } catch {
            lrclibErrorMessage = error.localizedDescription
        }
    }

    var loadedLyricsTextForInjection: String? {
        if let raw = activeLRCLIBRecord?.preferredLyricsText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return raw
        }
        guard !currentLyrics.isEmpty else { return nil }
        if currentLyrics.first?.isSynced == true {
            return currentLyrics.map { line in
                let mins = Int(line.startTime) / 60
                let secs = line.startTime - Double(mins * 60)
                return String(format: "[%02d:%05.2f]%@", mins, secs, line.text)
            }.joined(separator: "\n")
        }
        return currentLyrics.map(\.text).joined(separator: "\n")
    }

    func injectActiveLRCLIBIntoContainer() {
        guard let track = currentTrack,
              let text = loadedLyricsTextForInjection else {
            return
        }
        Task {
            do {
                try await AudioMetadataEditor.injectLyrics(text, into: track.url)
                guard currentTrack?.filePath == track.filePath else { return }
                currentLyricsSource = .embedded
                lastSavedLRCLIBPath = "Injected"
                lrclibErrorMessage = nil
            } catch {
                guard currentTrack?.filePath == track.filePath else { return }
                lrclibErrorMessage = error.localizedDescription
            }
        }
    }

    func reloadLyricsForCurrentTrack() {
        guard let track = currentTrack else { return }
        loadLyrics(for: track)
    }

    private static func placeholderWaveform(seed: String, count: Int) -> [Float] {
        var hash = UInt64(5381)
        for byte in seed.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return (0..<count).map { idx in
            let x = Double(idx) / Double(max(1, count - 1))
            let envelope = sin(x * .pi) * 0.45 + 0.35
            hash = hash &* 6364136223846793005 &+ 1442695040888963407
            let jitter = Double((hash >> 32) & 0xFF) / 255.0 * 0.45
            return Float(min(0.95, max(0.14, envelope * 0.7 + jitter)))
        }
    }

    // MARK: - Bindings

    private func bindAudioEngine() {
        audioPlayer.onProgress = { [weak self] seconds in
            guard let self else { return }
            if self.audioPlayer.activeTrackFilePath == self.currentTrack?.filePath,
               self.audioPlayer.duration > 0,
               abs(self.duration - self.audioPlayer.duration) > 0.05 {
                self.duration = self.audioPlayer.duration
            }
            if !self.isScrubbing {
                self.currentTime = seconds
            }
            let now = Date.timeIntervalSinceReferenceDate
            if now - self.lastMPUpdateTimestamp >= 1.0 {
                self.lastMPUpdateTimestamp = now
                self.nowPlayingService.updateElapsedTimeOnly(seconds, isPlaying: self.isPlaying)
            }
        }

        audioPlayer.onTrackFinishedNaturally = { [weak self] transitioned in
            self?.handleTrackFinished(alreadyTransitionedToNext: transitioned)
        }

        audioPlayer.onReplayGainBreakdownChanged = { [weak self] breakdown in
            self?.currentReplayGainBreakdown = breakdown
        }

        audioPlayer.onISO226ReadoutChanged = { [weak self] readout in
            self?.currentISO226Readout = readout
        }

        audioPlayer.onHardwareRateSettled = { [weak self] deviceID, _ in
            guard let self else { return }
            let trackSR = Double(self.currentTrack?.sampleRateHz ?? 0)
            self.bitPerfectManager.refreshReadoutOnly(deviceID: deviceID, trackSampleRate: trackSR)
        }

        audioPlayer.onError = { [weak self] message in
            self?.lastErrorMessage = message
            self?.isPlaying = false
        }
    }

    private func bindRemoteCommands() {
        nowPlayingService.onPlay = { [weak self] in
            self?.playCurrent()
        }
        nowPlayingService.onPause = { [weak self] in
            self?.pause()
        }
        nowPlayingService.onTogglePlayPause = { [weak self] in
            self?.togglePlayPause()
        }
        nowPlayingService.onNext = { [weak self] in
            self?.skipToNext()
        }
        nowPlayingService.onPrevious = { [weak self] in
            self?.skipToPrevious()
        }
        nowPlayingService.onSeek = { [weak self] targetTime in
            self?.seek(to: targetTime)
        }
    }

    private func startTelemetryTimer() {
        telemetryTimer?.invalidate()
        // ~18 Hz throttled lock-free read of post-DSP correlation telemetry
        let timer = Timer(timeInterval: 1.0 / 18.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.isPlaying else {
                    if self.hasStereoSignal ||
                        self.liveLimiterGainReductionDB < -0.01 ||
                        abs(self.liveStereoSideMidDB) > 0.001 ||
                        abs(self.liveStereoCorrelation) > 0.001 {
                        self.clearLiveTelemetry()
                    }
                    return
                }
                let telemetry = self.audioPlayer.readStereoTelemetry()
                self.hasStereoSignal = telemetry.activeSignal
                if telemetry.activeSignal {
                    self.liveStereoCorrelation = Double(telemetry.correlation)
                    self.liveStereoSideMidDB = Double(self.audioPlayer.readLiveSideMidDB())
                } else {
                    self.liveStereoCorrelation = 0.0
                    self.liveStereoSideMidDB = 0.0
                }
                self.liveLimiterGainReductionDB = Double(self.audioPlayer.readLimiterGainReductionDB())
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        telemetryTimer = timer
    }

    private func stopTelemetryTimer() {
        telemetryTimer?.invalidate()
        telemetryTimer = nil
    }
}
