//
//  DattorroPlateReverbDSP.swift
//  PowerampMac
//

import Foundation
import Synchronization

/// 7 normalized (0.0...1.0) Poweramp-matched plate reverb controls.
nonisolated struct ReverbParameters: Codable, Equatable, Sendable {
    var damp: Double
    var filter: Double
    var fade: Double
    var preDelay: Double
    var preDelayMix: Double
    var size: Double
    var mix: Double

    static let dailyDepth = ReverbParameters(
        damp: 0.41,
        filter: 0.70,
        fade: 0.50,
        preDelay: 0.12,
        preDelayMix: 0.43,
        size: 0.24,
        mix: 0.45
    )

    static let maxSeparation = ReverbParameters(
        damp: 0.80,
        filter: 0.60,
        fade: 0.32,
        preDelay: 0.50,
        preDelayMix: 0.55,
        size: 0.90,
        mix: 0.23
    )

    static func clamp01(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(1.0, max(0.0, value))
    }

    func sanitized() -> ReverbParameters {
        ReverbParameters(
            damp: Self.clamp01(damp),
            filter: Self.clamp01(filter),
            fade: Self.clamp01(fade),
            preDelay: Self.clamp01(preDelay),
            preDelayMix: Self.clamp01(preDelayMix),
            size: Self.clamp01(size),
            mix: Self.clamp01(mix)
        )
    }

    func approximatelyEquals(_ other: ReverbParameters, tolerance: Double = 1e-4) -> Bool {
        abs(damp - other.damp) <= tolerance &&
        abs(filter - other.filter) <= tolerance &&
        abs(fade - other.fade) <= tolerance &&
        abs(preDelay - other.preDelay) <= tolerance &&
        abs(preDelayMix - other.preDelayMix) <= tolerance &&
        abs(size - other.size) <= tolerance &&
        abs(mix - other.mix) <= tolerance
    }
}

nonisolated struct ReverbPreset: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var parameters: ReverbParameters
    let isBuiltIn: Bool

    static let dailyDepth = ReverbPreset(
        id: "builtin.daily-depth",
        name: "Daily Depth",
        parameters: .dailyDepth,
        isBuiltIn: true
    )

    static let maxSeparation = ReverbPreset(
        id: "builtin.max-separation",
        name: "Max Separation",
        parameters: .maxSeparation,
        isBuiltIn: true
    )

    static let builtInPresets: [ReverbPreset] = [.dailyDepth, .maxSeparation]
}

