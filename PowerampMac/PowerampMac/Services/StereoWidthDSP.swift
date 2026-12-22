//
//  StereoWidthDSP.swift
//  PowerampMac
//

import Accelerate
import AudioToolbox
import AVFoundation
import Darwin
import Foundation
import Synchronization

nonisolated enum StereoWidthGainLaw {
    static let minSlider: Double = -0.9
    static let maxSlider: Double = 0.9

    static func clamped(_ value: Double) -> Double {
        min(maxSlider, max(minSlider, value))
    }

    /// Maps Poweramp-style normalized Stereo Expand `e` in `[0.0, 1.0]` to M/S slider `c` in `[0.0, -0.9]`.
    static func sliderValue(forExpandNormalized expand: Double) -> Double {
        let clampedExpand = expand.isFinite ? min(1.0, max(0.0, expand)) : 0.0
        return -clampedExpand * abs(minSlider)
    }

    /// Maps slider value `c` in `[-0.9, +0.9]` to constant-power Mid/Side linear gains:
    /// - `c = 0.0` (0% Stereo Expand) is exact unity `(midGain: 1.0, sideGain: 1.0)`
    /// - `alpha = (1 - c) / 2`
    /// - `theta = alpha * pi / 2`
    /// - `gM = cos(theta) * sqrt(2)`
    /// - `gS = sin(theta) * sqrt(2)`
    static func gains(forSlider c: Double, bypassed: Bool = false) -> (midGain: Float, sideGain: Float) {
        if bypassed {
            return (1.0, 1.0)
        }
        let clampedC = clamped(c)
        if abs(clampedC) < 1e-12 {
            return (1.0, 1.0)
        }
        let alpha = (1.0 - clampedC) / 2.0
        let theta = alpha * (.pi / 2.0)
        let sqrt2 = 2.0.squareRoot()
        let gM = Float(cos(theta) * sqrt2)
        let gS = Float(sin(theta) * sqrt2)
        return (gM, gS)
    }

    /// Returns Side/Mid delta in dB: `20 * log10(gS / gM)`.
    static func sideMidDeltaDB(midGain: Float, sideGain: Float) -> Double {
        guard midGain > 1e-9, sideGain > 1e-9 else { return 0.0 }
        return 20.0 * log10(Double(sideGain) / Double(midGain))
    }

    /// Returns Side/Mid delta in dB: `20 * log10(gS / gM)`.
    static func sideMidDeltaDB(forSlider c: Double, bypassed: Bool = false) -> Double {
        let (gM, gS) = gains(forSlider: c, bypassed: bypassed)
        return sideMidDeltaDB(midGain: gM, sideGain: gS)
    }
}

/// Per-instance lock-free atomic state bridging UI/engine parameter updates and audio-thread telemetry.
nonisolated final class StereoWidthDSPState: @unchecked Sendable {
    private let targetPreampGain = Atomic<Float>(1.0)
    private let targetMidGain = Atomic<Float>(1.0)
    private let targetSideGain = Atomic<Float>(1.0)
    private let targetMasterVolume = Atomic<Float>(1.0)
    private let targetBalance = Atomic<Float>(0.0)
    private let targetMonoEnabled = Atomic<Bool>(false)
    private let measuredCorrelation = Atomic<Float>(0.0)
    private let measuredSideMidDB = Atomic<Float>(0.0)
    private let hasSignal = Atomic<Bool>(false)
    private let limiterMinGain = Atomic<Float>(1.0)
    let reverb = ReverbDSPState()
    let peq = PEQDSPState()
    let linearPhaseEQ = LinearPhaseEQState()
    private let eqPhaseModeRaw = Atomic<UInt8>(0)
    let iso226 = ISO226DSPState()

    // Lock-free wait-free fade command mailbox (even/odd sequence counter).
    private let fadeSeq = Atomic<UInt64>(0)
    private let fadeStartGain = Atomic<Float>(1.0)
    private let fadeTargetGain = Atomic<Float>(1.0)
    private let fadeDurationFrames = Atomic<Int>(0)
    private let fadeUseCurrentStart = Atomic<Bool>(true)
    private let currentFadeGain = Atomic<Float>(1.0)

    struct FadeCommandSnapshot: Sendable {
        let seq: UInt64
        let startGain: Float
        let targetGain: Float
        let durationFrames: Int
        let useCurrentAsStart: Bool
    }

    init() {}

    func scheduleFade(
        to targetGain: Float,
        durationFrames: Int,
        from explicitStartGain: Float? = nil
    ) {
        let sanitizedTarget = targetGain.isFinite ? max(0.0, min(1.0, targetGain)) : 1.0
        let sanitizedFrames = max(0, durationFrames)
        let current = fadeSeq.load(ordering: .relaxed)
        let odd = (current & 1) == 0 ? current &+ 1 : current
        fadeSeq.store(odd, ordering: .releasing)
        fadeTargetGain.store(sanitizedTarget, ordering: .relaxed)
        fadeDurationFrames.store(sanitizedFrames, ordering: .relaxed)
        if let explicitStartGain, explicitStartGain.isFinite {
            fadeStartGain.store(max(0.0, min(1.0, explicitStartGain)), ordering: .relaxed)
            fadeUseCurrentStart.store(false, ordering: .relaxed)
        } else {
            fadeUseCurrentStart.store(true, ordering: .relaxed)
        }
        fadeSeq.store(odd &+ 1, ordering: .releasing)
    }

    func snapFadeGain(to gain: Float) {
        let sanitized = gain.isFinite ? max(0.0, min(1.0, gain)) : 1.0
        scheduleFade(to: sanitized, durationFrames: 0, from: sanitized)
        currentFadeGain.store(sanitized, ordering: .relaxed)
    }

    func tryLoadFadeCommand(lastObservedSeq: UInt64) -> FadeCommandSnapshot? {
        let s1 = fadeSeq.load(ordering: .acquiring)
        if s1 == lastObservedSeq || (s1 & 1) != 0 {
            return nil
        }
        let target = fadeTargetGain.load(ordering: .relaxed)
        let duration = fadeDurationFrames.load(ordering: .relaxed)
        let start = fadeStartGain.load(ordering: .relaxed)
        let useCurrent = fadeUseCurrentStart.load(ordering: .relaxed)
        let s2 = fadeSeq.load(ordering: .acquiring)
        guard s1 == s2 else { return nil }
        return FadeCommandSnapshot(
            seq: s1,
            startGain: start,
            targetGain: target,
            durationFrames: duration,
            useCurrentAsStart: useCurrent
        )
    }

    func storeCurrentFadeGain(_ gain: Float) {
        currentFadeGain.store(gain.isFinite ? max(0.0, min(1.0, gain)) : 1.0, ordering: .relaxed)
    }

    func readCurrentFadeGain() -> Float {
        currentFadeGain.load(ordering: .relaxed)
    }

    func updateStereoWidth(sliderValue: Double, bypassed: Bool) {
        let (gM, gS) = StereoWidthGainLaw.gains(forSlider: sliderValue, bypassed: bypassed)
        targetMidGain.store(gM, ordering: .relaxed)
        targetSideGain.store(gS, ordering: .relaxed)
    }

    func updatePreampGain(_ linearGain: Float) {
        let sanitized = (linearGain.isFinite && linearGain >= 0) ? linearGain : 1.0
        targetPreampGain.store(sanitized, ordering: .relaxed)
    }

    func updateMasterVolume(_ volume: Float) {
        let clamped = (volume.isFinite) ? max(0.0, min(1.0, volume)) : 1.0
        targetMasterVolume.store(clamped, ordering: .relaxed)
    }

    func updateBalance(_ balance: Float) {
        let clamped = balance.isFinite ? max(-1.0, min(1.0, balance)) : 0.0
        targetBalance.store(clamped, ordering: .relaxed)
    }

    func updateMonoEnabled(_ enabled: Bool) {
        targetMonoEnabled.store(enabled, ordering: .relaxed)
    }

    func loadTargets() -> (
        preamp: Float,
        mid: Float,
        side: Float,
        masterVolume: Float,
        balance: Float,
        monoEnabled: Bool
    ) {
        (
            targetPreampGain.load(ordering: .relaxed),
            targetMidGain.load(ordering: .relaxed),
            targetSideGain.load(ordering: .relaxed),
            targetMasterVolume.load(ordering: .relaxed),
            targetBalance.load(ordering: .relaxed),
            targetMonoEnabled.load(ordering: .relaxed)
        )
    }

    func storeTelemetry(
        correlation: Float,
        activeSignal: Bool,
        limiterMinGain minGain: Float,
        sideMidDB: Float = 0.0
    ) {
        measuredCorrelation.store(correlation, ordering: .relaxed)
        measuredSideMidDB.store(sideMidDB.isFinite ? sideMidDB : 0.0, ordering: .relaxed)
        hasSignal.store(activeSignal, ordering: .relaxed)
        limiterMinGain.store(minGain, ordering: .relaxed)
    }

    func readTelemetry() -> (correlation: Float, activeSignal: Bool) {
        (measuredCorrelation.load(ordering: .relaxed), hasSignal.load(ordering: .relaxed))
    }

    func readLiveSideMidDB() -> Float {
        measuredSideMidDB.load(ordering: .relaxed)
    }

    func readLimiterGainReductionDB() -> Float {
        let minGain = max(1e-6, min(1.0, limiterMinGain.load(ordering: .relaxed)))
        return 20.0 * log10f(minGain)
    }

    func updateReverb(parameters: ReverbParameters, enabled: Bool) {
        reverb.update(parameters: parameters, enabled: enabled)
    }

    func requestReverbFlush() {
        reverb.requestFlush()
    }

    func loadReverbTargets() -> (parameters: ReverbParameters, enabled: Bool, flushCounter: UInt64) {
        reverb.loadTargets()
    }

    func updatePEQ(parameters: PEQParameters) {
        peq.update(parameters: parameters)
    }

    func syncPEQ(into kernel: ParametricEQKernel) {
        kernel.syncFromState(peq)
    }

    func updateEQPhaseMode(_ mode: EQPhaseMode) {
        eqPhaseModeRaw.store(mode == .linearPhase ? 1 : 0, ordering: .releasing)
    }

    func loadEQPhaseMode() -> EQPhaseMode {
        eqPhaseModeRaw.load(ordering: .acquiring) == 1 ? .linearPhase : .minimumPhase
    }

    func updateLinearPhaseEQ(parameters: PEQParameters, sampleRate: Double, enabled: Bool) {
        linearPhaseEQ.update(parameters: parameters, sampleRate: sampleRate, enabled: enabled)
    }

    func syncLinearPhaseEQ(into kernel: LinearPhaseEQKernel) {
        kernel.syncFromState(linearPhaseEQ)
    }

    func syncISO226(into kernel: ISO226LoudnessKernel) {
        kernel.syncFromState(iso226)
    }
}

