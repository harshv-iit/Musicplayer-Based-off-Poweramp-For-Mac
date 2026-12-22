//
//  AudioEnginePlayer.swift
//  PowerampMac
//

import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

@MainActor
final class AudioEnginePlayer {
    var onProgress: ((Double) -> Void)?
    var onTrackFinishedNaturally: ((_ alreadyTransitionedToNext: Bool) -> Void)?
    var onReplayGainBreakdownChanged: ((ReplayGainBreakdown) -> Void)?
    var onISO226ReadoutChanged: ((ISO226Readout) -> Void)?
    var onHardwareRateSettled: ((_ deviceID: AudioDeviceID, _ hardwareRate: Double) -> Void)?
    var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private var stereoWidthEffect: AVAudioUnit?
    private var stereoWidthAudioUnit: StereoWidthAudioUnit?
    private var connectedFormat: AVAudioFormat?
    private var connectedIncludesEffect = false

    let sampleRateManager = SampleRateManager()
    private let systemVolumeObserver = SystemVolumeObserver(autoStart: true)
    private let iso226PreviewState = ISO226DSPState()

    private var currentFile: AVAudioFile?
    private var currentTrack: TrackItem?
    private var currentStartFrame: AVAudioFramePosition = 0
    private var currentScheduledFrames: AVAudioFrameCount = 0
    private var basePlayerSampleTime: AVAudioFramePosition = 0
    private var hasCapturedBaseSampleTime = false

    private var queuedNextTrack: TrackItem?
    private var queuedNextFile: AVAudioFile?
    private var queuedNextReplayGainMetadata: ReplayGainMetadata?
    private var queuedNextPreampGain: Float = 1.0
    private var isNextScheduledOnActive = false
    private var isNextPreloadedForFormatSwitch = false
    private var isNextPreloadedForCut = false
    private var isNextPreloadedForFadeOrCrossfade = false
    private var autoTransitionTriggeredForCurrentTrack = false
    private var outgoingCrossfadeReplayGainMetadata: ReplayGainMetadata?

    private var playbackGeneration: UInt64 = 0
    private var transitionGeneration: UInt64 = 0
    private var transitionTask: Task<Void, Never>?
    private var isPausingWithFade = false
    private var progressTimer: Timer?
    private var configChangeObserver: NSObjectProtocol?
    private var isReconfiguringGraph = false

    private var currentStereoWidth: Double = 0.0
    private var currentStereoWidthBypassed: Bool = false
    private var currentBalance: Float = 0.0
    private var currentMonoEnabled: Bool = false
    private var currentReverbParameters: ReverbParameters = .dailyDepth
    private var currentReverbEnabled: Bool = false
    private var currentPEQParameters: PEQParameters = .flat
    private var currentEQPhaseMode: EQPhaseMode = .minimumPhase

    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    var activeTrackFilePath: String? { currentTrack?.filePath }
    private(set) var currentTrackReplayGainMetadata: ReplayGainMetadata?
    private(set) var currentReplayGainBreakdown: ReplayGainBreakdown = .off
    private(set) var currentISO226Readout: ISO226Readout = .defaultOff
    private(set) var currentAppliedPreampGain: Float = 1.0
    private(set) var lastTransitionUsedFormatFallback = false
    private(set) var lastTransitionWasCrossfade = false
    private(set) var boundOutputDeviceID: AudioDeviceID = kAudioObjectUnknown

    var fadeCrossfadeSettings: FadeCrossfadeSettings = .default {
        didSet {
            let clean = fadeCrossfadeSettings.sanitized()
            if clean != fadeCrossfadeSettings {
                fadeCrossfadeSettings = clean
                return
            }
        }
    }

    var isCrossfadeOverlapActive: Bool {
        stereoWidthAudioUnit?.isCrossfadeActive ?? false
    }

    var currentFadeGain: Float {
        stereoWidthAudioUnit?.currentFadeGain ?? 1.0
    }

    var iso226Settings: ISO226LoudnessSettings = .default {
        didSet {
            let clean = iso226Settings.sanitized()
            if clean != iso226Settings {
                iso226Settings = clean
                return
            }
            guard clean != oldValue else { return }
            syncISO226(force: true)
        }
    }

    var replayGainSettings: ReplayGainSettings = .default {
        didSet {
            let clean = replayGainSettings.sanitized()
            if clean != replayGainSettings {
                replayGainSettings = clean
                return
            }
            guard clean != oldValue else { return }
            reapplyReplayGainForCurrentTrack()
        }
    }

    var bitPerfectModeEnabled: Bool = false {
        didSet {
            guard bitPerfectModeEnabled != oldValue else { return }
            applyBitPerfectChainChange()
        }
    }

    var volume: Float = 1.0 {
        didSet {
            let clamped = max(0, min(1, volume))
            if clamped != volume {
                volume = clamped
                return
            }
            stereoWidthAudioUnit?.updateMasterVolume(bitPerfectModeEnabled ? 1.0 : clamped)
            syncISO226(force: false)
        }
    }

    var isDirectOutputChainActive: Bool {
        !engine.attachedNodes.contains { $0 is AVAudioMixerNode }
    }