/// Lightweight local persistence for reverb knob state and user presets (no SwiftData changes).
nonisolated final class ReverbPresetStore: @unchecked Sendable {
    private enum Keys {
        static let enabled = "PowerampMac.reverbEnabled"
        static let parameters = "PowerampMac.reverbParameters"
        static let selectedPresetID = "PowerampMac.reverbSelectedPresetID"
        static let customPresets = "PowerampMac.reverbCustomPresets"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadState() -> (enabled: Bool, parameters: ReverbParameters, selectedPresetID: String?, customPresets: [ReverbPreset]) {
        let enabled: Bool = if defaults.object(forKey: Keys.enabled) != nil {
            defaults.bool(forKey: Keys.enabled)
        } else {
            false
        }

        let parameters: ReverbParameters = if let data = defaults.data(forKey: Keys.parameters),
                                              let decoded = try? JSONDecoder().decode(ReverbParameters.self, from: data) {
            decoded.sanitized()
        } else {
            .dailyDepth
        }

        let selectedID = defaults.string(forKey: Keys.selectedPresetID) ?? ReverbPreset.dailyDepth.id

        let customPresets: [ReverbPreset] = if let data = defaults.data(forKey: Keys.customPresets),
                                               let decoded = try? JSONDecoder().decode([ReverbPreset].self, from: data) {
            decoded.map {
                ReverbPreset(id: $0.id, name: $0.name, parameters: $0.parameters.sanitized(), isBuiltIn: false)
            }
        } else {
            []
        }

        return (enabled, parameters, selectedID, customPresets)
    }

    func saveEnabled(_ enabled: Bool) {
        defaults.set(enabled, forKey: Keys.enabled)
    }

    func saveParameters(_ parameters: ReverbParameters) {
        if let data = try? JSONEncoder().encode(parameters.sanitized()) {
            defaults.set(data, forKey: Keys.parameters)
        }
    }

    func saveSelectedPresetID(_ id: String?) {
        if let id {
            defaults.set(id, forKey: Keys.selectedPresetID)
        } else {
            defaults.removeObject(forKey: Keys.selectedPresetID)
        }
    }

    func saveCustomPresets(_ presets: [ReverbPreset]) {
        let sanitized = presets.filter { !$0.isBuiltIn }.map {
            ReverbPreset(id: $0.id, name: $0.name, parameters: $0.parameters.sanitized(), isBuiltIn: false)
        }
        if let data = try? JSONEncoder().encode(sanitized) {
            defaults.set(data, forKey: Keys.customPresets)
        }
    }

    func clearCustomPresets() {
        defaults.removeObject(forKey: Keys.customPresets)
    }
}

/// Lock-free atomic state for reverb parameters and click-free tank flush requests.
nonisolated final class ReverbDSPState: @unchecked Sendable {
    private let targetDamp = Atomic<Double>(ReverbParameters.dailyDepth.damp)
    private let targetFilter = Atomic<Double>(ReverbParameters.dailyDepth.filter)
    private let targetFade = Atomic<Double>(ReverbParameters.dailyDepth.fade)
    private let targetPreDelay = Atomic<Double>(ReverbParameters.dailyDepth.preDelay)
    private let targetPreDelayMix = Atomic<Double>(ReverbParameters.dailyDepth.preDelayMix)
    private let targetSize = Atomic<Double>(ReverbParameters.dailyDepth.size)
    private let targetMix = Atomic<Double>(ReverbParameters.dailyDepth.mix)
    private let targetEnabled = Atomic<Bool>(false)
    private let flushCounter = Atomic<UInt64>(0)

    init() {}

    func update(parameters: ReverbParameters, enabled: Bool) {
        let p = parameters.sanitized()
        targetDamp.store(p.damp, ordering: .relaxed)
        targetFilter.store(p.filter, ordering: .relaxed)
        targetFade.store(p.fade, ordering: .relaxed)
        targetPreDelay.store(p.preDelay, ordering: .relaxed)
        targetPreDelayMix.store(p.preDelayMix, ordering: .relaxed)
        targetSize.store(p.size, ordering: .relaxed)
        targetMix.store(p.mix, ordering: .relaxed)
        targetEnabled.store(enabled, ordering: .relaxed)
    }

    func requestFlush() {
        flushCounter.wrappingAdd(1, ordering: .releasing)
    }

    func loadTargets() -> (parameters: ReverbParameters, enabled: Bool, flushCounter: UInt64) {
        let params = ReverbParameters(
            damp: targetDamp.load(ordering: .relaxed),
            filter: targetFilter.load(ordering: .relaxed),
            fade: targetFade.load(ordering: .relaxed),
            preDelay: targetPreDelay.load(ordering: .relaxed),
            preDelayMix: targetPreDelayMix.load(ordering: .relaxed),
            size: targetSize.load(ordering: .relaxed),
            mix: targetMix.load(ordering: .relaxed)
        )
        return (
            params,
            targetEnabled.load(ordering: .relaxed),
            flushCounter.load(ordering: .acquiring)
        )
    }
}

/// Zero-allocation 64-bit circular delay line with power-of-two masking and linear/cubic interpolation.
nonisolated private struct DoubleDelayLine {
    let buffer: UnsafeMutablePointer<Double>
    let capacity: Int
    let mask: Int
    var writeIndex: Int = 0

    init(minimumCapacity: Int) {
        var pow2 = 64
        while pow2 < max(64, minimumCapacity) {
            pow2 <<= 1
        }
        self.capacity = pow2
        self.mask = pow2 - 1
        self.buffer = .allocate(capacity: pow2)
        self.buffer.initialize(repeating: 0.0, count: pow2)
    }

    func deallocate() {
        buffer.deinitialize(count: capacity)
        buffer.deallocate()
    }

    mutating func clear() {
        buffer.update(repeating: 0.0, count: capacity)
        writeIndex = 0
    }

    /// Writes `sample` at current `writeIndex` without advancing (for 0-capable pre-delay).
    @inline(__always)
    mutating func writeCurrent(_ sample: Double) {
        buffer[writeIndex] = sample
    }

    @inline(__always)
    mutating func advance() {
        writeIndex = (writeIndex + 1) & mask
    }

    /// Writes `sample` at `writeIndex` and advances `writeIndex` by 1.
    @inline(__always)
    mutating func push(_ sample: Double) {
        buffer[writeIndex] = sample
        writeIndex = (writeIndex + 1) & mask
    }

    /// Reads at `delaySamples` behind `writeIndex` using strictly passive linear interpolation.
    @inline(__always)
    func readLinear(delaySamples: Double) -> Double {
        let clamped = max(0.0, min(Double(capacity - 3), delaySamples))
        let i0 = Int(clamped)
        let frac = clamped - Double(i0)
        let idx0 = (writeIndex - i0) & mask
        let idx1 = (writeIndex - i0 - 1) & mask
        let y0 = buffer[idx0]
        let y1 = buffer[idx1]
        return y0 + frac * (y1 - y0)
    }

    /// Reads at `delaySamples` (>= 1.0) behind `writeIndex` using 4-point Catmull-Rom cubic interpolation.
    @inline(__always)
    func readCubic(delaySamples: Double) -> Double {
        let clamped = max(1.0, min(Double(capacity - 4), delaySamples))
        let i1 = Int(clamped)
        let f = clamped - Double(i1)
        let ym1 = buffer[(writeIndex - (i1 - 1)) & mask]
        let y0 = buffer[(writeIndex - i1) & mask]
        let y1 = buffer[(writeIndex - (i1 + 1)) & mask]
        let y2 = buffer[(writeIndex - (i1 + 2)) & mask]

        let c0 = y0
        let c1 = 0.5 * (y1 - ym1)
        let c2 = ym1 - 2.5 * y0 + 2.0 * y1 - 0.5 * y2
        let c3 = 0.5 * (y2 - ym1) + 1.5 * (y0 - y1)
        return ((c3 * f + c2) * f + c1) * f + c0
    }
}

/// 64-bit Double-precision True-Stereo Jon Dattorro (1997) Plate Reverb DSP Kernel.
/// - Reference clock: 29,761 Hz, EXCURSION = 16, input diffusion = 0.750 / 0.625, decay diffusion = 0.70 / 0.50.
/// - True-stereo input path (independent L/R pre-delay, bandwidth filter, and 4-stage input diffusers) — zero mono-summing.
/// - All buffers pre-allocated up to 384 kHz; zero heap allocations, locks, or CoW inside render.
nonisolated final class DattorroPlateReverbKernel: @unchecked Sendable {
    static let referenceSampleRate: Double = 29_761.0
    static let maxSupportedSampleRate: Double = 384_000.0
    static let referenceExcursion: Double = 16.0
    static let maxPreDelaySeconds: Double = 0.120
    static let minSizeFactor: Double = 0.40
    static let maxSizeFactor: Double = 1.35

    static let inputDiffusion1: Double = 0.750
    static let inputDiffusion2: Double = 0.625
    static let decayDiffusion1: Double = 0.70
    static let decayDiffusion2: Double = 0.50

    // Reference delay lengths at 29,761 Hz
    private static let inApLengths: (Double, Double, Double, Double) = (142.0, 107.0, 379.0, 277.0)

    // Branch 0 (Right) & Branch 1 (Left) Dattorro 1997 tank lengths at 29,761 Hz
    private static let tank0Lengths: (ap1: Double, d1: Double, ap2: Double, d2: Double) = (672.0, 4453.0, 1800.0, 3720.0)
    private static let tank1Lengths: (ap1: Double, d1: Double, ap2: Double, d2: Double) = (908.0, 4217.0, 2656.0, 3163.0)

    // Pre-delay lines (true-stereo L/R)
    private var preDelayL: DoubleDelayLine
    private var preDelayR: DoubleDelayLine

    // Input diffusion cascades (independent L/R — NO mono-summing)
    private var inApL1: DoubleDelayLine
    private var inApL2: DoubleDelayLine
    private var inApL3: DoubleDelayLine
    private var inApL4: DoubleDelayLine

    private var inApR1: DoubleDelayLine
    private var inApR2: DoubleDelayLine
    private var inApR3: DoubleDelayLine
    private var inApR4: DoubleDelayLine

    // Cross-coupled figure-8 tank branches
    private var tank0Ap1: DoubleDelayLine
    private var tank0D1: DoubleDelayLine
    private var tank0Ap2: DoubleDelayLine
    private var tank0D2: DoubleDelayLine

    private var tank1Ap1: DoubleDelayLine
    private var tank1D1: DoubleDelayLine
    private var tank1Ap2: DoubleDelayLine
    private var tank1D2: DoubleDelayLine

    // One-pole filter states (64-bit Double)
    private var bwStateL: Double = 0.0
    private var bwStateR: Double = 0.0
    private var dampState0: Double = 0.0
    private var dampState1: Double = 0.0

    // Sample-rate & modulation state
    private var sampleRate: Double = 48_000.0
    private var rateScale: Double = 48_000.0 / 29_761.0
    private var excursionScaled: Double = 16.0 * (48_000.0 / 29_761.0)
    private var inApLen1: Double = 1.0
    private var inApLen2: Double = 1.0
    private var inApLen3: Double = 1.0
    private var inApLen4: Double = 1.0
    private var lfoPhase: Double = 0.0
    private var lfoPhaseIncrement: Double = 0.85 / 48_000.0
    private var lfoSin: Double = 0.0
    private var lfoCos: Double = 1.0
    private var lfoSinInc: Double = 0.0
    private var lfoCosInc: Double = 1.0

    // Cached transcendental coefficients (invalidated via .nan on configure)
    private var lastBwFilter: Double = .nan
    private var cachedBwPole: Double = 0.0
    private var lastFadeVal: Double = .nan
    private var cachedDecay: Double = 0.0
    private var lastDampVal: Double = .nan
    private var cachedDampPole: Double = 0.0
    private var lastMixVal: Double = .nan
    private var cachedDryGain: Double = 1.0
    private var cachedWetMixGain: Double = 0.0

    // Parameter smoothing state
    private var currentDamp: Double = ReverbParameters.dailyDepth.damp
    private var currentFilter: Double = ReverbParameters.dailyDepth.filter
    private var currentFade: Double = ReverbParameters.dailyDepth.fade
    private var currentPreDelay: Double = ReverbParameters.dailyDepth.preDelay
    private var currentPreDelayMix: Double = ReverbParameters.dailyDepth.preDelayMix
    private var currentSize: Double = ReverbParameters.dailyDepth.size
    private var currentMix: Double = 0.0

    private var fastSmoothCoeff: Double = 1.0 - exp(-1.0 / (0.005 * 48_000.0))
    private var delaySmoothCoeff: Double = 1.0 - exp(-1.0 / (0.020 * 48_000.0))

    // Lock-free click-free tank flush state
    private var lastObservedFlushCounter: UInt64 = 0
    private var flushTotalSamples: Int = 192 // ~4 ms @ 48 kHz
    private var flushRemainingSamples: Int = 0
    private var isTankDirty: Bool = false

    init() {
        let maxRateScale = Self.maxSupportedSampleRate / Self.referenceSampleRate
        let maxExcursion = ceil(Self.referenceExcursion * maxRateScale)
        let pad = 32

        let preDelayCap = Int(ceil(Self.maxPreDelaySeconds * Self.maxSupportedSampleRate)) + pad
        preDelayL = DoubleDelayLine(minimumCapacity: preDelayCap)
        preDelayR = DoubleDelayLine(minimumCapacity: preDelayCap)

        func inCap(_ refLen: Double) -> Int {
            Int(ceil(refLen * maxRateScale)) + pad
        }
        inApL1 = DoubleDelayLine(minimumCapacity: inCap(Self.inApLengths.0))
        inApL2 = DoubleDelayLine(minimumCapacity: inCap(Self.inApLengths.1))
        inApL3 = DoubleDelayLine(minimumCapacity: inCap(Self.inApLengths.2))
        inApL4 = DoubleDelayLine(minimumCapacity: inCap(Self.inApLengths.3))

        inApR1 = DoubleDelayLine(minimumCapacity: inCap(Self.inApLengths.0))
        inApR2 = DoubleDelayLine(minimumCapacity: inCap(Self.inApLengths.1))
        inApR3 = DoubleDelayLine(minimumCapacity: inCap(Self.inApLengths.2))
        inApR4 = DoubleDelayLine(minimumCapacity: inCap(Self.inApLengths.3))

        func tankCap(_ refLen: Double) -> Int {
            Int(ceil(refLen * maxRateScale * Self.maxSizeFactor + maxExcursion)) + pad
        }
        tank0Ap1 = DoubleDelayLine(minimumCapacity: tankCap(Self.tank0Lengths.ap1))
        tank0D1 = DoubleDelayLine(minimumCapacity: tankCap(Self.tank0Lengths.d1))
        tank0Ap2 = DoubleDelayLine(minimumCapacity: tankCap(Self.tank0Lengths.ap2))
        tank0D2 = DoubleDelayLine(minimumCapacity: tankCap(Self.tank0Lengths.d2))

        tank1Ap1 = DoubleDelayLine(minimumCapacity: tankCap(Self.tank1Lengths.ap1))
        tank1D1 = DoubleDelayLine(minimumCapacity: tankCap(Self.tank1Lengths.d1))
        tank1Ap2 = DoubleDelayLine(minimumCapacity: tankCap(Self.tank1Lengths.ap2))
        tank1D2 = DoubleDelayLine(minimumCapacity: tankCap(Self.tank1Lengths.d2))

        configure(sampleRate: 48_000.0)
    }

    deinit {
        preDelayL.deallocate()
        preDelayR.deallocate()

        inApL1.deallocate()
        inApL2.deallocate()
        inApL3.deallocate()
        inApL4.deallocate()

        inApR1.deallocate()
        inApR2.deallocate()
        inApR3.deallocate()
        inApR4.deallocate()

        tank0Ap1.deallocate()
        tank0D1.deallocate()
        tank0Ap2.deallocate()
        tank0D2.deallocate()

        tank1Ap1.deallocate()
        tank1D1.deallocate()
        tank1Ap2.deallocate()
        tank1D2.deallocate()
    }

    func configure(sampleRate: Double) {
        let clampedSR = (sampleRate.isFinite && sampleRate > 0)
            ? min(Self.maxSupportedSampleRate, max(8_000.0, sampleRate))
            : 48_000.0
        let rateChanged = abs(clampedSR - self.sampleRate) > 1.0

        self.sampleRate = clampedSR
        self.rateScale = clampedSR / Self.referenceSampleRate
        self.excursionScaled = Self.referenceExcursion * self.rateScale
        self.inApLen1 = max(1.0, (Self.inApLengths.0 * self.rateScale).rounded())
        self.inApLen2 = max(1.0, (Self.inApLengths.1 * self.rateScale).rounded())
        self.inApLen3 = max(1.0, (Self.inApLengths.2 * self.rateScale).rounded())
        self.inApLen4 = max(1.0, (Self.inApLengths.3 * self.rateScale).rounded())
        self.lfoPhaseIncrement = 0.85 / clampedSR
        let incAngle = 2.0 * .pi * self.lfoPhaseIncrement
        self.lfoSinInc = sin(incAngle)
        self.lfoCosInc = cos(incAngle)
        self.lastBwFilter = .nan
        self.lastFadeVal = .nan
        self.lastDampVal = .nan
        self.lastMixVal = .nan
        self.fastSmoothCoeff = 1.0 - exp(-1.0 / (0.005 * clampedSR))
        self.delaySmoothCoeff = 1.0 - exp(-1.0 / (0.020 * clampedSR))
        self.flushTotalSamples = max(32, min(2048, Int((0.004 * clampedSR).rounded())))

        if rateChanged {
            clearAllBuffersAndFilters()
        }
    }

    func snapToTargets(parameters: ReverbParameters, enabled: Bool, flushCounter: UInt64) {
        let p = parameters.sanitized()
        currentDamp = p.damp
        currentFilter = p.filter
        currentFade = p.fade
        currentPreDelay = p.preDelay
        currentPreDelayMix = p.preDelayMix
        currentSize = p.size
        currentMix = enabled ? p.mix : 0.0
        lastObservedFlushCounter = flushCounter
        flushRemainingSamples = 0
    }

    func clearAllBuffersAndFilters() {
        preDelayL.clear()
        preDelayR.clear()

        inApL1.clear()
        inApL2.clear()
        inApL3.clear()
        inApL4.clear()

        inApR1.clear()
        inApR2.clear()
        inApR3.clear()
        inApR4.clear()

        tank0Ap1.clear()
        tank0D1.clear()
        tank0Ap2.clear()
        tank0D2.clear()

        tank1Ap1.clear()
        tank1D1.clear()
        tank1Ap2.clear()
        tank1D2.clear()

        bwStateL = 0.0
        bwStateR = 0.0
        dampState0 = 0.0
        dampState1 = 0.0
        lfoPhase = 0.0
        lfoSin = 0.0
        lfoCos = 1.0
        flushRemainingSamples = 0
        isTankDirty = false
    }

    /// Processes stereo Float32 buffers in-place using 64-bit Double internal state.
    /// Zero heap allocations, zero locks, zero mono-summing.
    func processStereoInPlace(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        targetParameters: ReverbParameters,
        enabled: Bool,
        flushCounter: UInt64
    ) {
        guard prepareBlock(frameCount: frameCount, targetParameters: targetParameters, enabled: enabled, flushCounter: flushCounter) else {
            return
        }
        let targetMix = enabled ? targetParameters.mix : 0.0

        for i in 0..<frameCount {
            let dryL = Double(left[i])
            let dryR = Double(right[i])
            let (outL, outR) = stepSample(
                dryL: dryL,
                dryR: dryR,
                targetParameters: targetParameters,
                targetMix: targetMix
            )
            left[i] = outL.isFinite ? Float(outL) : left[i]
            right[i] = outR.isFinite ? Float(outR) : right[i]
        }
    }

    /// Processes a mono Float32 buffer in-place using the 64-bit plate kernel (downmixing wet L/R).
    func processMonoInPlace(
        mono: UnsafeMutablePointer<Float>,
        frameCount: Int,
        targetParameters: ReverbParameters,
        enabled: Bool,
        flushCounter: UInt64
    ) {
        guard prepareBlock(frameCount: frameCount, targetParameters: targetParameters, enabled: enabled, flushCounter: flushCounter) else {
            return
        }
        let targetMix = enabled ? targetParameters.mix : 0.0

        for i in 0..<frameCount {
            let dry = Double(mono[i])
            let (outL, outR) = stepSample(
                dryL: dry,
                dryR: dry,
                targetParameters: targetParameters,
                targetMix: targetMix
            )
            let mixed = 0.5 * (outL + outR)
            mono[i] = mixed.isFinite ? Float(mixed) : mono[i]
        }
    }

    // MARK: - Block Preparation & Per-Sample 64-Bit Step

    @inline(__always)
    private func prepareBlock(
        frameCount: Int,
        targetParameters: ReverbParameters,
        enabled: Bool,
        flushCounter: UInt64
    ) -> Bool {
        guard frameCount > 0 else { return false }

        if flushCounter != lastObservedFlushCounter {
            lastObservedFlushCounter = flushCounter
            flushRemainingSamples = isTankDirty ? flushTotalSamples : 0
        }

        let targetMix = enabled ? targetParameters.mix : 0.0

        // Fast bypass path: if disabled/zero-mix, completely smoothed down, and no flush in progress.
        if targetMix <= 1e-7 && currentMix <= 1e-7 && flushRemainingSamples == 0 {
            currentMix = 0.0
            if !enabled && isTankDirty {
                clearAllBuffersAndFilters()
            }
            return false
        }

        return true
    }

    @inline(__always)
    private func stepSample(
        dryL: Double,
        dryR: Double,
        targetParameters: ReverbParameters,
        targetMix: Double
    ) -> (Double, Double) {
        let rScale = rateScale

        let fastAlpha = fastSmoothCoeff
        let delayAlpha = delaySmoothCoeff

        // Smooth all 7 parameters to eliminate zipper noise & clicks
        currentDamp += fastAlpha * (targetParameters.damp - currentDamp)
        currentFilter += fastAlpha * (targetParameters.filter - currentFilter)
        currentFade += fastAlpha * (targetParameters.fade - currentFade)
        currentPreDelayMix += fastAlpha * (targetParameters.preDelayMix - currentPreDelayMix)
        currentMix += fastAlpha * (targetMix - currentMix)
        currentPreDelay += delayAlpha * (targetParameters.preDelay - currentPreDelay)
        currentSize += delayAlpha * (targetParameters.size - currentSize)

        let isFlushing = flushRemainingSamples > 0
        let flushGain = isFlushing
            ? Double(flushRemainingSamples) / Double(flushTotalSamples)
            : 1.0

        // While flushing the old tail, mute new excitation into the tank so the new track's
        // initial transients don't get erased when buffers are zeroed at the end of the fade-out.
        let exciteL = isFlushing ? 0.0 : dryL
        let exciteR = isFlushing ? 0.0 : dryR

        // 1. Independent True-Stereo Pre-Delay (0 ms ... 120 ms dynamically scaled)
        let preDelaySamples = currentPreDelay * Self.maxPreDelaySeconds * sampleRate
        preDelayL.writeCurrent(exciteL)
        preDelayR.writeCurrent(exciteR)
        let preL = preDelayL.readLinear(delaySamples: preDelaySamples)
        let preR = preDelayR.readLinear(delaySamples: preDelaySamples)
        preDelayL.advance()
        preDelayR.advance()

        // 2. Sample-Rate-Invariant Input Bandwidth Filter (Filter knob: 500 Hz ... 20 kHz)
        if !(abs(currentFilter - lastBwFilter) <= 1e-6) {
            let filterFc = 500.0 * pow(20_000.0 / 500.0, currentFilter)
            cachedBwPole = exp(-2.0 * .pi * min(filterFc, 0.45 * sampleRate) / sampleRate)
            lastBwFilter = currentFilter
        }
        let bwPole = cachedBwPole
        bwStateL = (1.0 - bwPole) * preL + bwPole * bwStateL
        bwStateR = (1.0 - bwPole) * preR + bwPole * bwStateR

        // 3. Independent Left & Right 4-Stage Input Diffusion Cascades (NO mono-summing!)
        let diffusedL = processInputDiffusersL(bwStateL, l1: inApLen1, l2: inApLen2, l3: inApLen3, l4: inApLen4)
        let diffusedR = processInputDiffusersR(bwStateR, l1: inApLen1, l2: inApLen2, l3: inApLen3, l4: inApLen4)

        // 4. Dynamic Size Scaling & Quadrature LFO Modulation (rotating complex oscillator)
        let sizeFactor = Self.minSizeFactor + (Self.maxSizeFactor - Self.minSizeFactor) * currentSize
        let tankScale = rScale * sizeFactor

        let curSin = lfoSin
        let curCos = lfoCos
        lfoPhase += lfoPhaseIncrement
        if lfoPhase >= 1.0 {
            lfoPhase -= 1.0
            let twoPiPhase = 2.0 * .pi * lfoPhase
            lfoSin = sin(twoPiPhase)
            lfoCos = cos(twoPiPhase)
        } else {
            lfoSin = curSin * lfoCosInc + curCos * lfoSinInc
            lfoCos = curCos * lfoCosInc - curSin * lfoSinInc
        }

        // Decay gain strictly < 1.0 for unconditional stability even at Fade = 1.0, Damp = 0.0
        if !(abs(currentFade - lastFadeVal) <= 1e-6) {
            cachedDecay = 0.15 + 0.81 * pow(currentFade, 0.75)
            lastFadeVal = currentFade
        }
        let decay = cachedDecay

        // Tank Damping LPF cutoff (Damp 0.0 = 18 kHz bright, 1.0 = 800 Hz dark)
        if !(abs(currentDamp - lastDampVal) <= 1e-6) {
            let dampFc = 18_000.0 * pow(800.0 / 18_000.0, currentDamp)
            cachedDampPole = exp(-2.0 * .pi * min(dampFc, 0.45 * sampleRate) / sampleRate)
            lastDampVal = currentDamp
        }
        let dampPole = cachedDampPole

        // Read cross-coupling tails from previous tick
        let d2Len0 = Self.tank0Lengths.d2 * tankScale
        let d2Len1 = Self.tank1Lengths.d2 * tankScale
        let tail0 = tank0D2.readLinear(delaySamples: d2Len0)
        let tail1 = tank1D2.readLinear(delaySamples: d2Len1)

        // Branch 1 (Left-driven primary branch)
        let branch1In = diffusedL + decay * tail0
        let ap1Len1 = max(1.0, Self.tank1Lengths.ap1 * tankScale + excursionScaled * curSin)
        let b1Ap1Out = processAllpassCubic(&tank1Ap1, input: branch1In, delaySamples: ap1Len1, coeff: -Self.decayDiffusion1)
        tank1D1.push(b1Ap1Out)
        let d1Len1 = Self.tank1Lengths.d1 * tankScale
        let b1D1Out = tank1D1.readLinear(delaySamples: d1Len1)
        dampState1 = (1.0 - dampPole) * b1D1Out + dampPole * dampState1
        let b1Damped = dampState1 * decay
        let ap2Len1 = Self.tank1Lengths.ap2 * tankScale
        let b1Ap2Out = processAllpassLinear(&tank1Ap2, input: b1Damped, delaySamples: ap2Len1, coeff: Self.decayDiffusion2)
        tank1D2.push(b1Ap2Out)

        // Branch 0 (Right-driven primary branch)
        let branch0In = diffusedR + decay * tail1
        let ap1Len0 = max(1.0, Self.tank0Lengths.ap1 * tankScale + excursionScaled * curCos)
        let b0Ap1Out = processAllpassCubic(&tank0Ap1, input: branch0In, delaySamples: ap1Len0, coeff: -Self.decayDiffusion1)
        tank0D1.push(b0Ap1Out)
        let d1Len0 = Self.tank0Lengths.d1 * tankScale
        let b0D1Out = tank0D1.readLinear(delaySamples: d1Len0)
        dampState0 = (1.0 - dampPole) * b0D1Out + dampPole * dampState0
        let b0Damped = dampState0 * decay
        let ap2Len0 = Self.tank0Lengths.ap2 * tankScale
        let b0Ap2Out = processAllpassLinear(&tank0Ap2, input: b0Damped, delaySamples: ap2Len0, coeff: Self.decayDiffusion2)
        tank0D2.push(b0Ap2Out)

        // 5. Dattorro 1997 Multi-Tap Stereo Output Matrix (scaled by active rate & size)
        var tankWetL = 0.0
        tankWetL += tank1D1.readLinear(delaySamples: 266.0 * tankScale)
        tankWetL += tank1D1.readLinear(delaySamples: 2974.0 * tankScale)
        tankWetL -= tank1Ap2.readLinear(delaySamples: 1913.0 * tankScale)
        tankWetL += tank1D2.readLinear(delaySamples: 1996.0 * tankScale)
        tankWetL -= tank0D1.readLinear(delaySamples: 1990.0 * tankScale)
        tankWetL -= tank0Ap2.readLinear(delaySamples: 187.0 * tankScale)
        tankWetL -= tank0D2.readLinear(delaySamples: 1066.0 * tankScale)

        var tankWetR = 0.0
        tankWetR += tank0D1.readLinear(delaySamples: 353.0 * tankScale)
        tankWetR += tank0D1.readLinear(delaySamples: 3627.0 * tankScale)
        tankWetR -= tank0Ap2.readLinear(delaySamples: 1228.0 * tankScale)
        tankWetR += tank0D2.readLinear(delaySamples: 2673.0 * tankScale)
        tankWetR -= tank1D1.readLinear(delaySamples: 2111.0 * tankScale)
        tankWetR -= tank1Ap2.readLinear(delaySamples: 335.0 * tankScale)
        tankWetR -= tank1D2.readLinear(delaySamples: 121.0 * tankScale)

        // Blend true-stereo pre-delayed early diffused reflections (diffusedL/R) with late tank tail
        let earlyGain = 0.45 * currentPreDelayMix
        let lateGain = 0.60 * (1.0 - 0.25 * currentPreDelayMix)
        let wetL = (tankWetL * lateGain + diffusedL * earlyGain) * flushGain
        let wetR = (tankWetR * lateGain + diffusedR * earlyGain) * flushGain

        // Constant-power Dry/Wet crossfade (preserves dry punch at low-mid Mix, 100% wet at Mix = 1.0)
        if !(abs(currentMix - lastMixVal) <= 1e-6) {
            let mixAngle = 0.5 * .pi * currentMix
            cachedDryGain = cos(mixAngle)
            cachedWetMixGain = sin(mixAngle)
            lastMixVal = currentMix
        }
        let outL = dryL * cachedDryGain + wetL * cachedWetMixGain
        let outR = dryR * cachedDryGain + wetR * cachedWetMixGain

        isTankDirty = true

        if isFlushing {
            flushRemainingSamples -= 1
            if flushRemainingSamples == 0 {
                clearAllBuffersAndFilters()
            }
        }

        return (outL, outR)
    }

    // MARK: - Private Allpass Helpers

    @inline(__always)
    private func processInputDiffusersL(_ x: Double, l1: Double, l2: Double, l3: Double, l4: Double) -> Double {
        let y1 = processAllpassLinear(&inApL1, input: x, delaySamples: l1, coeff: Self.inputDiffusion1)
        let y2 = processAllpassLinear(&inApL2, input: y1, delaySamples: l2, coeff: Self.inputDiffusion1)
        let y3 = processAllpassLinear(&inApL3, input: y2, delaySamples: l3, coeff: Self.inputDiffusion2)
        return processAllpassLinear(&inApL4, input: y3, delaySamples: l4, coeff: Self.inputDiffusion2)
    }

    @inline(__always)
    private func processInputDiffusersR(_ x: Double, l1: Double, l2: Double, l3: Double, l4: Double) -> Double {
        let y1 = processAllpassLinear(&inApR1, input: x, delaySamples: l1, coeff: Self.inputDiffusion1)
        let y2 = processAllpassLinear(&inApR2, input: y1, delaySamples: l2, coeff: Self.inputDiffusion1)
        let y3 = processAllpassLinear(&inApR3, input: y2, delaySamples: l3, coeff: Self.inputDiffusion2)
        return processAllpassLinear(&inApR4, input: y3, delaySamples: l4, coeff: Self.inputDiffusion2)
    }

    @inline(__always)
    private func processAllpassLinear(
        _ line: inout DoubleDelayLine,
        input: Double,
        delaySamples: Double,
        coeff: Double
    ) -> Double {
        let delayed = line.readLinear(delaySamples: max(1.0, delaySamples))
        var v = input - coeff * delayed
        if abs(v) < 1e-18 { v = 0.0 }
        line.push(v)
        return delayed + coeff * v
    }

    @inline(__always)
    private func processAllpassCubic(
        _ line: inout DoubleDelayLine,
        input: Double,
        delaySamples: Double,
        coeff: Double
    ) -> Double {
        let delayed = line.readCubic(delaySamples: max(1.0, delaySamples))
        var v = input - coeff * delayed
        if abs(v) < 1e-18 { v = 0.0 }
        line.push(v)
        return delayed + coeff * v
    }
}