/// Pre-allocated, lock-free stereo PCM overlap buffer for true crossfade mixing without `AVAudioMixerNode`.
/// Allocates virtual memory lazily via `calloc` so unused capacity consumes zero resident RAM,
/// performs zero heap allocations inside `internalRenderBlock`, and frees cleanly in `deinit`.
nonisolated final class CrossfadeOverlapBuffer: @unchecked Sendable {
    /// 15 seconds at 96 kHz (or 30 s at 48 kHz, 7.5 s at 192 kHz).
    static let maxFrames = 1_440_000

    private let leftSlab: UnsafeMutablePointer<Float>
    private let rightSlab: UnsafeMutablePointer<Float>

    // Non-audio-thread writes happen only while `!isArmed` and `!inRenderRead`.
    private let isArmed = Atomic<Bool>(false)
    private let inRenderRead = Atomic<Bool>(false)
    private let armSeq = Atomic<UInt64>(0)
    private let cancelSeq = Atomic<UInt64>(0)
    private let totalFramesAtomic = Atomic<Int>(0)
    private let channelCountAtomic = Atomic<Int>(2)
    private let curveRawAtomic = Atomic<UInt8>(0)
    private let outgoingPreampGainAtomic = Atomic<Float>(1.0)

    // Render-thread-only state
    private var renderActive = false
    private var renderCursor = 0
    private var renderTotalFrames = 0
    private var renderChannelCount = 2
    private var renderCurve: CrossfadeCurve = .equalPower
    private var lastObservedArmSeq: UInt64 = 0
    private var lastObservedCancelSeq: UInt64 = 0

    var isActive: Bool {
        isArmed.load(ordering: .acquiring)
    }

    init() {
        let bytes = Self.maxFrames * MemoryLayout<Float>.size
        guard let lRaw = calloc(Self.maxFrames, MemoryLayout<Float>.size),
              let rRaw = calloc(Self.maxFrames, MemoryLayout<Float>.size) else {
            preconditionFailure("Failed to allocate CrossfadeOverlapBuffer (\(bytes * 2) bytes)")
        }
        leftSlab = lRaw.assumingMemoryBound(to: Float.self)
        rightSlab = rRaw.assumingMemoryBound(to: Float.self)
    }

    deinit {
        free(leftSlab)
        free(rightSlab)
    }

    func updateOutgoingPreampGain(_ gain: Float) {
        let sanitized = (gain.isFinite && gain >= 0) ? gain : 1.0
        outgoingPreampGainAtomic.store(sanitized, ordering: .relaxed)
    }

    /// Cancels any active overlap so the render thread drops it immediately on the next block.
    func cancel() {
        isArmed.store(false, ordering: .releasing)
        cancelSeq.wrappingAdd(1, ordering: .releasing)
    }

    /// Waits briefly (non-audio thread only!) for any in-progress render block read to finish before overwriting the slab.
    private func waitForRenderIdle() {
        var spins = 0
        while inRenderRead.load(ordering: .acquiring) && spins < 20_000 {
            if spins < 64 {
                // Short spin for nanosecond completion
                spins += 1
            } else {
                usleep(50)
                spins += 1
            }
        }
    }

    /// Loads outgoing PCM frames directly from an `AVAudioFile` starting at `startFrame` into the pre-allocated slab.
    /// Uses a small reusable 8192-frame chunk buffer outside the render thread and arms atomically on success.
    @discardableResult
    func loadAndArm(
        from file: AVAudioFile,
        startFrame: AVAudioFramePosition,
        maxFrameCount: Int,
        outgoingPreampGain: Float,
        curve: CrossfadeCurve
    ) -> Int {
        cancel()
        waitForRenderIdle()

        let format = file.processingFormat
        let chCount = Int(format.channelCount)
        guard chCount == 1 || chCount == 2 else { return 0 }

        let fileLength = max(0, file.length)
        let clampedStart = min(fileLength, max(0, startFrame))
        let available = Int(max(0, fileLength - clampedStart))
        let targetFrames = min(Self.maxFrames, min(available, max(0, maxFrameCount)))
        guard targetFrames > 0 else { return 0 }

        let chunkCap: AVAudioFrameCount = 8192
        guard let chunkBuf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkCap) else {
            return 0
        }

        let originalPos = file.framePosition
        defer { file.framePosition = originalPos }
        file.framePosition = clampedStart

        var written = 0
        while written < targetFrames {
            let toRead = AVAudioFrameCount(min(Int(chunkCap), targetFrames - written))
            chunkBuf.frameLength = 0
            do {
                try file.read(into: chunkBuf, frameCount: toRead)
            } catch {
                break
            }
            let got = Int(chunkBuf.frameLength)
            if got <= 0 { break }
            guard let floatData = chunkBuf.floatChannelData else { break }

            let dstL = leftSlab.advanced(by: written)
            let srcL = floatData[0]
            for i in 0..<got {
                let s = srcL[i]
                dstL[i] = s.isFinite ? s : 0
            }

            if chCount == 2 {
                let dstR = rightSlab.advanced(by: written)
                let srcR = floatData[1]
                for i in 0..<got {
                    let s = srcR[i]
                    dstR[i] = s.isFinite ? s : 0
                }
            }
            written += got
        }

        guard written > 0 else { return 0 }
        armMetadata(frameCount: written, channelCount: chCount, outgoingPreampGain: outgoingPreampGain, curve: curve)
        return written
    }

    /// Loads raw stereo (or mono) Float arrays directly into the pre-allocated slab and arms the overlap.
    @discardableResult
    func loadRawStereoAndArm(
        left: [Float],
        right: [Float],
        outgoingPreampGain: Float,
        curve: CrossfadeCurve
    ) -> Int {
        cancel()
        waitForRenderIdle()

        let count = min(Self.maxFrames, min(left.count, right.count))
        guard count > 0 else { return 0 }
        for i in 0..<count {
            leftSlab[i] = left[i].isFinite ? left[i] : 0
            rightSlab[i] = right[i].isFinite ? right[i] : 0
        }
        armMetadata(frameCount: count, channelCount: 2, outgoingPreampGain: outgoingPreampGain, curve: curve)
        return count
    }

    private func armMetadata(
        frameCount: Int,
        channelCount: Int,
        outgoingPreampGain: Float,
        curve: CrossfadeCurve
    ) {
        let sanitizedGain = (outgoingPreampGain.isFinite && outgoingPreampGain >= 0) ? outgoingPreampGain : 1.0
        totalFramesAtomic.store(frameCount, ordering: .relaxed)
        channelCountAtomic.store(channelCount, ordering: .relaxed)
        curveRawAtomic.store(curve == .linear ? 1 : 0, ordering: .relaxed)
        outgoingPreampGainAtomic.store(sanitizedGain, ordering: .relaxed)
        isArmed.store(true, ordering: .releasing)
        armSeq.wrappingAdd(1, ordering: .releasing)
    }

    /// Render-thread only, wait-free, zero-allocation overlap mixer.
    /// Mixes outgoing Track A's tail against `channels` (already Stage-1 preamped incoming Track B).
    @inline(__always)
    func mixInPlace(
        channels: UnsafePointer<UnsafeMutablePointer<Float>>,
        channelCount: Int,
        offset: Int,
        chunk: Int
    ) {
        let curCancel = cancelSeq.load(ordering: .acquiring)
        if curCancel != lastObservedCancelSeq {
            lastObservedCancelSeq = curCancel
            renderActive = false
            renderCursor = 0
            renderTotalFrames = 0
            // Sync armSeq too so a stale arm before this cancel doesn't re-trigger.
            let armedNow = isArmed.load(ordering: .acquiring)
            if !armedNow {
                lastObservedArmSeq = armSeq.load(ordering: .acquiring)
            }
        }

        let curArm = armSeq.load(ordering: .acquiring)
        if curArm != lastObservedArmSeq {
            lastObservedArmSeq = curArm
            if isArmed.load(ordering: .acquiring) {
                renderTotalFrames = totalFramesAtomic.load(ordering: .relaxed)
                renderChannelCount = channelCountAtomic.load(ordering: .relaxed)
                renderCurve = curveRawAtomic.load(ordering: .relaxed) == 1 ? .linear : .equalPower
                renderCursor = 0
                renderActive = renderTotalFrames > 0
            } else {
                renderActive = false
            }
        }

        guard renderActive, renderCursor < renderTotalFrames else { return }

        inRenderRead.store(true, ordering: .releasing)
        defer { inRenderRead.store(false, ordering: .releasing) }

        // Re-check cancel after raising inRenderRead to close any cancellation window.
        if cancelSeq.load(ordering: .acquiring) != lastObservedCancelSeq {
            renderActive = false
            return
        }

        let remaining = renderTotalFrames - renderCursor
        let mixFrames = min(chunk, remaining)
        guard mixFrames > 0 else { return }

        let outPreamp = outgoingPreampGainAtomic.load(ordering: .relaxed)
        let denom = Double(max(1, renderTotalFrames - 1))
        let useEqualPower = (renderCurve == .equalPower)
        let chToMix = min(channelCount, renderChannelCount)

        if chToMix == 2 {
            let inL = channels[0].advanced(by: offset)
            let inR = channels[1].advanced(by: offset)
            let outL = leftSlab.advanced(by: renderCursor)
            let outR = rightSlab.advanced(by: renderCursor)

            for i in 0..<mixFrames {
                let t = Double(renderCursor + i) / denom
                let gOut: Float
                let gIn: Float
                if useEqualPower {
                    let theta = t * (.pi / 2.0)
                    gOut = Float(cos(theta))
                    gIn = Float(sin(theta))
                } else {
                    gOut = Float(1.0 - t)
                    gIn = Float(t)
                }
                let outScale = outPreamp * gOut
                inL[i] = inL[i] * gIn + outL[i] * outScale
                inR[i] = inR[i] * gIn + outR[i] * outScale
            }
        } else if chToMix == 1 {
            let inM = channels[0].advanced(by: offset)
            let outM = leftSlab.advanced(by: renderCursor)
            for i in 0..<mixFrames {
                let t = Double(renderCursor + i) / denom
                let gOut: Float
                let gIn: Float
                if useEqualPower {
                    let theta = t * (.pi / 2.0)
                    gOut = Float(cos(theta))
                    gIn = Float(sin(theta))
                } else {
                    gOut = Float(1.0 - t)
                    gIn = Float(t)
                }
                inM[i] = inM[i] * gIn + outM[i] * (outPreamp * gOut)
            }
        }

        renderCursor += mixFrames
        if renderCursor >= renderTotalFrames {
            renderActive = false
            isArmed.store(false, ordering: .releasing)
        }
    }

    func resetRenderState() {
        renderActive = false
        renderCursor = 0
        renderTotalFrames = 0
        lastObservedArmSeq = armSeq.load(ordering: .acquiring)
        lastObservedCancelSeq = cancelSeq.load(ordering: .acquiring)
        isArmed.store(false, ordering: .releasing)
    }
}