    init() {
        StereoWidthAudioUnit.ensureRegistered()
        engine.attach(playerNode)

        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleEngineConfigurationChange()
            }
        }

        sampleRateManager.onOutputDeviceChanged = { [weak self] deviceID, nominalRate in
            guard let self else { return }
            self.handleHardwareTopologyChange()
            self.onHardwareRateSettled?(deviceID, nominalRate)
        }

        sampleRateManager.onSampleRateChanged = { [weak self] nominalRate in
            guard let self else { return }
            self.onHardwareRateSettled?(self.sampleRateManager.currentDeviceID, nominalRate)
        }

        systemVolumeObserver.onVolumeChanged = { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncISO226(force: false)
            }
        }

        Task { @MainActor [weak self] in
            await self?.installStereoWidthUnit()
        }
    }

    deinit {
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Reuses the single SystemVolumeObserver default-output listener for device profile binding.
    func bindOutputDeviceChanged(_ handler: @escaping @Sendable (_ deviceID: AudioObjectID, _ deviceName: String) -> Void) {
        systemVolumeObserver.onOutputDeviceChanged = handler
        let activeID = systemVolumeObserver.currentObservedDeviceID
        if activeID != kAudioObjectUnknown {
            handler(activeID, systemVolumeObserver.currentReading.deviceName)
        }
    }

    // MARK: - Per-Instance DSP & Telemetry

    func updateStereoWidth(_ value: Double, bypassed: Bool) {
        currentStereoWidth = StereoWidthGainLaw.clamped(value)
        currentStereoWidthBypassed = bypassed
        stereoWidthAudioUnit?.updateStereoWidth(
            sliderValue: currentStereoWidth,
            bypassed: currentStereoWidthBypassed
        )
    }

    func updateBalance(_ balance: Float) {
        let clamped = balance.isFinite ? max(-1.0, min(1.0, balance)) : 0.0
        currentBalance = clamped
        stereoWidthAudioUnit?.updateBalance(clamped)
    }

    func updateMonoEnabled(_ enabled: Bool) {
        currentMonoEnabled = enabled
        stereoWidthAudioUnit?.updateMonoEnabled(enabled)
    }

    func readStereoTelemetry() -> (correlation: Float, activeSignal: Bool) {
        stereoWidthAudioUnit?.readTelemetry() ?? (0.0, false)
    }

    func readLiveSideMidDB() -> Float {
        stereoWidthAudioUnit?.readLiveSideMidDB() ?? 0.0
    }

    func readLimiterGainReductionDB() -> Float {
        stereoWidthAudioUnit?.readLimiterGainReductionDB() ?? 0.0
    }

    func updateReverb(parameters: ReverbParameters, enabled: Bool) {
        currentReverbParameters = parameters.sanitized()
        currentReverbEnabled = enabled
        stereoWidthAudioUnit?.updateReverb(
            parameters: currentReverbParameters,
            enabled: currentReverbEnabled
        )
    }

    func flushReverbTank() {
        stereoWidthAudioUnit?.flushReverbTank()
    }

    func updatePEQ(parameters: PEQParameters) {
        currentPEQParameters = parameters.sanitized()
        stereoWidthAudioUnit?.updatePEQ(parameters: currentPEQParameters)
        if currentEQPhaseMode == .linearPhase {
            let active = currentPEQParameters.eqEnabled || currentPEQParameters.toneEnabled
            stereoWidthAudioUnit?.updateLinearPhaseEQ(parameters: currentPEQParameters, enabled: active)
        }
        syncISO226(force: false)
    }

    func updateEQPhaseMode(_ mode: EQPhaseMode) {
        currentEQPhaseMode = mode
        if mode == .linearPhase {
            let active = currentPEQParameters.eqEnabled || currentPEQParameters.toneEnabled
            stereoWidthAudioUnit?.updateLinearPhaseEQ(parameters: currentPEQParameters, enabled: active)
        }
        stereoWidthAudioUnit?.updateEQPhaseMode(mode)
    }

    // MARK: - Playback Controls

    func loadAndPlay(track: TrackItem, nextTrack: TrackItem?, startPaused: Bool = false) {
        cancelActiveTransition(cancelCrossfade: true)
        stopInternal(resetTrack: false)
        playbackGeneration &+= 1
        let gen = playbackGeneration
        stereoWidthAudioUnit?.snapFadeGain(to: 1.0)
        outgoingCrossfadeReplayGainMetadata = nil
        lastTransitionUsedFormatFallback = false
        lastTransitionWasCrossfade = false

        do {
            let file = try AVAudioFile(forReading: track.url)
            let trackFormat = file.processingFormat
            let rgMetadata = ReplayGainReader.readMetadata(from: track.url)
            let rgBreakdown = ReplayGainReader.resolveBreakdown(metadata: rgMetadata, settings: replayGainSettings)
            let preampGain = rgBreakdown.linearGain

            currentFile = file
            currentTrack = track
            currentTrackReplayGainMetadata = rgMetadata
            currentReplayGainBreakdown = rgBreakdown
            currentAppliedPreampGain = preampGain
            onReplayGainBreakdownChanged?(rgBreakdown)
            queuedNextTrack = nextTrack
            queuedNextFile = nil
            queuedNextReplayGainMetadata = nil
            queuedNextPreampGain = 1.0
            isNextScheduledOnActive = false
            isNextPreloadedForFormatSwitch = false
            isNextPreloadedForCut = false
            isNextPreloadedForFadeOrCrossfade = false
            autoTransitionTriggeredForCurrentTrack = false

            let totalFrames = max(0, file.length)
            duration = AudioDurationResolver.resolveDuration(for: track.url, audioFile: file, fallback: track.duration)
            currentTime = 0

            // Request dynamic hardware sample-rate sync (asynchronous completion handled cleanly by listener).
            _ = sampleRateManager.requestSampleRate(trackFormat.sampleRate)

            reconnectDirectChain(format: trackFormat)
            pushAllDSPParameters()
            try ensureEngineRunning()

            currentStartFrame = 0
            currentScheduledFrames = AVAudioFrameCount(max(0, totalFrames))
            hasCapturedBaseSampleTime = false
            basePlayerSampleTime = 0

            scheduleSegment(
                on: playerNode,
                file: file,
                startFrame: 0,
                frameCount: currentScheduledFrames,
                at: nil,
                generation: gen
            )

            if !startPaused {
                playerNode.play()
                isPlaying = true
                startTimer()
            } else {
                isPlaying = false
            }
            onProgress?(0)
        } catch {
            isPlaying = false
            onError?("Could not play \"\(track.title)\": \(error.localizedDescription)")
        }
    }

    /// Transitions to `track` honoring `fadeCrossfadeSettings` (manual cut / fade / overlapping crossfade,
    /// with graceful Fade-Out → Native Rate Switch → Fade-In fallback when sample rates or channel counts mismatch).
    func transitionToTrack(
        track: TrackItem,
        nextTrack: TrackItem?,
        startPaused: Bool = false,
        isManual: Bool = true
    ) {
        let shouldAttemptTransition = !bitPerfectModeEnabled && isPlaying && !startPaused && currentFile != nil && stereoWidthAudioUnit != nil
        guard shouldAttemptTransition, let current = currentFile else {
            loadAndPlay(track: track, nextTrack: nextTrack, startPaused: startPaused)
            return
        }

        if isManual {
            switch fadeCrossfadeSettings.manualChangeMode {
            case .noFade:
                loadAndPlay(track: track, nextTrack: nextTrack, startPaused: false)
            case .fade:
                lastTransitionUsedFormatFallback = false
                lastTransitionWasCrossfade = false
                performFadeOutSwitch(
                    to: track,
                    nextTrack: nextTrack,
                    preloadedFile: nil,
                    fadeMs: fadeCrossfadeSettings.manualDurationMs,
                    notifyNaturalAdvance: false
                )
            case .crossfade:
                guard let nextFile = try? AVAudioFile(forReading: track.url) else {
                    loadAndPlay(track: track, nextTrack: nextTrack, startPaused: false)
                    return
                }
                let nextDuration = AudioDurationResolver.resolveDuration(for: track.url, audioFile: nextFile, fallback: track.duration)
                let guardedMs = fadeCrossfadeSettings.effectiveCrossfadeDurationMs(
                    requestedMs: fadeCrossfadeSettings.manualDurationMs,
                    outgoingDurationSeconds: duration,
                    incomingDurationSeconds: nextDuration
                )
                let remainingMs = max(0.0, (duration - currentTime) * 1000.0)
                let overlapMs = min(guardedMs, remainingMs)
                let canOverlap = formatsMatch(current.processingFormat, nextFile.processingFormat)
                    && current.processingFormat.channelCount <= 2
                    && overlapMs >= FadeCrossfadeSettings.minEffectiveTransitionMs

                if canOverlap {
                    lastTransitionUsedFormatFallback = false
                    lastTransitionWasCrossfade = true
                    performOverlappingCrossfade(
                        to: track,
                        nextFile: nextFile,
                        nextTrack: nextTrack,
                        overlapMs: overlapMs,
                        notifyNaturalAdvance: false
                    )
                } else {
                    let formatMismatch = !formatsMatch(current.processingFormat, nextFile.processingFormat)
                    lastTransitionUsedFormatFallback = formatMismatch
                    lastTransitionWasCrossfade = false
                    let fallbackMs = max(
                        FadeCrossfadeSettings.minEffectiveTransitionMs,
                        min(fadeCrossfadeSettings.manualDurationMs, max(100.0, guardedMs > 0 ? guardedMs : fadeCrossfadeSettings.manualDurationMs))
                    )
                    performFadeOutSwitch(
                        to: track,
                        nextTrack: nextTrack,
                        preloadedFile: nextFile,
                        fadeMs: fallbackMs,
                        notifyNaturalAdvance: false
                    )
                }
            }
        } else {
            loadAndPlay(track: track, nextTrack: nextTrack, startPaused: startPaused)
        }
    }

    func updateNextTrack(_ nextTrack: TrackItem?) {
        // If we haven't scheduled the next file onto the audio render thread yet, simply swap the reference.
        if !isNextScheduledOnActive {
            queuedNextTrack = nextTrack
            queuedNextFile = nil
            queuedNextReplayGainMetadata = nil
            queuedNextPreampGain = 1.0
            isNextPreloadedForFormatSwitch = false
            isNextPreloadedForCut = false
            isNextPreloadedForFadeOrCrossfade = false
            return
        }

        // If the next track already matches, nothing to change.
        if queuedNextTrack?.filePath == nextTrack?.filePath {
            return
        }

        // Next was already queued onto active player inside the last 2.5s; re-anchor at currentTime without seek fade.
        queuedNextTrack = nextTrack
        queuedNextFile = nil
        queuedNextReplayGainMetadata = nil
        queuedNextPreampGain = 1.0
        isNextPreloadedForFormatSwitch = false
        isNextPreloadedForCut = false
        isNextPreloadedForFadeOrCrossfade = false
        let resumeTime = currentTime
        seekImmediate(to: resumeTime, fadeInSeconds: 0)
    }

    func play() {
        guard let file = currentFile else { return }
        if isPausingWithFade {
            // Smoothly reverse an in-progress pause fade from its exact current gain.
            transitionGeneration &+= 1
            transitionTask?.cancel()
            transitionTask = nil
            isPausingWithFade = false
            isPlaying = true
            let fadeSec = fadeCrossfadeSettings.playPauseStopFadeEnabled
                ? fadeCrossfadeSettings.playPauseStopFadeMs / 1000.0
                : 0.0
            if fadeSec > 0, let unit = stereoWidthAudioUnit {
                unit.scheduleFade(to: 1.0, durationSeconds: fadeSec, from: nil)
            } else {
                stereoWidthAudioUnit?.snapFadeGain(to: 1.0)
            }
            startTimer()
            return
        }

        cancelActiveTransition(cancelCrossfade: false)
        do {
            if connectedFormat == nil || !formatsMatch(connectedFormat!, file.processingFormat) {
                reconnectDirectChain(format: file.processingFormat)
            }
            pushAllDSPParameters()
            try ensureEngineRunning()
            if !bitPerfectModeEnabled,
               fadeCrossfadeSettings.playPauseStopFadeEnabled,
               let unit = stereoWidthAudioUnit {
                unit.snapFadeGain(to: 0.0)
                playerNode.play()
                unit.scheduleFade(
                    to: 1.0,
                    durationSeconds: fadeCrossfadeSettings.playPauseStopFadeMs / 1000.0,
                    from: 0.0
                )
            } else {
                stereoWidthAudioUnit?.snapFadeGain(to: 1.0)
                playerNode.play()
            }
            isPlaying = true
            startTimer()
        } catch {
            onError?("Audio engine failed to start: \(error.localizedDescription)")
        }
    }

    func pause() {
        if isPlaying,
           !bitPerfectModeEnabled,
           fadeCrossfadeSettings.playPauseStopFadeEnabled,
           let unit = stereoWidthAudioUnit {
            transitionGeneration &+= 1
            let gen = transitionGeneration
            transitionTask?.cancel()
            isPausingWithFade = true
            isPlaying = false
            stopTimer()
            let fadeSec = fadeCrossfadeSettings.playPauseStopFadeMs / 1000.0
            unit.scheduleFade(to: 0.0, durationSeconds: fadeSec, from: nil)
            transitionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int((fadeSec * 1000.0).rounded())))
                guard !Task.isCancelled, let self, gen == self.transitionGeneration else { return }
                self.playerNode.pause()
                self.isPausingWithFade = false
                self.transitionTask = nil
                self.updateCurrentTimeFromRenderClock()
                self.onProgress?(self.currentTime)
            }
            return
        }

        cancelActiveTransition(cancelCrossfade: false)
        playerNode.pause()
        isPlaying = false
        stopTimer()
        updateCurrentTimeFromRenderClock()
        onProgress?(currentTime)
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func stop() {
        cancelActiveTransition(cancelCrossfade: true)
        stopInternal(resetTrack: true)
    }

    /// Stops playback with the configured Play/Pause/Stop fade, flushing the reverb tank only after the fade finishes.
    func stopWithFade() {
        guard isPlaying,
              !bitPerfectModeEnabled,
              fadeCrossfadeSettings.playPauseStopFadeEnabled,
              let unit = stereoWidthAudioUnit else {
            stop()
            return
        }
        transitionGeneration &+= 1
        let gen = transitionGeneration
        transitionTask?.cancel()
        isPausingWithFade = false
        isPlaying = false
        stopTimer()
        let fadeSec = fadeCrossfadeSettings.playPauseStopFadeMs / 1000.0
        unit.scheduleFade(to: 0.0, durationSeconds: fadeSec, from: nil)
        transitionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((fadeSec * 1000.0).rounded())))
            guard !Task.isCancelled, let self, gen == self.transitionGeneration else { return }
            self.transitionTask = nil
            self.stopInternal(resetTrack: true)
            self.stereoWidthAudioUnit?.snapFadeGain(to: 1.0)
        }
    }

    func seek(to targetSeconds: Double) {
        guard currentFile != nil else { return }
        let clampedSeconds = max(0, min(targetSeconds, duration))

        if isPlaying,
           !bitPerfectModeEnabled,
           fadeCrossfadeSettings.seekFadeEnabled,
           let unit = stereoWidthAudioUnit {
            transitionGeneration &+= 1
            let gen = transitionGeneration
            transitionTask?.cancel()
            isPausingWithFade = false
            unit.cancelCrossfade()
            outgoingCrossfadeReplayGainMetadata = nil

            let fadeSec = fadeCrossfadeSettings.seekFadeMs / 1000.0
            currentTime = clampedSeconds
            onProgress?(clampedSeconds)
            unit.scheduleFade(to: 0.0, durationSeconds: fadeSec, from: nil)
            transitionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int((fadeSec * 1000.0).rounded())))
                guard !Task.isCancelled, let self, gen == self.transitionGeneration else { return }
                self.transitionTask = nil
                self.seekImmediate(to: clampedSeconds, fadeInSeconds: fadeSec)
            }
            return
        }

        cancelActiveTransition(cancelCrossfade: true)
        seekImmediate(to: clampedSeconds, fadeInSeconds: 0)
    }

    private func seekImmediate(to targetSeconds: Double, fadeInSeconds: Double) {
        guard let file = currentFile, let track = currentTrack else { return }
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return }

        let totalFrames = file.length
        let clampedSeconds = max(0, min(targetSeconds, duration))
        let fileDuration = totalFrames > 0 ? Double(totalFrames) / sampleRate : duration
        let mappedFrame: AVAudioFramePosition
        if fileDuration > 0 && duration > 0 && abs(duration - fileDuration) > 0.02 {
            mappedFrame = AVAudioFramePosition((clampedSeconds / duration) * Double(totalFrames))
        } else {
            mappedFrame = AVAudioFramePosition(clampedSeconds * sampleRate)
        }
        let targetFrame = min(totalFrames, max(0, mappedFrame))
        let remainingFrames = AVAudioFrameCount(max(0, totalFrames - targetFrame))

        let wasPlaying = isPlaying
        playbackGeneration &+= 1
        let gen = playbackGeneration

        playerNode.stop()
        flushReverbTank()
        isNextScheduledOnActive = false
        isNextPreloadedForFormatSwitch = false
        isNextPreloadedForCut = false
        isNextPreloadedForFadeOrCrossfade = false
        autoTransitionTriggeredForCurrentTrack = false
        queuedNextFile = nil
        queuedNextReplayGainMetadata = nil
        queuedNextPreampGain = 1.0

        currentStartFrame = targetFrame
        currentScheduledFrames = remainingFrames
        hasCapturedBaseSampleTime = false
        basePlayerSampleTime = 0
        currentTime = clampedSeconds

        guard remainingFrames > 0 else {
            isPlaying = false
            stereoWidthAudioUnit?.snapFadeGain(to: 1.0)
            currentTime = duration
            onProgress?(duration)
            onTrackFinishedNaturally?(false)
            return
        }

        do {
            if connectedFormat == nil || !formatsMatch(connectedFormat!, file.processingFormat) {
                reconnectDirectChain(format: file.processingFormat)
            }
            pushAllDSPParameters()
            try ensureEngineRunning()
            scheduleSegment(
                on: playerNode,
                file: file,
                startFrame: targetFrame,
                frameCount: remainingFrames,
                at: nil,
                generation: gen
            )
            if wasPlaying {
                if fadeInSeconds > 0, let unit = stereoWidthAudioUnit {
                    unit.snapFadeGain(to: 0.0)
                    playerNode.play()
                    unit.scheduleFade(to: 1.0, durationSeconds: fadeInSeconds, from: 0.0)
                } else {
                    stereoWidthAudioUnit?.snapFadeGain(to: 1.0)
                    playerNode.play()
                }
                isPlaying = true
                startTimer()
            } else {
                stereoWidthAudioUnit?.snapFadeGain(to: 1.0)
                isPlaying = false
            }
            onProgress?(clampedSeconds)
        } catch {
            isPlaying = false
            onError?("Seek failed for \"\(track.title)\": \(error.localizedDescription)")
        }
    }

    // MARK: - Gapless Lookahead & Completion

    private func scheduleSegment(
        on player: AVAudioPlayerNode,
        file: AVAudioFile,
        startFrame: AVAudioFramePosition,
        frameCount: AVAudioFrameCount,
        at when: AVAudioTime?,
        generation: UInt64
    ) {
        player.scheduleSegment(
            file,
            startingFrame: startFrame,
            frameCount: frameCount,
            at: when,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSegmentCompleted(generation: generation)
            }
        }
    }

    private func cancelActiveTransition(cancelCrossfade: Bool) {
        transitionGeneration &+= 1
        transitionTask?.cancel()
        transitionTask = nil
        isPausingWithFade = false
        if cancelCrossfade {
            stereoWidthAudioUnit?.cancelCrossfade()
            outgoingCrossfadeReplayGainMetadata = nil
        }
    }

    private func currentFramePosition() -> AVAudioFramePosition {
        guard let file = currentFile else { return 0 }
        let sampleRate = file.processingFormat.sampleRate
        let totalFrames = max(0, file.length)
        guard sampleRate > 0 else { return 0 }
        let fileDuration = totalFrames > 0 ? Double(totalFrames) / sampleRate : duration
        let mapped: AVAudioFramePosition
        if fileDuration > 0 && duration > 0 && abs(duration - fileDuration) > 0.02 {
            mapped = AVAudioFramePosition((currentTime / duration) * Double(totalFrames))
        } else {
            mapped = AVAudioFramePosition(currentTime * sampleRate)
        }
        return min(totalFrames, max(0, mapped))
    }

    private func performFadeOutSwitch(
        to track: TrackItem,
        nextTrack: TrackItem?,
        preloadedFile: AVAudioFile?,
        fadeMs: Double,
        notifyNaturalAdvance: Bool
    ) {
        transitionGeneration &+= 1
        let gen = transitionGeneration
        transitionTask?.cancel()
        isPausingWithFade = false
        stereoWidthAudioUnit?.cancelCrossfade()
        outgoingCrossfadeReplayGainMetadata = nil

        let clampedMs = max(0.0, fadeMs)
        let fadeSec = clampedMs / 1000.0
        guard fadeSec >= 0.005, let unit = stereoWidthAudioUnit else {
            executeFadeInTrackSwitch(
                to: track,
                nextTrack: nextTrack,
                preloadedFile: preloadedFile,
                fadeInSeconds: 0,
                notifyNaturalAdvance: notifyNaturalAdvance
            )
            return
        }

        unit.scheduleFade(to: 0.0, durationSeconds: fadeSec, from: nil)
        transitionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(clampedMs.rounded())))
            guard !Task.isCancelled, let self, gen == self.transitionGeneration else { return }
            self.transitionTask = nil
            self.executeFadeInTrackSwitch(
                to: track,
                nextTrack: nextTrack,
                preloadedFile: preloadedFile,
                fadeInSeconds: fadeSec,
                notifyNaturalAdvance: notifyNaturalAdvance
            )
        }
    }

    private func executeFadeInTrackSwitch(
        to track: TrackItem,
        nextTrack: TrackItem?,
        preloadedFile: AVAudioFile?,
        fadeInSeconds: Double,
        notifyNaturalAdvance: Bool
    ) {
        playbackGeneration &+= 1
        let gen = playbackGeneration

        playerNode.stop()
        flushReverbTank()
        isNextScheduledOnActive = false
        isNextPreloadedForFormatSwitch = false
        isNextPreloadedForCut = false
        isNextPreloadedForFadeOrCrossfade = false
        autoTransitionTriggeredForCurrentTrack = false

        do {
            let file = try preloadedFile ?? AVAudioFile(forReading: track.url)
            let trackFormat = file.processingFormat
            let rgMetadata = ReplayGainReader.readMetadata(from: track.url)
            let rgBreakdown = ReplayGainReader.resolveBreakdown(metadata: rgMetadata, settings: replayGainSettings)

            currentFile = file
            currentTrack = track
            currentTrackReplayGainMetadata = rgMetadata
            currentReplayGainBreakdown = rgBreakdown
            currentAppliedPreampGain = rgBreakdown.linearGain
            onReplayGainBreakdownChanged?(rgBreakdown)
            queuedNextTrack = nextTrack
            queuedNextFile = nil
            queuedNextReplayGainMetadata = nil
            queuedNextPreampGain = 1.0

            let totalFrames = max(0, file.length)
            duration = AudioDurationResolver.resolveDuration(for: track.url, audioFile: file, fallback: track.duration)
            currentTime = 0
            currentStartFrame = 0
            currentScheduledFrames = AVAudioFrameCount(max(0, totalFrames))
            hasCapturedBaseSampleTime = false
            basePlayerSampleTime = 0

            _ = sampleRateManager.requestSampleRate(trackFormat.sampleRate)
            reconnectDirectChain(format: trackFormat)
            pushAllDSPParameters()
            try ensureEngineRunning()

            scheduleSegment(
                on: playerNode,
                file: file,
                startFrame: 0,
                frameCount: currentScheduledFrames,
                at: nil,
                generation: gen
            )

            if fadeInSeconds > 0, let unit = stereoWidthAudioUnit {
                unit.snapFadeGain(to: 0.0)
                playerNode.play()
                unit.scheduleFade(to: 1.0, durationSeconds: fadeInSeconds, from: 0.0)
            } else {
                stereoWidthAudioUnit?.snapFadeGain(to: 1.0)
                playerNode.play()
            }
            isPlaying = true
            startTimer()
            onProgress?(0)
            if notifyNaturalAdvance {
                onTrackFinishedNaturally?(true)
            }
        } catch {
            isPlaying = false
            stopTimer()
            stereoWidthAudioUnit?.snapFadeGain(to: 1.0)
            onError?("Could not transition to \"\(track.title)\": \(error.localizedDescription)")
        }
    }

    private func performOverlappingCrossfade(
        to track: TrackItem,
        nextFile: AVAudioFile,
        nextTrack: TrackItem?,
        overlapMs: Double,
        notifyNaturalAdvance: Bool
    ) {
        guard let current = currentFile, let unit = stereoWidthAudioUnit else {
            loadAndPlay(track: track, nextTrack: nextTrack, startPaused: false)
            return
        }

        let startFrame = currentFramePosition()
        let sampleRate = current.processingFormat.sampleRate
        let requestedFrames = max(1, Int((overlapMs / 1000.0) * sampleRate))
        let outgoingRG = currentTrackReplayGainMetadata
        let outgoingPreamp = currentAppliedPreampGain

        let loadedFrames = unit.armCrossfade(
            from: current,
            startFrame: startFrame,
            maxFrameCount: requestedFrames,
            outgoingPreampGain: outgoingPreamp,
            curve: fadeCrossfadeSettings.crossfadeCurve
        )
        guard loadedFrames > 0 else {
            performFadeOutSwitch(
                to: track,
                nextTrack: nextTrack,
                preloadedFile: nextFile,
                fadeMs: max(FadeCrossfadeSettings.minEffectiveTransitionMs, overlapMs * 0.5),
                notifyNaturalAdvance: notifyNaturalAdvance
            )
            return
        }

        // Cancel pending fade-out tasks without cancelling the freshly armed overlap buffer.
        transitionGeneration &+= 1
        transitionTask?.cancel()
        transitionTask = nil
        isPausingWithFade = false

        playbackGeneration &+= 1
        let gen = playbackGeneration

        // Do NOT flush reverb tank during seamless overlapping crossfade.
        playerNode.stop()

        outgoingCrossfadeReplayGainMetadata = outgoingRG
        currentFile = nextFile
        currentTrack = track
        let nextRG = ReplayGainReader.readMetadata(from: track.url)
        currentTrackReplayGainMetadata = nextRG
        let nextBreakdown = ReplayGainReader.resolveBreakdown(metadata: nextRG, settings: replayGainSettings)
        currentReplayGainBreakdown = nextBreakdown
        currentAppliedPreampGain = nextBreakdown.linearGain
        onReplayGainBreakdownChanged?(nextBreakdown)

        queuedNextTrack = nextTrack
        queuedNextFile = nil
        queuedNextReplayGainMetadata = nil
        queuedNextPreampGain = 1.0
        isNextScheduledOnActive = false
        isNextPreloadedForFormatSwitch = false
        isNextPreloadedForCut = false
        isNextPreloadedForFadeOrCrossfade = false
        autoTransitionTriggeredForCurrentTrack = false

        let totalFrames = max(0, nextFile.length)
        duration = AudioDurationResolver.resolveDuration(for: track.url, audioFile: nextFile, fallback: track.duration)
        currentStartFrame = 0
        currentScheduledFrames = AVAudioFrameCount(max(0, totalFrames))
        hasCapturedBaseSampleTime = false
        basePlayerSampleTime = 0
        currentTime = 0

        unit.updatePreampGain(nextBreakdown.linearGain)
        unit.snapFadeGain(to: 1.0)
        pushAllDSPParameters()

        do {
            try ensureEngineRunning()
            scheduleSegment(
                on: playerNode,
                file: nextFile,
                startFrame: 0,
                frameCount: currentScheduledFrames,
                at: nil,
                generation: gen
            )
            playerNode.play()
            isPlaying = true
            startTimer()
            onProgress?(0)
            if notifyNaturalAdvance {
                onTrackFinishedNaturally?(true)
            }
        } catch {
            unit.cancelCrossfade()
            outgoingCrossfadeReplayGainMetadata = nil
            isPlaying = false
            stopTimer()
            onError?("Crossfade failed for \"\(track.title)\": \(error.localizedDescription)")
        }
    }

    private func checkAndScheduleGaplessLookahead() {
        guard isPlaying,
              !autoTransitionTriggeredForCurrentTrack,
              let current = currentFile,
              let nextTrack = queuedNextTrack else {
            return
        }

        let remaining = duration - currentTime
        let effectiveMode: AutoAdvanceMode = bitPerfectModeEnabled
            ? .gapless
            : fadeCrossfadeSettings.effectiveAutoAdvanceMode(from: currentTrack, to: nextTrack)

        switch effectiveMode {
        case .gapless:
            guard !isNextScheduledOnActive, !isNextPreloadedForFormatSwitch, remaining <= 2.5 else { return }
            guard let nextFile = try? AVAudioFile(forReading: nextTrack.url) else { return }
            let nextRG = ReplayGainReader.readMetadata(from: nextTrack.url)
            let nextPreamp = ReplayGainReader.resolveLinearGain(metadata: nextRG, settings: replayGainSettings)

            queuedNextFile = nextFile
            queuedNextReplayGainMetadata = nextRG
            queuedNextPreampGain = nextPreamp

            let gen = playbackGeneration
            if formatsMatch(current.processingFormat, nextFile.processingFormat) {
                let nextFrameCount = AVAudioFrameCount(max(0, nextFile.length))
                scheduleSegment(
                    on: playerNode,
                    file: nextFile,
                    startFrame: 0,
                    frameCount: nextFrameCount,
                    at: nil,
                    generation: gen
                )
                isNextScheduledOnActive = true
            } else {
                isNextPreloadedForFormatSwitch = true
            }

        case .noFade:
            guard !isNextPreloadedForCut, !isNextScheduledOnActive, remaining <= 2.5 else { return }
            guard let nextFile = try? AVAudioFile(forReading: nextTrack.url) else { return }
            let nextRG = ReplayGainReader.readMetadata(from: nextTrack.url)
            queuedNextFile = nextFile
            queuedNextReplayGainMetadata = nextRG
            queuedNextPreampGain = ReplayGainReader.resolveLinearGain(metadata: nextRG, settings: replayGainSettings)
            isNextPreloadedForCut = true

        case .fade:
            let requestedMs = fadeCrossfadeSettings.autoFadeMs
            let nextDur = queuedNextFile.map {
                AudioDurationResolver.resolveDuration(for: nextTrack.url, audioFile: $0, fallback: nextTrack.duration)
            } ?? nextTrack.duration
            let clampedMs = fadeCrossfadeSettings.effectiveCrossfadeDurationMs(
                requestedMs: requestedMs,
                outgoingDurationSeconds: duration,
                incomingDurationSeconds: nextDur
            )
            let fadeLeadSeconds = max(0.05, clampedMs / 1000.0)
            let preloadLeadSeconds = max(2.5, fadeLeadSeconds + 1.5)

            if !isNextPreloadedForFadeOrCrossfade && remaining <= preloadLeadSeconds {
                if let nextFile = try? AVAudioFile(forReading: nextTrack.url) {
                    queuedNextFile = nextFile
                    queuedNextReplayGainMetadata = ReplayGainReader.readMetadata(from: nextTrack.url)
                    queuedNextPreampGain = ReplayGainReader.resolveLinearGain(metadata: queuedNextReplayGainMetadata, settings: replayGainSettings)
                    isNextPreloadedForFadeOrCrossfade = true
                }
            }

            if isNextPreloadedForFadeOrCrossfade,
               let nextFile = queuedNextFile,
               remaining <= fadeLeadSeconds,
               clampedMs >= FadeCrossfadeSettings.minEffectiveTransitionMs {
                autoTransitionTriggeredForCurrentTrack = true
                lastTransitionUsedFormatFallback = false
                lastTransitionWasCrossfade = false
                performFadeOutSwitch(
                    to: nextTrack,
                    nextTrack: nil,
                    preloadedFile: nextFile,
                    fadeMs: clampedMs,
                    notifyNaturalAdvance: true
                )
            }

        case .crossfade:
            let requestedMs = fadeCrossfadeSettings.autoCrossfadeMs
            let nextDur = queuedNextFile.map {
                AudioDurationResolver.resolveDuration(for: nextTrack.url, audioFile: $0, fallback: nextTrack.duration)
            } ?? nextTrack.duration
            let clampedMs = fadeCrossfadeSettings.effectiveCrossfadeDurationMs(
                requestedMs: requestedMs,
                outgoingDurationSeconds: duration,
                incomingDurationSeconds: nextDur
            )
            let crossfadeLeadSeconds = clampedMs / 1000.0
            let preloadLeadSeconds = max(2.5, crossfadeLeadSeconds + 1.5)

            if !isNextPreloadedForFadeOrCrossfade && remaining <= preloadLeadSeconds {
                if let nextFile = try? AVAudioFile(forReading: nextTrack.url) {
                    queuedNextFile = nextFile
                    queuedNextReplayGainMetadata = ReplayGainReader.readMetadata(from: nextTrack.url)
                    queuedNextPreampGain = ReplayGainReader.resolveLinearGain(metadata: queuedNextReplayGainMetadata, settings: replayGainSettings)
                    isNextPreloadedForFadeOrCrossfade = true
                }
            }

            if isNextPreloadedForFadeOrCrossfade,
               let nextFile = queuedNextFile,
               remaining <= crossfadeLeadSeconds,
               clampedMs >= FadeCrossfadeSettings.minEffectiveTransitionMs {
                autoTransitionTriggeredForCurrentTrack = true
                let canOverlap = formatsMatch(current.processingFormat, nextFile.processingFormat)
                    && current.processingFormat.channelCount <= 2
                if canOverlap {
                    lastTransitionUsedFormatFallback = false
                    lastTransitionWasCrossfade = true
                    performOverlappingCrossfade(
                        to: nextTrack,
                        nextFile: nextFile,
                        nextTrack: nil,
                        overlapMs: clampedMs,
                        notifyNaturalAdvance: true
                    )
                } else {
                    lastTransitionUsedFormatFallback = !formatsMatch(current.processingFormat, nextFile.processingFormat)
                    lastTransitionWasCrossfade = false
                    performFadeOutSwitch(
                        to: nextTrack,
                        nextTrack: nil,
                        preloadedFile: nextFile,
                        fadeMs: max(FadeCrossfadeSettings.minEffectiveTransitionMs, clampedMs * 0.5),
                        notifyNaturalAdvance: true
                    )
                }
            }
        }
    }

    private func handleSegmentCompleted(generation: UInt64) {
        guard generation == playbackGeneration else { return }
        if autoTransitionTriggeredForCurrentTrack && transitionTask != nil {
            return
        }

        // Snap progress to 1.0 (duration) right on natural completion before advancing or stopping.
        currentTime = duration
        onProgress?(duration)

        if isNextPreloadedForCut,
           let nextTrack = queuedNextTrack,
           let nextFile = queuedNextFile {
            executeFadeInTrackSwitch(
                to: nextTrack,
                nextTrack: nil,
                preloadedFile: nextFile,
                fadeInSeconds: 0,
                notifyNaturalAdvance: true
            )
            return
        }

        if isNextScheduledOnActive,
           let nextTrack = queuedNextTrack,
           let nextFile = queuedNextFile {
            // Active player is already rendering `nextFile` seamlessly!
            let previousScheduled = AVAudioFramePosition(currentScheduledFrames)
            currentFile = nextFile
            currentTrack = nextTrack
            currentTrackReplayGainMetadata = queuedNextReplayGainMetadata
            let nextBreakdown = ReplayGainReader.resolveBreakdown(
                metadata: currentTrackReplayGainMetadata,
                settings: replayGainSettings
            )
            currentReplayGainBreakdown = nextBreakdown
            currentAppliedPreampGain = nextBreakdown.linearGain
            stereoWidthAudioUnit?.updatePreampGain(nextBreakdown.linearGain)
            onReplayGainBreakdownChanged?(nextBreakdown)
            syncISO226(force: false)

            queuedNextTrack = nil
            queuedNextFile = nil
            queuedNextReplayGainMetadata = nil
            queuedNextPreampGain = 1.0
            isNextScheduledOnActive = false
            isNextPreloadedForCut = false
            isNextPreloadedForFadeOrCrossfade = false
            autoTransitionTriggeredForCurrentTrack = false

            let totalFrames = max(0, nextFile.length)
            duration = AudioDurationResolver.resolveDuration(for: nextTrack.url, audioFile: nextFile, fallback: nextTrack.duration)
            currentStartFrame = 0
            currentScheduledFrames = AVAudioFrameCount(max(0, totalFrames))
            if hasCapturedBaseSampleTime {
                basePlayerSampleTime += previousScheduled
            }
            currentTime = 0
            onProgress?(0)
            onTrackFinishedNaturally?(true)
            return
        }

        if isNextPreloadedForFormatSwitch,
           let nextTrack = queuedNextTrack,
           let nextFile = queuedNextFile {
            // Cleanly tear down and reconnect 1:1 matched format chain for the new track format.
            playbackGeneration &+= 1
            let gen = playbackGeneration
            let nextFormat = nextFile.processingFormat

            playerNode.stop()
            flushReverbTank()
            currentFile = nextFile
            currentTrack = nextTrack
            currentTrackReplayGainMetadata = queuedNextReplayGainMetadata
            let nextBreakdown = ReplayGainReader.resolveBreakdown(
                metadata: currentTrackReplayGainMetadata,
                settings: replayGainSettings
            )
            currentReplayGainBreakdown = nextBreakdown
            currentAppliedPreampGain = nextBreakdown.linearGain
            onReplayGainBreakdownChanged?(nextBreakdown)

            queuedNextTrack = nil
            queuedNextFile = nil
            queuedNextReplayGainMetadata = nil
            queuedNextPreampGain = 1.0
            isNextPreloadedForFormatSwitch = false
            isNextPreloadedForCut = false
            isNextPreloadedForFadeOrCrossfade = false
            autoTransitionTriggeredForCurrentTrack = false

            let totalFrames = max(0, nextFile.length)
            duration = AudioDurationResolver.resolveDuration(for: nextTrack.url, audioFile: nextFile, fallback: nextTrack.duration)
            currentStartFrame = 0
            currentScheduledFrames = AVAudioFrameCount(max(0, totalFrames))
            hasCapturedBaseSampleTime = false
            basePlayerSampleTime = 0
            currentTime = 0

            _ = sampleRateManager.requestSampleRate(nextFormat.sampleRate)
            reconnectDirectChain(format: nextFormat)
            pushAllDSPParameters()

            do {
                try ensureEngineRunning()
                scheduleSegment(
                    on: playerNode,
                    file: nextFile,
                    startFrame: 0,
                    frameCount: currentScheduledFrames,
                    at: nil,
                    generation: gen
                )
                playerNode.play()
                isPlaying = true
                onProgress?(0)
                onTrackFinishedNaturally?(true)
            } catch {
                isPlaying = false
                stopTimer()
                onError?("Could not transition to \"\(nextTrack.title)\": \(error.localizedDescription)")
            }
            return
        }

        // End of queue or repeat-one handled by PlayerStore
        isPlaying = false
        stopTimer()
        onTrackFinishedNaturally?(false)
    }

    // MARK: - Clock & Engine Lifecycle

    private func updateCurrentTimeFromRenderClock() {
        guard let file = currentFile,
              let nodeTime = playerNode.lastRenderTime,
              nodeTime.isSampleTimeValid,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime),
              playerTime.sampleRate > 0 else {
            return
        }

        if !hasCapturedBaseSampleTime {
            basePlayerSampleTime = 0
            hasCapturedBaseSampleTime = true
        }

        let playedFrames = max(0, playerTime.sampleTime - basePlayerSampleTime)
        let absoluteFrame = currentStartFrame + playedFrames
        let totalFrames = max(0, file.length)
        if totalFrames > 0 && absoluteFrame >= totalFrames {
            currentTime = duration
            return
        }

        let sampleRate = file.processingFormat.sampleRate
        let rawElapsed = Double(absoluteFrame) / sampleRate
        let fileDuration = totalFrames > 0 && sampleRate > 0 ? Double(totalFrames) / sampleRate : duration
        let scaledElapsed: Double
        if fileDuration > 0 && duration > 0 && abs(duration - fileDuration) > 0.02 {
            scaledElapsed = (Double(absoluteFrame) / Double(totalFrames)) * duration
        } else {
            scaledElapsed = rawElapsed
        }
        currentTime = max(0, min(duration, scaledElapsed))
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 1.0 / 15.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                self.updateCurrentTimeFromRenderClock()
                self.checkAndScheduleGaplessLookahead()
                self.onProgress?(self.currentTime)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        progressTimer = timer
    }

    private func stopTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func stopInternal(resetTrack: Bool) {
        playbackGeneration &+= 1
        stopTimer()
        playerNode.stop()
        flushReverbTank()
        isPlaying = false
        isNextScheduledOnActive = false
        isNextPreloadedForFormatSwitch = false
        isNextPreloadedForCut = false
        isNextPreloadedForFadeOrCrossfade = false
        autoTransitionTriggeredForCurrentTrack = false
        outgoingCrossfadeReplayGainMetadata = nil
        queuedNextFile = nil
        queuedNextReplayGainMetadata = nil
        queuedNextPreampGain = 1.0
        hasCapturedBaseSampleTime = false
        basePlayerSampleTime = 0
        if resetTrack {
            currentFile = nil
            currentTrack = nil
            currentTrackReplayGainMetadata = nil
            currentReplayGainBreakdown = .off
            currentAppliedPreampGain = 1.0
            onReplayGainBreakdownChanged?(.off)
            queuedNextTrack = nil
            currentTime = 0
            duration = 0
            onProgress?(0)
            syncISO226(force: false)
        }
    }

    private func ensureEngineRunning() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    private func formatsMatch(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.commonFormat == rhs.commonFormat
            && lhs.isInterleaved == rhs.isInterleaved
    }

    private func pushAllDSPParameters() {
        guard let unit = stereoWidthAudioUnit else { return }
        unit.updatePreampGain(currentAppliedPreampGain)
        unit.updateStereoWidth(
            sliderValue: currentStereoWidth,
            bypassed: currentStereoWidthBypassed
        )
        unit.updateBalance(currentBalance)
        unit.updateMonoEnabled(currentMonoEnabled)
        unit.updateReverb(
            parameters: currentReverbParameters,
            enabled: currentReverbEnabled
        )
        unit.updatePEQ(parameters: currentPEQParameters)
        if currentEQPhaseMode == .linearPhase {
            let active = currentPEQParameters.eqEnabled || currentPEQParameters.toneEnabled
            unit.updateLinearPhaseEQ(parameters: currentPEQParameters, enabled: active)
        }
        unit.updateEQPhaseMode(currentEQPhaseMode)
        unit.updateMasterVolume(volume)
        syncISO226(force: true)
    }

    func syncISO226(force: Bool = false) {
        let appVolDB = ISO226CurveCalculator.appVolumeToDB(volume)
        let sysReading = systemVolumeObserver.currentReading
        let rawTagDB: Double?
        if replayGainSettings.enabled {
            rawTagDB = nil
        } else if let meta = currentTrackReplayGainMetadata {
            let probeSettings = ReplayGainSettings(
                enabled: true,
                mode: replayGainSettings.mode,
                rgPreampDB: 0.0,
                untaggedPreampDB: 0.0,
                preventClipping: false
            )
            let probe = ReplayGainReader.resolveBreakdown(metadata: meta, settings: probeSettings)
            rawTagDB = probe.hasUsableTag ? probe.rawTagGainDB : nil
        } else {
            rawTagDB = nil
        }
        let rgDeltaDB = ISO226CurveCalculator.resolveReplayGainDeltaDB(
            replayGainEnabled: replayGainSettings.enabled,
            rgPreampDB: replayGainSettings.rgPreampDB,
            clippingClampDB: replayGainSettings.enabled ? currentReplayGainBreakdown.clippingClampDB : 0.0,
            rawTagGainDB: rawTagDB,
            trackReplayGainEnabled: iso226Settings.trackReplayGain
        )
        let stage1PreampDB = (currentFile != nil && replayGainSettings.enabled)
            ? currentReplayGainBreakdown.finalGainDB
            : 0.0
        let peqPreampDB = currentPEQParameters.eqEnabled ? currentPEQParameters.eqPreampDB : 0.0
        let peqMaxBoostDB: Double = {
            var boost = 0.0
            if currentPEQParameters.eqEnabled {
                for band in currentPEQParameters.bands where band.enabled && band.gainDB > boost {
                    boost = band.gainDB
                }
            }
            if currentPEQParameters.toneEnabled {
                boost = max(boost, currentPEQParameters.bassDB, currentPEQParameters.trebleDB)
            }
            return boost
        }()
        let sr = stereoWidthAudioUnit?.activeSampleRate
            ?? currentFile?.processingFormat.sampleRate
            ?? connectedFormat?.sampleRate
            ?? 48_000.0
        let readout = iso226PreviewState.update(
            settings: iso226Settings,
            sampleRate: sr,
            appVolDB: appVolDB,
            sysVolDB: sysReading.volumeDB,
            sysVolAvailable: sysReading.isAvailable,
            sysVolDeviceName: sysReading.deviceName,
            sysVolDBSource: sysReading.dbSource,
            rgDeltaDB: rgDeltaDB,
            stage1PreampDB: stage1PreampDB,
            peqPreampDB: peqPreampDB,
            peqMaxBoostDB: peqMaxBoostDB,
            force: force
        )
        if let unit = stereoWidthAudioUnit {
            unit.updateISO226Snapshot(iso226PreviewState.latestSnapshot)
        }
        if readout != currentISO226Readout {
            currentISO226Readout = readout
            onISO226ReadoutChanged?(readout)
        }
    }

    private func reapplyReplayGainForCurrentTrack() {
        guard currentFile != nil else {
            let breakdown = ReplayGainReader.resolveBreakdown(metadata: nil, settings: replayGainSettings)
            currentReplayGainBreakdown = replayGainSettings.enabled ? breakdown : .off
            currentAppliedPreampGain = 1.0
            onReplayGainBreakdownChanged?(currentReplayGainBreakdown)
            syncISO226(force: false)
            return
        }
        let breakdown = ReplayGainReader.resolveBreakdown(
            metadata: currentTrackReplayGainMetadata,
            settings: replayGainSettings
        )
        currentReplayGainBreakdown = breakdown
        currentAppliedPreampGain = breakdown.linearGain
        stereoWidthAudioUnit?.updatePreampGain(breakdown.linearGain)
        if let outMeta = outgoingCrossfadeReplayGainMetadata,
           stereoWidthAudioUnit?.isCrossfadeActive == true {
            let outGain = ReplayGainReader.resolveLinearGain(metadata: outMeta, settings: replayGainSettings)
            stereoWidthAudioUnit?.updateCrossfadeOutgoingGain(outGain)
        }
        onReplayGainBreakdownChanged?(breakdown)
        syncISO226(force: false)
    }

    private func installStereoWidthUnit() async {
        guard stereoWidthEffect == nil else { return }
        do {
            let unit = try await AVAudioUnit.instantiate(
                with: StereoWidthAudioUnit.componentDescription,
                options: .loadInProcess
            )
            let wasPlaying = isPlaying
            let savedTime = currentTime
            let activeFormat = currentFile?.processingFormat ?? connectedFormat

            isReconfiguringGraph = true
            defer { isReconfiguringGraph = false }

            if wasPlaying {
                playerNode.pause()
            }
            if engine.isRunning {
                engine.stop()
            }

            self.stereoWidthEffect = unit
            self.stereoWidthAudioUnit = unit.auAudioUnit as? StereoWidthAudioUnit
            engine.attach(unit)
            pushAllDSPParameters()

            if let activeFormat {
                reconnectDirectChain(format: activeFormat, force: true)
                if currentFile != nil {
                    try? ensureEngineRunning()
                    if wasPlaying {
                        seekImmediate(to: savedTime, fadeInSeconds: 0)
                    }
                }
            }
        } catch {
            onError?("Stereo Width DSP unavailable: \(error.localizedDescription)")
        }
    }

    private func applyBitPerfectChainChange() {
        let wasPlaying = isPlaying
        let savedTime = currentTime
        guard let format = currentFile?.processingFormat ?? connectedFormat else {
            playerNode.volume = 1.0
            return
        }
        playerNode.volume = 1.0
        reconnectDirectChain(format: format, force: true)
        if !bitPerfectModeEnabled {
            pushAllDSPParameters()
        }
        guard currentFile != nil else { return }
        do {
            try ensureEngineRunning()
            if wasPlaying {
                seekImmediate(to: savedTime, fadeInSeconds: 0)
            }
        } catch {
            isPlaying = false
            stopTimer()
            onError?("Bit-Perfect switch failed: " + error.localizedDescription)
        }
    }

    /// Hard-binds `AVAudioEngine.outputNode` to a specific CoreAudio `AudioDeviceID` via
    /// `kAudioOutputUnitProperty_CurrentDevice` so audio always routes to the hogged DAC
    /// even when `coreaudiod` kicks the system default output to built-in speakers.
    @discardableResult
    func setOutputDevice(_ deviceID: AudioDeviceID, force: Bool = false) -> OSStatus {
        guard deviceID != kAudioObjectUnknown else { return kAudioHardwareBadDeviceError }
        if !force && boundOutputDeviceID == deviceID {
            let actual = currentOutputUnitDeviceID()
            if actual == deviceID {
                return noErr
            }
        }

        let wasPlaying = isPlaying
        let savedTime = currentTime
        let wasReconfiguring = isReconfiguringGraph
        isReconfiguringGraph = true
        defer { isReconfiguringGraph = wasReconfiguring }

        if wasPlaying {
            playerNode.stop()
        }
        if engine.isRunning {
            engine.stop()
        }

        let status = applyOutputDeviceProperty(deviceID)
        if status == noErr {
            boundOutputDeviceID = deviceID
        }

        if let format = currentFile?.processingFormat ?? connectedFormat {
            connectedFormat = nil
            connectedIncludesEffect = false
            reconnectDirectChain(format: format, force: true)
            if currentFile != nil {
                try? ensureEngineRunning()
                if wasPlaying {
                    seekImmediate(to: savedTime, fadeInSeconds: 0)
                }
            }
        }
        return status
    }

    /// Reads back the exact `AudioDeviceID` currently bound to `engine.outputNode.audioUnit`.
    func currentOutputUnitDeviceID() -> AudioDeviceID {
        guard let outputUnit = engine.outputNode.audioUnit else { return kAudioObjectUnknown }
        var deviceID: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            outputUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            &size
        )
        return status == noErr ? deviceID : kAudioObjectUnknown
    }

    /// Releases the explicit device binding and returns `AVAudioEngine.outputNode`
    /// to the active macOS system default output device.
    func clearBoundOutputDevice() {
        let wasBound = boundOutputDeviceID != kAudioObjectUnknown
        boundOutputDeviceID = kAudioObjectUnknown
        guard wasBound else { return }

        let wasPlaying = isPlaying
        let savedTime = currentTime
        let wasReconfiguring = isReconfiguringGraph
        isReconfiguringGraph = true
        defer { isReconfiguringGraph = wasReconfiguring }

        if wasPlaying {
            playerNode.stop()
        }
        if engine.isRunning {
            engine.stop()
        }

        let defaultID = SampleRateManager.queryDefaultOutputDeviceID()
        if defaultID != kAudioObjectUnknown {
            _ = applyOutputDeviceProperty(defaultID)
        }

        if let format = currentFile?.processingFormat ?? connectedFormat {
            connectedFormat = nil
            connectedIncludesEffect = false
            reconnectDirectChain(format: format, force: true)
            if !bitPerfectModeEnabled {
                pushAllDSPParameters()
            }
            if currentFile != nil {
                try? ensureEngineRunning()
                if wasPlaying {
                    seekImmediate(to: savedTime, fadeInSeconds: 0)
                }
            }
        }
    }

    /// Stops `AVAudioEngine` cleanly before acquiring CoreAudio Hog Mode or changing
    /// physical stream formats so macOS doesn't kick the open AUHAL stream back to speakers.
    func suspendForHardwareLock() -> (wasPlaying: Bool, savedTime: Double) {
        let wasPlaying = isPlaying
        let savedTime = currentTime
        isReconfiguringGraph = true
        if wasPlaying {
            playerNode.stop()
            isPlaying = false
            stopTimer()
        }
        if engine.isRunning {
            engine.stop()
        }
        isReconfiguringGraph = false
        return (wasPlaying, savedTime)
    }

    @discardableResult
    private func applyOutputDeviceProperty(_ deviceID: AudioDeviceID) -> OSStatus {
        guard deviceID != kAudioObjectUnknown else { return kAudioHardwareBadDeviceError }
        guard let outputUnit = engine.outputNode.audioUnit else { return kAudioHardwareUnspecifiedError }
        var targetID = deviceID
        return AudioUnitSetProperty(
            outputUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &targetID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
    }

    /// Cleanly tears down and reconnects `playerNode -> [stereoWidthEffect ->] outputNode`
    /// with matched 1:1 channel count and sample rate, bypassing `mainMixerNode` completely.
    /// When `bitPerfectModeEnabled` is true, connects `playerNode` directly to `outputNode`
    /// at exact unity gain with zero DSP processing.
    private func reconnectDirectChain(format: AVAudioFormat, force: Bool = false) {
        let hasEffect = !bitPerfectModeEnabled && stereoWidthEffect != nil
        if !force,
           let connectedFormat,
           connectedIncludesEffect == hasEffect,
           formatsMatch(connectedFormat, format) {
            return
        }

        let wasReconfiguring = isReconfiguringGraph
        isReconfiguringGraph = true
        defer { isReconfiguringGraph = wasReconfiguring }

        playerNode.stop()
        if engine.isRunning {
            engine.stop()
        }
        playerNode.volume = 1.0

        // Ensure outputNode stays pinned to the hogged DAC while Bit-Perfect Mode is active.
        if bitPerfectModeEnabled,
           boundOutputDeviceID != kAudioObjectUnknown,
           BitPerfectDACManager.isDeviceAlive(boundOutputDeviceID) {
            _ = applyOutputDeviceProperty(boundOutputDeviceID)
        }

        // Disconnect inputs backward from outputNode after stopping the engine.
        // Calling disconnectNodeOutput on a node directly connected to outputNode
        // triggers AVAudioEngineGraph::_DisconnectInput assertions on macOS.
        engine.disconnectNodeInput(engine.outputNode)
        if hasEffect, let stereoWidthEffect {
            engine.disconnectNodeInput(stereoWidthEffect)
            engine.connect(playerNode, to: stereoWidthEffect, format: format)
            engine.connect(stereoWidthEffect, to: engine.outputNode, format: format)
        } else {
            engine.connect(playerNode, to: engine.outputNode, format: format)
        }
        connectedFormat = format
        connectedIncludesEffect = hasEffect
    }

    private func handleHardwareTopologyChange() {
        guard !isReconfiguringGraph else { return }
        if !engine.isRunning {
            if let format = currentFile?.processingFormat ?? connectedFormat {
                reconnectDirectChain(format: format, force: true)
            }
        }
    }

    private func handleEngineConfigurationChange() {
        guard !isReconfiguringGraph else { return }
        guard let file = currentFile else {
            if let connectedFormat {
                reconnectDirectChain(format: connectedFormat, force: true)
            }
            return
        }

        let wasPlaying = isPlaying
        let savedTime = currentTime

        isReconfiguringGraph = true
        defer { isReconfiguringGraph = false }

        playerNode.stop()
        if engine.isRunning {
            engine.stop()
        }
        if bitPerfectModeEnabled,
           boundOutputDeviceID != kAudioObjectUnknown,
           BitPerfectDACManager.isDeviceAlive(boundOutputDeviceID) {
            _ = applyOutputDeviceProperty(boundOutputDeviceID)
        }
        connectedFormat = nil
        connectedIncludesEffect = false
        reconnectDirectChain(format: file.processingFormat, force: true)
        if !bitPerfectModeEnabled {
            pushAllDSPParameters()
        }

        do {
            try ensureEngineRunning()
            if wasPlaying {
                seekImmediate(to: savedTime, fadeInSeconds: 0)
            }
        } catch {
            isPlaying = false
            stopTimer()
            onError?("Audio output device changed: \(error.localizedDescription)")
        }
    }
}