/// Zero-allocation, zero-phase DSP kernel hosting:
/// 1. Stage 1 smoothed pre-DSP ReplayGain / preamp gain
/// 2. Pre-allocated overlap crossfade mixing (when armed)
/// 3. 64-bit RBJ Parametric EQ + Tone Shelves
/// 3b. 64-bit ISO 226:2023 Adaptive Equal-Loudness Compensation (Stage 3)
/// 4. Mid/Side Stereo Width, Balance, Mono Fold & Dattorro Plate Reverb
/// 5. Sample-accurate post-Reverb Play/Pause/Stop/Seek/Fade envelope
/// 6. Downstream float Master Volume (preserving DSP headroom)
/// 7. Transparent 0 dBFS stereo-linked (all-channel-linked) safety limiter
nonisolated final class StereoWidthDSPKernel: @unchecked Sendable {
    static let maxFrames = 4096
    static let maxChannels = 8

    private let midBuffer: UnsafeMutablePointer<Float>
    private let sideBuffer: UnsafeMutablePointer<Float>
    private let rampM: UnsafeMutablePointer<Float>
    private let rampS: UnsafeMutablePointer<Float>
    private let rampPreamp: UnsafeMutablePointer<Float>
    private let rampVolume: UnsafeMutablePointer<Float>
    private let rampMonoMix: UnsafeMutablePointer<Float>
    private let rampBalanceL: UnsafeMutablePointer<Float>
    private let rampBalanceR: UnsafeMutablePointer<Float>

    private var sampleRate: Double = 48_000
    private var rampFrames: Int = 192 // ~4 ms at 48 kHz
    private var limiterReleaseCoeff: Float = 1.0 - expf(-1.0 / (0.050 * 48_000.0))

    private var currentPreampGain: Float = 1.0
    private var currentMidGain: Float = 1.0
    private var currentSideGain: Float = 1.0
    private var currentMasterVolume: Float = 1.0
    private var currentMonoMix: Float = 0.0
    private var currentBalanceLeftGain: Float = 1.0
    private var currentBalanceRightGain: Float = 1.0
    private var smoothedCorrelation: Float = 0.0
    private var smoothedSideMidDB: Float = 0.0
    private var hasRecentSideMidMeasurement: Bool = false
    private var limiterEnvGain: Float = 1.0

    // Sample-accurate post-Reverb fade envelope state (render thread only)
    private var fadeCurrentGain: Float = 1.0
    private var fadeStartGain: Float = 1.0
    private var fadeTargetGain: Float = 1.0
    private var fadeTotalFrames: Int = 0
    private var fadeFrameCursor: Int = 0
    private var lastObservedFadeSeq: UInt64 = 0

    let peqKernel = ParametricEQKernel()
    let linearPhaseEQKernel = LinearPhaseEQKernel()
    let iso226Kernel = ISO226LoudnessKernel()
    let reverbKernel = DattorroPlateReverbKernel()
    let crossfadeOverlap = CrossfadeOverlapBuffer()

    // Smooth real-time EQ phase mode cross-transition state (render thread only)
    private var activeEQPhaseMode: EQPhaseMode = .minimumPhase
    private var targetEQPhaseMode: EQPhaseMode = .minimumPhase
    private var eqModeFadeGain: Float = 1.0
    private var eqModeFadeStep: Float = 1.0 / (0.012 * 48_000.0)
    private var eqModeSwitching: Bool = false

    /// Most recent smoothed post-DSP Side/Mid ratio in dB (`10 * log10(sumSS / sumMM)`), clamped to `[-40, +40]`.
    var liveSideMidDB: Float { smoothedSideMidDB }
    var activeSampleRate: Double { sampleRate }
    var currentEnvelopeFadeGain: Float { fadeCurrentGain }

    static func balanceGains(for balance: Float) -> (left: Float, right: Float) {
        let b = balance.isFinite ? max(-1.0, min(1.0, balance)) : 0.0
        let leftGain: Float = b > 0 ? (1.0 - b) : 1.0
        let rightGain: Float = b < 0 ? (1.0 + b) : 1.0
        return (leftGain, rightGain)
    }

    init() {
        midBuffer = .allocate(capacity: Self.maxFrames)
        sideBuffer = .allocate(capacity: Self.maxFrames)
        rampM = .allocate(capacity: Self.maxFrames)
        rampS = .allocate(capacity: Self.maxFrames)
        rampPreamp = .allocate(capacity: Self.maxFrames)
        rampVolume = .allocate(capacity: Self.maxFrames)
        rampMonoMix = .allocate(capacity: Self.maxFrames)
        rampBalanceL = .allocate(capacity: Self.maxFrames)
        rampBalanceR = .allocate(capacity: Self.maxFrames)

        midBuffer.initialize(repeating: 0, count: Self.maxFrames)
        sideBuffer.initialize(repeating: 0, count: Self.maxFrames)
        rampM.initialize(repeating: 1, count: Self.maxFrames)
        rampS.initialize(repeating: 1, count: Self.maxFrames)
        rampPreamp.initialize(repeating: 1, count: Self.maxFrames)
        rampVolume.initialize(repeating: 1, count: Self.maxFrames)
        rampMonoMix.initialize(repeating: 0, count: Self.maxFrames)
        rampBalanceL.initialize(repeating: 1, count: Self.maxFrames)
        rampBalanceR.initialize(repeating: 1, count: Self.maxFrames)
    }

    deinit {
        midBuffer.deinitialize(count: Self.maxFrames)
        sideBuffer.deinitialize(count: Self.maxFrames)
        rampM.deinitialize(count: Self.maxFrames)
        rampS.deinitialize(count: Self.maxFrames)
        rampPreamp.deinitialize(count: Self.maxFrames)
        rampVolume.deinitialize(count: Self.maxFrames)
        rampMonoMix.deinitialize(count: Self.maxFrames)
        rampBalanceL.deinitialize(count: Self.maxFrames)
        rampBalanceR.deinitialize(count: Self.maxFrames)

        midBuffer.deallocate()
        sideBuffer.deallocate()
        rampM.deallocate()
        rampS.deallocate()
        rampPreamp.deallocate()
        rampVolume.deallocate()
        rampMonoMix.deallocate()
        rampBalanceL.deallocate()
        rampBalanceR.deallocate()
    }

    func configure(sampleRate: Double) {
        let sr = (sampleRate.isFinite && sampleRate > 0) ? sampleRate : 48_000
        self.sampleRate = sr
        self.rampFrames = max(64, min(1024, Int((sr * 0.004).rounded())))
        self.limiterReleaseCoeff = 1.0 - expf(-1.0 / Float(0.050 * sr))
        self.eqModeFadeStep = 1.0 / max(64.0, Float(sr * 0.012))
        peqKernel.configure(sampleRate: sr)
        linearPhaseEQKernel.configure(sampleRate: sr)
        iso226Kernel.configure(sampleRate: sr)
        reverbKernel.configure(sampleRate: sr)
    }

    func reset() {
        currentPreampGain = 1.0
        currentMidGain = 1.0
        currentSideGain = 1.0
        currentMasterVolume = 1.0
        currentMonoMix = 0.0
        currentBalanceLeftGain = 1.0
        currentBalanceRightGain = 1.0
        smoothedCorrelation = 0.0
        smoothedSideMidDB = 0.0
        hasRecentSideMidMeasurement = false
        limiterEnvGain = 1.0
        fadeCurrentGain = 1.0
        fadeStartGain = 1.0
        fadeTargetGain = 1.0
        fadeTotalFrames = 0
        fadeFrameCursor = 0
        lastObservedFadeSeq = 0
        activeEQPhaseMode = .minimumPhase
        targetEQPhaseMode = .minimumPhase
        eqModeFadeGain = 1.0
        eqModeSwitching = false
        peqKernel.resetFilterStates()
        linearPhaseEQKernel.resetStates()
        iso226Kernel.resetFilterStates()
        reverbKernel.clearAllBuffersAndFilters()
        crossfadeOverlap.resetRenderState()
    }

    func snapEQPhaseMode(_ mode: EQPhaseMode) {
        activeEQPhaseMode = mode
        targetEQPhaseMode = mode
        eqModeFadeGain = 1.0
        eqModeSwitching = false
    }

    func snapToTargets(
        preamp: Float,
        mid: Float,
        side: Float,
        masterVolume: Float,
        balance: Float = 0.0,
        monoEnabled: Bool = false,
        reverbParameters: ReverbParameters = .dailyDepth,
        reverbEnabled: Bool = false,
        reverbFlushCounter: UInt64 = 0
    ) {
        currentPreampGain = preamp
        currentMidGain = mid
        currentSideGain = side
        currentMasterVolume = masterVolume
        let balGains = Self.balanceGains(for: balance)
        currentBalanceLeftGain = balGains.left
        currentBalanceRightGain = balGains.right
        currentMonoMix = monoEnabled ? 1.0 : 0.0
        smoothedCorrelation = 0.0
        smoothedSideMidDB = 0.0
        hasRecentSideMidMeasurement = false
        limiterEnvGain = 1.0
        reverbKernel.snapToTargets(
            parameters: reverbParameters,
            enabled: reverbEnabled,
            flushCounter: reverbFlushCounter
        )
    }

    /// Convenience stereo entry point (preamp = 1.0, masterVolume = 1.0, limiter enabled).
    @discardableResult
    func processStereoInPlace(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        targetMidGain: Float,
        targetSideGain: Float,
        targetPreampGain: Float = 1.0,
        targetMasterVolume: Float = 1.0
    ) -> (correlation: Float, activeSignal: Bool) {
        guard frameCount > 0 else {
            return (smoothedCorrelation, false)
        }
        var pair = (left, right)
        return withUnsafeMutablePointer(to: &pair) { tuplePtr in
            tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { ptrs in
                let result = processInPlace(
                    channels: ptrs,
                    channelCount: 2,
                    frameCount: frameCount,
                    targetPreampGain: targetPreampGain,
                    targetMidGain: targetMidGain,
                    targetSideGain: targetSideGain,
                    targetMasterVolume: targetMasterVolume
                )
                return (result.correlation, result.activeSignal)
            }
        }
    }

    /// Processes `channelCount` non-interleaved Float32 buffers in-place with zero heap allocations or locks.
    @discardableResult
    func processInPlace(
        channels: UnsafePointer<UnsafeMutablePointer<Float>>,
        channelCount: Int,
        frameCount: Int,
        targetPreampGain: Float,
        targetMidGain: Float,
        targetSideGain: Float,
        targetMasterVolume: Float,
        targetBalance: Float = 0.0,
        targetMonoEnabled: Bool = false,
        reverbParameters: ReverbParameters = .dailyDepth,
        reverbEnabled: Bool = false,
        reverbFlushCounter: UInt64 = 0,
        eqPhaseMode: EQPhaseMode = .minimumPhase
    ) -> (correlation: Float, activeSignal: Bool, limiterMinGain: Float) {
        guard frameCount > 0, channelCount > 0 else {
            return (smoothedCorrelation, false, limiterEnvGain)
        }

        var offset = 0
        var lastR: Float = smoothedCorrelation
        var anySignal = false
        var minLimiterGain: Float = 1.0

        while offset < frameCount {
            let chunk = min(Self.maxFrames, frameCount - offset)
            let n = vDSP_Length(chunk)

            // 1. Stage 1 Pre-DSP Smoothed ReplayGain / Preamp Multiplier (all channels equally)
            applySmoothedGainAllChannels(
                channels: channels,
                channelCount: channelCount,
                offset: offset,
                chunk: chunk,
                currentGain: &currentPreampGain,
                targetGain: targetPreampGain,
                rampBuffer: rampPreamp
            )

            // 1b. Optional overlapping crossfade blend (Track A tail * outPreamp * gOut + Track B head * gIn)
            crossfadeOverlap.mixInPlace(
                channels: channels,
                channelCount: channelCount,
                offset: offset,
                chunk: chunk
            )

            // 2. 64-Bit Parametric EQ (Minimum-Phase RBJ or Parallel Linear-Phase FIR) with smooth fade transition
            processActiveEQWithSmoothTransition(
                channels: channels,
                channelCount: channelCount,
                offset: offset,
                frameCount: chunk,
                requestedMode: eqPhaseMode
            )

            // 2b. 64-Bit ISO 226:2023 Adaptive Loudness ([PEQ + Tone] -> [ISO 226] -> M/S Width & Balance)
            iso226Kernel.processInPlace(
                channels: channels,
                channelCount: channelCount,
                offset: offset,
                frameCount: chunk
            )

            // 3. Mid/Side Stereo Width & Balance -> True-Stereo Dattorro Plate Reverb
            if channelCount == 2 {
                let lPtr = channels[0].advanced(by: offset)
                let rPtr = channels[1].advanced(by: offset)

                // M = 0.5 * (L + R), S = 0.5 * (L - R)
                var half: Float = 0.5
                vDSP_vadd(lPtr, 1, rPtr, 1, midBuffer, 1, n)
                vDSP_vsmul(midBuffer, 1, &half, midBuffer, 1, n)

                // vDSP_vsub(B, 1, A, 1, C, 1, n) computes C = A - B -> L - R
                vDSP_vsub(rPtr, 1, lPtr, 1, sideBuffer, 1, n)
                vDSP_vsmul(sideBuffer, 1, &half, sideBuffer, 1, n)

                applySmoothedGainSingleBuffer(
                    buffer: midBuffer,
                    chunk: chunk,
                    currentGain: &currentMidGain,
                    targetGain: targetMidGain,
                    rampBuffer: rampM
                )
                applySmoothedGainSingleBuffer(
                    buffer: sideBuffer,
                    chunk: chunk,
                    currentGain: &currentSideGain,
                    targetGain: targetSideGain,
                    rampBuffer: rampS
                )

                // Reconstruct L = M + S, R = M - S
                vDSP_vadd(midBuffer, 1, sideBuffer, 1, lPtr, 1, n)
                vDSP_vsub(sideBuffer, 1, midBuffer, 1, rPtr, 1, n)

                // Smoothed Mono Fold (before output Balance pan so Mono + Balance yields expected L/R pan)
                let monoTarget: Float = targetMonoEnabled ? 1.0 : 0.0
                if abs(currentMonoMix - monoTarget) > 1e-6 || monoTarget > 0.0 {
                    var halfMono: Float = 0.5
                    vDSP_vsub(rPtr, 1, lPtr, 1, sideBuffer, 1, n)
                    vDSP_vsmul(sideBuffer, 1, &halfMono, sideBuffer, 1, n)
                    applySmoothedGainSingleBuffer(
                        buffer: sideBuffer,
                        chunk: chunk,
                        currentGain: &currentMonoMix,
                        targetGain: monoTarget,
                        rampBuffer: rampMonoMix
                    )
                    vDSP_vsub(sideBuffer, 1, lPtr, 1, lPtr, 1, n)
                    vDSP_vadd(rPtr, 1, sideBuffer, 1, rPtr, 1, n)
                } else {
                    currentMonoMix = 0.0
                }

                // Stereo L/R Balance (output pan attenuation, unity 1.0/1.0 when centered)
                let balGains = Self.balanceGains(for: targetBalance)
                applySmoothedGainSingleBuffer(
                    buffer: lPtr,
                    chunk: chunk,
                    currentGain: &currentBalanceLeftGain,
                    targetGain: balGains.left,
                    rampBuffer: rampBalanceL
                )
                applySmoothedGainSingleBuffer(
                    buffer: rPtr,
                    chunk: chunk,
                    currentGain: &currentBalanceRightGain,
                    targetGain: balGains.right,
                    rampBuffer: rampBalanceR
                )

                // True-Stereo 64-bit Dattorro Plate Reverb
                reverbKernel.processStereoInPlace(
                    left: lPtr,
                    right: rPtr,
                    frameCount: chunk,
                    targetParameters: reverbParameters,
                    enabled: reverbEnabled,
                    flushCounter: reverbFlushCounter
                )

                // Post-DSP Pearson stereo correlation
                var sumLR: Float = 0
                var sumLL: Float = 0
                var sumRR: Float = 0
                vDSP_dotpr(lPtr, 1, rPtr, 1, &sumLR, n)
                vDSP_dotpr(lPtr, 1, lPtr, 1, &sumLL, n)
                vDSP_dotpr(rPtr, 1, rPtr, 1, &sumRR, n)

                let energyProduct = sumLL * sumRR
                let energySum = sumLL + sumRR
                if energyProduct > 1e-12 {
                    anySignal = true
                    let denom = sqrtf(energyProduct)
                    let instR = max(-1.0, min(1.0, sumLR / denom))
                    smoothedCorrelation = smoothedCorrelation * 0.65 + instR * 0.35
                    lastR = smoothedCorrelation
                } else if energySum > 1e-10 {
                    anySignal = true
                    smoothedCorrelation = smoothedCorrelation * 0.65
                    lastR = smoothedCorrelation
                }

                // Post-DSP live Side/Mid energy ratio in dB:
                // M = 0.5*(L+R) => sumMM = 0.25*(sumLL + sumRR + 2*sumLR)
                // S = 0.5*(L-R) => sumSS = 0.25*(sumLL + sumRR - 2*sumLR)
                if energySum > 1e-10 {
                    let sumMM = max(0.0, 0.25 * (energySum + 2.0 * sumLR))
                    let sumSS = max(0.0, 0.25 * (energySum - 2.0 * sumLR))
                    let ratio = max(1e-4, min(1e4, sumSS / max(1e-12, sumMM)))
                    let instSM = max(-40.0, min(40.0, 10.0 * log10f(ratio)))
                    smoothedSideMidDB = hasRecentSideMidMeasurement
                        ? (smoothedSideMidDB * 0.65 + instSM * 0.35)
                        : instSM
                    hasRecentSideMidMeasurement = true
                } else {
                    hasRecentSideMidMeasurement = false
                    smoothedSideMidDB = 0.0
                }
            } else {
                if channelCount == 1 {
                    reverbKernel.processMonoInPlace(
                        mono: channels[0].advanced(by: offset),
                        frameCount: chunk,
                        targetParameters: reverbParameters,
                        enabled: reverbEnabled,
                        flushCounter: reverbFlushCounter
                    )
                }
                var sumSq: Float = 0
                vDSP_dotpr(channels[0].advanced(by: offset), 1, channels[0].advanced(by: offset), 1, &sumSq, n)
                if sumSq > 1e-10 {
                    anySignal = true
                    smoothedCorrelation = 1.0
                    smoothedSideMidDB = -40.0
                    hasRecentSideMidMeasurement = true
                    lastR = 1.0
                } else {
                    hasRecentSideMidMeasurement = false
                    smoothedSideMidDB = 0.0
                }
            }

            // 3b. Sample-accurate Post-Reverb Fade Envelope (before Master Volume / Safety Limiter)
            applyFadeEnvelope(
                channels: channels,
                channelCount: channelCount,
                offset: offset,
                chunk: chunk
            )

            // 4. Downstream Float Master Volume (DVC Headroom: preserves DSP headroom before output)
            applySmoothedGainAllChannels(
                channels: channels,
                channelCount: channelCount,
                offset: offset,
                chunk: chunk,
                currentGain: &currentMasterVolume,
                targetGain: targetMasterVolume,
                rampBuffer: rampVolume
            )

            // 4. Transparent 0 dBFS Channel-Linked Safety Limiter (linked peak detection across L/R)
            let chunkMinGain = applyLinkedSafetyLimiter(
                channels: channels,
                channelCount: channelCount,
                offset: offset,
                chunk: chunk
            )
            if chunkMinGain < minLimiterGain {
                minLimiterGain = chunkMinGain
            }

            offset += chunk
        }

        return (lastR, anySignal, minLimiterGain)
    }

    func syncFadeCommand(from dspState: StereoWidthDSPState) {
        guard let cmd = dspState.tryLoadFadeCommand(lastObservedSeq: lastObservedFadeSeq) else {
            return
        }
        lastObservedFadeSeq = cmd.seq
        fadeTargetGain = cmd.targetGain
        if cmd.durationFrames <= 0 {
            fadeStartGain = cmd.targetGain
            fadeCurrentGain = cmd.targetGain
            fadeTotalFrames = 0
            fadeFrameCursor = 0
        } else {
            fadeStartGain = cmd.useCurrentAsStart ? fadeCurrentGain : cmd.startGain
            fadeCurrentGain = fadeStartGain
            fadeTotalFrames = cmd.durationFrames
            fadeFrameCursor = 0
        }
        dspState.storeCurrentFadeGain(fadeCurrentGain)
    }

    func snapFadeState(to gain: Float, observedSeq: UInt64 = 0) {
        let g = gain.isFinite ? max(0.0, min(1.0, gain)) : 1.0
        fadeCurrentGain = g
        fadeStartGain = g
        fadeTargetGain = g
        fadeTotalFrames = 0
        fadeFrameCursor = 0
        lastObservedFadeSeq = observedSeq
    }

    @inline(__always)
    private func applyFadeEnvelope(
        channels: UnsafePointer<UnsafeMutablePointer<Float>>,
        channelCount: Int,
        offset: Int,
        chunk: Int
    ) {
        if fadeFrameCursor < fadeTotalFrames && fadeTotalFrames > 0 {
            let rampRemaining = fadeTotalFrames - fadeFrameCursor
            let rampCount = min(chunk, rampRemaining)
            let startG = fadeStartGain
            let deltaG = fadeTargetGain - startG
            let invTotal = 1.0 / Double(fadeTotalFrames)

            // Half-cosine S-curve for click-free fade envelope with zero derivative at both endpoints.
            for i in 0..<rampCount {
                let t = Double(fadeFrameCursor + i + 1) * invTotal
                let w = Float(0.5 - 0.5 * cos(t * .pi))
                let g = startG + deltaG * w
                rampVolume[i] = g
            }
            let lastG = rampVolume[rampCount - 1]
            let nRamp = vDSP_Length(rampCount)
            for c in 0..<channelCount {
                let ptr = channels[c].advanced(by: offset)
                vDSP_vmul(ptr, 1, rampVolume, 1, ptr, 1, nRamp)
            }
            fadeFrameCursor += rampCount
            if fadeFrameCursor >= fadeTotalFrames {
                fadeCurrentGain = fadeTargetGain
            } else {
                fadeCurrentGain = lastG
            }

            if chunk > rampCount {
                var holdG = fadeCurrentGain
                if abs(holdG - 1.0) > 1e-6 {
                    let nHold = vDSP_Length(chunk - rampCount)
                    for c in 0..<channelCount {
                        let ptr = channels[c].advanced(by: offset + rampCount)
                        vDSP_vsmul(ptr, 1, &holdG, ptr, 1, nHold)
                    }
                }
            }
            return
        }

        // Fast steady-state path: bit-exact no-op when at unity (1.0).
        if abs(fadeCurrentGain - 1.0) > 1e-6 {
            var g = fadeCurrentGain
            let n = vDSP_Length(chunk)
            for c in 0..<channelCount {
                let ptr = channels[c].advanced(by: offset)
                vDSP_vsmul(ptr, 1, &g, ptr, 1, n)
            }
        }
    }

    // MARK: - Smooth EQ Phase Mode Transition

    @inline(__always)
    private func processActiveEQWithSmoothTransition(
        channels: UnsafePointer<UnsafeMutablePointer<Float>>,
        channelCount: Int,
        offset: Int,
        frameCount: Int,
        requestedMode: EQPhaseMode
    ) {
        if requestedMode != targetEQPhaseMode {
            targetEQPhaseMode = requestedMode
            if activeEQPhaseMode != targetEQPhaseMode {
                eqModeSwitching = true
            } else {
                eqModeSwitching = false
            }
        }

        if activeEQPhaseMode == .linearPhase {
            linearPhaseEQKernel.processInPlace(
                channels: channels,
                channelCount: channelCount,
                offset: offset,
                frameCount: frameCount
            )
        } else {
            peqKernel.processInPlace(
                channels: channels,
                channelCount: channelCount,
                offset: offset,
                frameCount: frameCount
            )
        }

        // Click-free fade-out -> reset & swap -> fade-in ramp (~12 ms each side)
        if eqModeSwitching {
            var gain = eqModeFadeGain
            let step = eqModeFadeStep
            var swapFrame = -1
            for i in 0..<frameCount {
                gain = max(0.0, gain - step)
                for c in 0..<channelCount {
                    channels[c][offset + i] *= gain
                }
                if gain <= 0.0 && swapFrame < 0 {
                    swapFrame = i
                    break
                }
            }
            if swapFrame >= 0 {
                activeEQPhaseMode = targetEQPhaseMode
                eqModeSwitching = false
                if activeEQPhaseMode == .linearPhase {
                    linearPhaseEQKernel.resetStates()
                } else {
                    peqKernel.resetFilterStates()
                }
                gain = 0.0
                let resumeStart = swapFrame + 1
                if resumeStart < frameCount {
                    for i in resumeStart..<frameCount {
                        gain = min(1.0, gain + step)
                        for c in 0..<channelCount {
                            channels[c][offset + i] *= gain
                        }
                    }
                }
            }
            eqModeFadeGain = gain
        } else if eqModeFadeGain < 1.0 {
            var gain = eqModeFadeGain
            let step = eqModeFadeStep
            for i in 0..<frameCount {
                gain = min(1.0, gain + step)
                for c in 0..<channelCount {
                    channels[c][offset + i] *= gain
                }
                if gain >= 1.0 {
                    break
                }
            }
            eqModeFadeGain = gain
        }
    }

    // MARK: - Zero-Allocation DSP Helpers

    @inline(__always)
    private func applySmoothedGainSingleBuffer(
        buffer: UnsafeMutablePointer<Float>,
        chunk: Int,
        currentGain: inout Float,
        targetGain: Float,
        rampBuffer: UnsafeMutablePointer<Float>
    ) {
        if abs(currentGain - targetGain) > 1e-6 {
            let rampCount = min(chunk, rampFrames)
            var startG = currentGain
            let endG: Float = chunk >= rampFrames
                ? targetGain
                : currentGain + (targetGain - currentGain) * (Float(rampCount) / Float(rampFrames))
            var rampEnd = endG
            vDSP_vgen(&startG, &rampEnd, rampBuffer, 1, vDSP_Length(rampCount))
            vDSP_vmul(buffer, 1, rampBuffer, 1, buffer, 1, vDSP_Length(rampCount))
            if chunk > rampCount {
                var holdG = endG
                vDSP_vsmul(
                    buffer.advanced(by: rampCount), 1,
                    &holdG,
                    buffer.advanced(by: rampCount), 1,
                    vDSP_Length(chunk - rampCount)
                )
            }
            currentGain = endG
        } else {
            currentGain = targetGain
            if abs(currentGain - 1.0) > 1e-6 {
                var g = currentGain
                vDSP_vsmul(buffer, 1, &g, buffer, 1, vDSP_Length(chunk))
            }
        }
    }

    @inline(__always)
    private func applySmoothedGainAllChannels(
        channels: UnsafePointer<UnsafeMutablePointer<Float>>,
        channelCount: Int,
        offset: Int,
        chunk: Int,
        currentGain: inout Float,
        targetGain: Float,
        rampBuffer: UnsafeMutablePointer<Float>
    ) {
        if abs(currentGain - targetGain) > 1e-6 {
            let rampCount = min(chunk, rampFrames)
            var startG = currentGain
            let endG: Float = chunk >= rampFrames
                ? targetGain
                : currentGain + (targetGain - currentGain) * (Float(rampCount) / Float(rampFrames))
            var rampEnd = endG
            vDSP_vgen(&startG, &rampEnd, rampBuffer, 1, vDSP_Length(rampCount))

            for c in 0..<channelCount {
                let ptr = channels[c].advanced(by: offset)
                vDSP_vmul(ptr, 1, rampBuffer, 1, ptr, 1, vDSP_Length(rampCount))
                if chunk > rampCount {
                    var holdG = endG
                    vDSP_vsmul(
                        ptr.advanced(by: rampCount), 1,
                        &holdG,
                        ptr.advanced(by: rampCount), 1,
                        vDSP_Length(chunk - rampCount)
                    )
                }
            }
            currentGain = endG
        } else {
            currentGain = targetGain
            if abs(currentGain - 1.0) > 1e-6 {
                var g = currentGain
                let n = vDSP_Length(chunk)
                for c in 0..<channelCount {
                    let ptr = channels[c].advanced(by: offset)
                    vDSP_vsmul(ptr, 1, &g, ptr, 1, n)
                }
            }
        }
    }

    @inline(__always)
    private func applyLinkedSafetyLimiter(
        channels: UnsafePointer<UnsafeMutablePointer<Float>>,
        channelCount: Int,
        offset: Int,
        chunk: Int
    ) -> Float {
        let threshold: Float = 1.0
        let n = vDSP_Length(chunk)

        var chunkMaxMag: Float = 0
        for c in 0..<channelCount {
            var chMax: Float = 0
            vDSP_maxmgv(channels[c].advanced(by: offset), 1, &chMax, n)
            if chMax > chunkMaxMag {
                chunkMaxMag = chMax
            }
        }

        // Transparent fast path: zero work & bit-exact when envelope is at unity and signal <= 0 dBFS.
        if limiterEnvGain >= 0.999999 && chunkMaxMag <= threshold {
            limiterEnvGain = 1.0
            return 1.0
        }

        var env = limiterEnvGain
        let relCoeff = limiterReleaseCoeff
        var minEnv: Float = 1.0

        for i in 0..<chunk {
            let idx = offset + i
            var linkedPeak: Float = 0
            for c in 0..<channelCount {
                let mag = abs(channels[c][idx])
                if mag > linkedPeak {
                    linkedPeak = mag
                }
            }

            let targetGain: Float = linkedPeak > threshold ? (threshold / linkedPeak) : 1.0
            if targetGain < env {
                env = targetGain
            } else {
                env = env + relCoeff * (targetGain - env)
                if env > 0.999999 && targetGain >= 1.0 {
                    env = 1.0
                }
            }

            var appliedGain = env
            if linkedPeak * appliedGain > threshold {
                appliedGain = nextafterf(threshold / linkedPeak, 0.0)
            }
            if appliedGain < minEnv {
                minEnv = appliedGain
            }

            if appliedGain < 1.0 {
                for c in 0..<channelCount {
                    channels[c][idx] *= appliedGain
                }
            }
        }

        limiterEnvGain = env
        return minEnv
    }
}

/// Real-time per-instance `AUAudioUnit` effect hosting `StereoWidthDSPKernel` inline inside `AVAudioEngine`.
nonisolated final class StereoWidthAudioUnit: AUAudioUnit, @unchecked Sendable {
    static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: 0x73776964, // 'swid'
        componentManufacturer: 0x50414D50, // 'PAMP'
        componentFlags: AudioComponentFlags.sandboxSafe.rawValue,
        componentFlagsMask: 0
    )

    private static let registrationOnce: Void = {
        AUAudioUnit.registerSubclass(
            StereoWidthAudioUnit.self,
            as: componentDescription,
            name: "PowerampMac: Stereo Width M/S DSP",
            version: 1
        )
    }()

    static func ensureRegistered() {
        _ = registrationOnce
    }

    private let kernel = StereoWidthDSPKernel()
    private let dspState = StereoWidthDSPState()
    private var inputBus: AUAudioUnitBus!
    private var outputBus: AUAudioUnitBus!
    private var inputBusArray: AUAudioUnitBusArray!
    private var outputBusArray: AUAudioUnitBusArray!

    // Contiguous pre-allocated non-interleaved pull scratch slab (maxChannels * maxFrames) + pointer table.
    private let pullScratchSlab: UnsafeMutablePointer<Float>
    private let channelPtrTable: UnsafeMutablePointer<UnsafeMutablePointer<Float>>

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        let slabCount = StereoWidthDSPKernel.maxChannels * StereoWidthDSPKernel.maxFrames
        pullScratchSlab = .allocate(capacity: slabCount)
        pullScratchSlab.initialize(repeating: 0, count: slabCount)

        channelPtrTable = .allocate(capacity: StereoWidthDSPKernel.maxChannels)
        channelPtrTable.initialize(repeating: pullScratchSlab, count: StereoWidthDSPKernel.maxChannels)

        try super.init(componentDescription: componentDescription, options: options)

        let defaultFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        inputBus = try AUAudioUnitBus(format: defaultFormat)
        outputBus = try AUAudioUnitBus(format: defaultFormat)
        inputBus.maximumChannelCount = AVAudioChannelCount(StereoWidthDSPKernel.maxChannels)
        outputBus.maximumChannelCount = AVAudioChannelCount(StereoWidthDSPKernel.maxChannels)

        inputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        outputBusArray = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])

        maximumFramesToRender = UInt32(StereoWidthDSPKernel.maxFrames)
    }

    deinit {
        let slabCount = StereoWidthDSPKernel.maxChannels * StereoWidthDSPKernel.maxFrames
        channelPtrTable.deinitialize(count: StereoWidthDSPKernel.maxChannels)
        channelPtrTable.deallocate()

        pullScratchSlab.deinitialize(count: slabCount)
        pullScratchSlab.deallocate()
    }

    override var inputBusses: AUAudioUnitBusArray { inputBusArray }
    override var outputBusses: AUAudioUnitBusArray { outputBusArray }
    override var canProcessInPlace: Bool { true }

    override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        kernel.configure(sampleRate: outputBus.format.sampleRate)
        let targets = dspState.loadTargets()
        let reverbTargets = dspState.loadReverbTargets()
        kernel.peqKernel.snapToState(dspState.peq)
        dspState.syncLinearPhaseEQ(into: kernel.linearPhaseEQKernel)
        kernel.snapEQPhaseMode(dspState.loadEQPhaseMode())
        dspState.iso226.recomputeForSampleRate(outputBus.format.sampleRate)
        kernel.iso226Kernel.snapToState(dspState.iso226)
        kernel.snapToTargets(
            preamp: targets.preamp,
            mid: targets.mid,
            side: targets.side,
            masterVolume: targets.masterVolume,
            balance: targets.balance,
            monoEnabled: targets.monoEnabled,
            reverbParameters: reverbTargets.parameters,
            reverbEnabled: reverbTargets.enabled,
            reverbFlushCounter: reverbTargets.flushCounter
        )
        kernel.syncFadeCommand(from: dspState)
    }

    override func deallocateRenderResources() {
        super.deallocateRenderResources()
        kernel.reset()
    }

    // MARK: - Lock-Free Per-Instance Parameter & Telemetry API

    func updateStereoWidth(sliderValue: Double, bypassed: Bool) {
        dspState.updateStereoWidth(sliderValue: sliderValue, bypassed: bypassed)
    }

    func updatePreampGain(_ linearGain: Float) {
        dspState.updatePreampGain(linearGain)
    }

    func updateMasterVolume(_ volume: Float) {
        dspState.updateMasterVolume(volume)
    }

    func updateBalance(_ balance: Float) {
        dspState.updateBalance(balance)
    }

    func updateMonoEnabled(_ enabled: Bool) {
        dspState.updateMonoEnabled(enabled)
    }

    func readTelemetry() -> (correlation: Float, activeSignal: Bool) {
        dspState.readTelemetry()
    }

    func readLiveSideMidDB() -> Float {
        dspState.readLiveSideMidDB()
    }

    func readLimiterGainReductionDB() -> Float {
        dspState.readLimiterGainReductionDB()
    }

    func updateReverb(parameters: ReverbParameters, enabled: Bool) {
        dspState.updateReverb(parameters: parameters, enabled: enabled)
    }

    func flushReverbTank() {
        dspState.requestReverbFlush()
    }

    func updatePEQ(parameters: PEQParameters) {
        dspState.updatePEQ(parameters: parameters)
    }

    func updateEQPhaseMode(_ mode: EQPhaseMode) {
        dspState.updateEQPhaseMode(mode)
    }

    func updateLinearPhaseEQ(parameters: PEQParameters, enabled: Bool) {
        dspState.updateLinearPhaseEQ(
            parameters: parameters,
            sampleRate: kernel.activeSampleRate,
            enabled: enabled
        )
    }

    @discardableResult
    func updateISO226(
        settings: ISO226LoudnessSettings,
        appVolDB: Double,
        sysVolDB: Double,
        sysVolAvailable: Bool = false,
        sysVolDeviceName: String = "Fixed / Unavailable",
        rgDeltaDB: Double,
        force: Bool = false
    ) -> ISO226Readout {
        dspState.iso226.update(
            settings: settings,
            sampleRate: kernel.activeSampleRate,
            appVolDB: appVolDB,
            sysVolDB: sysVolDB,
            sysVolAvailable: sysVolAvailable,
            sysVolDeviceName: sysVolDeviceName,
            rgDeltaDB: rgDeltaDB,
            force: force
        )
    }

    func updateISO226Snapshot(_ snapshot: ISO226Snapshot) {
        dspState.iso226.publishSnapshot(snapshot)
    }

    func readISO226Readout() -> ISO226Readout {
        dspState.iso226.currentReadout
    }

    // MARK: - Lock-Free Fade Envelope & Crossfade Overlap API

    var activeSampleRate: Double {
        kernel.activeSampleRate
    }

    var isCrossfadeActive: Bool {
        kernel.crossfadeOverlap.isActive
    }

    var currentFadeGain: Float {
        dspState.readCurrentFadeGain()
    }

    func scheduleFade(to targetGain: Float, durationSeconds: Double, from explicitStartGain: Float? = nil) {
        let sr = max(8_000.0, outputBus?.format.sampleRate ?? kernel.activeSampleRate)
        let frames = max(0, Int((max(0.0, durationSeconds) * sr).rounded()))
        dspState.scheduleFade(to: targetGain, durationFrames: frames, from: explicitStartGain)
    }

    func snapFadeGain(to gain: Float) {
        dspState.snapFadeGain(to: gain)
    }

    @discardableResult
    func armCrossfade(
        from file: AVAudioFile,
        startFrame: AVAudioFramePosition,
        maxFrameCount: Int,
        outgoingPreampGain: Float,
        curve: CrossfadeCurve
    ) -> Int {
        kernel.crossfadeOverlap.loadAndArm(
            from: file,
            startFrame: startFrame,
            maxFrameCount: maxFrameCount,
            outgoingPreampGain: outgoingPreampGain,
            curve: curve
        )
    }

    @discardableResult
    func armRawStereoCrossfade(
        left: [Float],
        right: [Float],
        outgoingPreampGain: Float,
        curve: CrossfadeCurve
    ) -> Int {
        kernel.crossfadeOverlap.loadRawStereoAndArm(
            left: left,
            right: right,
            outgoingPreampGain: outgoingPreampGain,
            curve: curve
        )
    }

    func updateCrossfadeOutgoingGain(_ gain: Float) {
        kernel.crossfadeOverlap.updateOutgoingPreampGain(gain)
    }

    func cancelCrossfade() {
        kernel.crossfadeOverlap.cancel()
    }

    /// Direct kernel sync for tests exercising `StereoWidthAudioUnit` render blocks.
    func syncFadeCommandNow() {
        kernel.syncFadeCommand(from: dspState)
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        let kernel = self.kernel
        let dspState = self.dspState
        let scratchSlab = self.pullScratchSlab
        let channelPtrs = self.channelPtrTable
        let maxFrames = StereoWidthDSPKernel.maxFrames
        let maxChannels = StereoWidthDSPKernel.maxChannels

        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pullInput = pullInputBlock else {
                return kAudioUnitErr_NoConnection
            }

            let frames = Int(frameCount)
            guard frames > 0 else { return noErr }

            let abl = UnsafeMutableAudioBufferListPointer(outputData)
            let channelCount = min(abl.count, maxChannels)
            guard channelCount >= 1 else { return kAudioUnitErr_InvalidParameter }

            // Point any nil mData buffers to pre-allocated per-instance scratch memory.
            let clampedByteSize = UInt32(min(frames, maxFrames) * MemoryLayout<Float>.size)
            for c in 0..<channelCount {
                if abl[c].mData == nil {
                    abl[c].mData = UnsafeMutableRawPointer(scratchSlab.advanced(by: c * maxFrames))
                    abl[c].mDataByteSize = clampedByteSize
                }
            }

            var pullFlags = AudioUnitRenderActionFlags()
            let pullStatus = pullInput(&pullFlags, timestamp, frameCount, 0, outputData)
            guard pullStatus == noErr else {
                return pullStatus
            }

            for c in 0..<channelCount {
                guard let raw = abl[c].mData else { return noErr }
                channelPtrs[c] = raw.assumingMemoryBound(to: Float.self)
            }

            let targets = dspState.loadTargets()
            let reverbTargets = dspState.loadReverbTargets()
            let eqPhaseMode = dspState.loadEQPhaseMode()
            dspState.syncPEQ(into: kernel.peqKernel)
            dspState.syncLinearPhaseEQ(into: kernel.linearPhaseEQKernel)
            dspState.syncISO226(into: kernel.iso226Kernel)
            kernel.syncFadeCommand(from: dspState)
            let telemetry = kernel.processInPlace(
                channels: channelPtrs,
                channelCount: channelCount,
                frameCount: frames,
                targetPreampGain: targets.preamp,
                targetMidGain: targets.mid,
                targetSideGain: targets.side,
                targetMasterVolume: targets.masterVolume,
                targetBalance: targets.balance,
                targetMonoEnabled: targets.monoEnabled,
                reverbParameters: reverbTargets.parameters,
                reverbEnabled: reverbTargets.enabled,
                reverbFlushCounter: reverbTargets.flushCounter,
                eqPhaseMode: eqPhaseMode
            )
            dspState.storeCurrentFadeGain(kernel.currentEnvelopeFadeGain)
            dspState.storeTelemetry(
                correlation: telemetry.correlation,
                activeSignal: telemetry.activeSignal,
                limiterMinGain: telemetry.limiterMinGain,
                sideMidDB: telemetry.activeSignal ? kernel.liveSideMidDB : 0.0
            )

            return noErr
        }
    }
}
