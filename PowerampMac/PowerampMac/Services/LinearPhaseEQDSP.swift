//
//  LinearPhaseEQDSP.swift
//  PowerampMac
//
//  Parallel 64-bit Double-precision Accelerate/vDSP Overlap-Add Linear-Phase FIR EQ Engine.
//  Runs alongside (and never modifies) the existing minimum-phase ParametricEQDSP engine.
//  Uses odd-length symmetric Type I FIR kernels (constant group delay = (N-1)/2 samples)
//  with lock-free generation-stamped double buffering for zero-allocation real-time render.
//

import Accelerate
import Foundation
import Synchronization

// MARK: - Mode Enum

nonisolated enum EQPhaseMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case minimumPhase
    case linearPhase

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .minimumPhase: "Minimum Phase"
        case .linearPhase: "Linear Phase"
        }
    }

    var shortName: String {
        switch self {
        case .minimumPhase: "MIN"
        case .linearPhase: "LIN"
        }
    }
}

// MARK: - Pure Testable FIR Kernel Designer

nonisolated struct LinearPhaseFIRKernelData: Sendable {
    let filterLength: Int
    let fftSize: Int
    let sampleRate: Double
    let groupDelaySamples: Int
    let preampLinear: Double
    let isBypassed: Bool
    let usesMidSide: Bool
    /// Causal symmetric Type I linear-phase FIR taps for Left (or Mid when `usesMidSide` is true).
    let tapsL: [Double]
    /// Causal symmetric Type I linear-phase FIR taps for Right (or Side when `usesMidSide` is true).
    let tapsR: [Double]
}

nonisolated enum LinearPhaseFIRDesigner {
    static let defaultFilterLength = 2049 // Odd Type I -> exact 1024-sample group delay
    static let defaultFFTSize = 4096      // Next power of 2 >= filterLength + blockSize - 1
    static let defaultBlockSize = 2048    // Overlap-add hop size

    /// Designs exact linear-phase causal symmetric FIR kernels matching the composite magnitude
    /// response of `parameters` by evaluating `RBJBiquadCoefficients.totalMagnitudeDB(...)`
    /// without altering the minimum-phase render engine.
    static func designKernel(
        parameters: PEQParameters,
        sampleRate: Double,
        filterLength: Int = defaultFilterLength,
        fftSize: Int = defaultFFTSize
    ) -> LinearPhaseFIRKernelData {
        let p = parameters.sanitized()
        let sr = (sampleRate.isFinite && sampleRate > 0.0) ? sampleRate : 48_000.0
        let safeN = (filterLength >= 65 && filterLength % 2 == 1) ? filterLength : defaultFilterLength
        let safeFFT = max(nextPowerOfTwo(safeN), defaultFFTSize)
        let halfFFT = safeFFT / 2
        let halfLen = (safeN - 1) / 2
        let preampLin = p.eqEnabled ? pow(10.0, PEQConstants.clampedPreampDB(p.eqPreampDB) / 20.0) : 1.0

        let hasActiveEQBand = p.eqEnabled && p.bands.contains(where: { $0.enabled })
        let hasActiveTone = p.toneEnabled && (abs(p.bassDB) > 1e-6 || abs(p.trebleDB) > 1e-6)
        let isBypassed = !hasActiveEQBand && !hasActiveTone && abs(preampLin - 1.0) < 1e-6

        if isBypassed {
            var unity = [Double](repeating: 0.0, count: safeN)
            unity[halfLen] = 1.0
            return LinearPhaseFIRKernelData(
                filterLength: safeN,
                fftSize: safeFFT,
                sampleRate: sr,
                groupDelaySamples: halfLen,
                preampLinear: 1.0,
                isBypassed: true,
                usesMidSide: false,
                tapsL: unity,
                tapsR: unity
            )
        }

        let usesMidSide = p.eqEnabled && p.bands.contains(where: {
            $0.enabled && ($0.routing == .mid || $0.routing == .side)
        })

        // Design a smooth Blackman-Harris window of length `safeN` to suppress Gibbs ringing.
        let window = blackmanHarrisWindow(length: safeN)

        func buildTaps(channelMagDB: (Double) -> Double) -> [Double] {
            var realIn = [Double](repeating: 0.0, count: safeFFT)
            var imagIn = [Double](repeating: 0.0, count: safeFFT)

            // Populate zero-phase positive frequency spectrum k = 0 ... halfFFT
            for k in 0...halfFFT {
                let freq = (Double(k) * sr) / Double(safeFFT)
                let evalFreq = max(10.0, min(sr * 0.495, freq))
                let db = channelMagDB(evalFreq)
                let clampedDB = min(36.0, max(-48.0, db.isFinite ? db : 0.0))
                realIn[k] = pow(10.0, clampedDB / 20.0)
            }
            // Mirror Hermitian symmetry for real-valued impulse response
            for k in 1..<halfFFT {
                realIn[safeFFT - k] = realIn[k]
            }

            // Inverse DFT via Accelerate vDSP (radix-2 complex split FFT)
            let log2n = vDSP_Length(log2(Double(safeFFT)))
            guard let setup = vDSP_create_fftsetupD(log2n, FFTRadix(kFFTRadix2)) else {
                var fallback = [Double](repeating: 0.0, count: safeN)
                fallback[halfLen] = 1.0
                return fallback
            }
            defer { vDSP_destroy_fftsetupD(setup) }

            realIn.withUnsafeMutableBufferPointer { rBuf in
                imagIn.withUnsafeMutableBufferPointer { iBuf in
                    guard let rPtr = rBuf.baseAddress, let iPtr = iBuf.baseAddress else { return }
                    var split = DSPDoubleSplitComplex(realp: rPtr, imagp: iPtr)
                    vDSP_fft_zipD(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                }
            }

            let invN = 1.0 / Double(safeFFT)
            var taps = [Double](repeating: 0.0, count: safeN)
            // Circular shift by +halfLen and apply symmetric Blackman-Harris window
            for n in 0..<safeN {
                let srcIdx = (n - halfLen + safeFFT) % safeFFT
                taps[n] = realIn[srcIdx] * invN * window[n]
            }

            // Normalize DC/midband sanity if input was flat
            let energy = taps.reduce(0.0) { $0 + abs($1) }
            if !energy.isFinite || energy < 1e-12 {
                taps = [Double](repeating: 0.0, count: safeN)
                taps[halfLen] = 1.0
            }
            return taps
        }

        // Helper for exact per-channel composite magnitude evaluation
        func evaluateDB(freq: Double, includeRouting: (PEQChannelRouting) -> Bool) -> Double {
            var filtered = p
            filtered.bands = p.bands.filter { $0.enabled && includeRouting($0.routing) }
            return RBJBiquadCoefficients.totalMagnitudeDB(
                parameters: filtered,
                atFrequencyHz: freq,
                sampleRate: sr,
                includePreamp: false
            )
        }

        let tapsL: [Double]
        let tapsR: [Double]
        if usesMidSide {
            tapsL = buildTaps { freq in
                evaluateDB(freq: freq) { $0 == .stereo || $0 == .mid }
            }
            tapsR = buildTaps { freq in
                evaluateDB(freq: freq) { $0 == .stereo || $0 == .side }
            }
        } else {
            tapsL = buildTaps { freq in
                evaluateDB(freq: freq) { $0 == .stereo || $0 == .left }
            }
            tapsR = buildTaps { freq in
                evaluateDB(freq: freq) { $0 == .stereo || $0 == .right }
            }
        }

        return LinearPhaseFIRKernelData(
            filterLength: safeN,
            fftSize: safeFFT,
            sampleRate: sr,
            groupDelaySamples: halfLen,
            preampLinear: preampLin.isFinite ? preampLin : 1.0,
            isBypassed: false,
            usesMidSide: usesMidSide,
            tapsL: tapsL,
            tapsR: tapsR
        )
    }

    static func blackmanHarrisWindow(length: Int) -> [Double] {
        guard length > 1 else { return [1.0] }
        let a0 = 0.35875
        let a1 = 0.48829
        let a2 = 0.14128
        let a3 = 0.01168
        let denom = Double(length - 1)
        let twoPi = 2.0 * Double.pi
        return (0..<length).map { n in
            let x = twoPi * Double(n) / denom
            return a0 - a1 * cos(x) + a2 * cos(2.0 * x) - a3 * cos(3.0 * x)
        }
    }

    private static func nextPowerOfTwo(_ n: Int) -> Int {
        var v = 1
        while v < n { v <<= 1 }
        return v
    }
}

// MARK: - Lock-Free Double-Buffered Transfer Function Bridge

nonisolated private struct LinearPhaseSpectrumHeader {
    var preampLinear: Double = 1.0
    var isBypassed: Bool = true
    var usesMidSide: Bool = false
    var enabled: Bool = false
}

nonisolated final class LinearPhaseEQState: @unchecked Sendable {
    let fftSize: Int
    let filterLength: Int
    private let log2n: vDSP_Length
    private let fftSetup: FFTSetupD?
    private let writerLock = NSLock()

    private let generation = Atomic<UInt64>(0)
    private let activeSlot = Atomic<Int>(0)

    private let headers: UnsafeMutablePointer<LinearPhaseSpectrumHeader>
    private let specLReal: (UnsafeMutablePointer<Double>, UnsafeMutablePointer<Double>)
    private let specLImag: (UnsafeMutablePointer<Double>, UnsafeMutablePointer<Double>)
    private let specRReal: (UnsafeMutablePointer<Double>, UnsafeMutablePointer<Double>)
    private let specRImag: (UnsafeMutablePointer<Double>, UnsafeMutablePointer<Double>)

    private var lastPublishedParameters: PEQParameters?
    private var lastPublishedSampleRate: Double = 0.0
    private var lastPublishedEnabled: Bool = false

    init(
        filterLength: Int = LinearPhaseFIRDesigner.defaultFilterLength,
        fftSize: Int = LinearPhaseFIRDesigner.defaultFFTSize
    ) {
        self.filterLength = filterLength
        self.fftSize = fftSize
        self.log2n = vDSP_Length(log2(Double(fftSize)))
        self.fftSetup = vDSP_create_fftsetupD(log2n, FFTRadix(kFFTRadix2))

        headers = .allocate(capacity: 2)
        headers.initialize(repeating: LinearPhaseSpectrumHeader(), count: 2)

        func allocZero() -> UnsafeMutablePointer<Double> {
            let p = UnsafeMutablePointer<Double>.allocate(capacity: fftSize)
            p.initialize(repeating: 0.0, count: fftSize)
            return p
        }
        specLReal = (allocZero(), allocZero())
        specLImag = (allocZero(), allocZero())
        specRReal = (allocZero(), allocZero())
        specRImag = (allocZero(), allocZero())
    }

    deinit {
        if let setup = fftSetup {
            vDSP_destroy_fftsetupD(setup)
        }
        func free(_ pair: (UnsafeMutablePointer<Double>, UnsafeMutablePointer<Double>)) {
            pair.0.deinitialize(count: fftSize)
            pair.0.deallocate()
            pair.1.deinitialize(count: fftSize)
            pair.1.deallocate()
        }
        free(specLReal)
        free(specLImag)
        free(specRReal)
        free(specRImag)
        headers.deinitialize(count: 2)
        headers.deallocate()
    }

    /// Designs a new causal linear-phase FIR kernel and atomically publishes its forward FFT
    /// into the inactive slot. Safe to call from main/background threads while audio renders.
    /// Skips rebuilding when the sanitized parameters, sample rate, and enabled state are unchanged.
    func update(parameters: PEQParameters, sampleRate: Double, enabled: Bool) {
        let sanitizedParameters = parameters.sanitized()
        let safeSampleRate = (sampleRate.isFinite && sampleRate > 0.0) ? sampleRate : 48_000.0

        writerLock.lock()
        if let lastParams = lastPublishedParameters,
           lastParams == sanitizedParameters,
           lastPublishedSampleRate == safeSampleRate,
           lastPublishedEnabled == enabled {
            writerLock.unlock()
            return
        }
        writerLock.unlock()

        let kernel = LinearPhaseFIRDesigner.designKernel(
            parameters: sanitizedParameters,
            sampleRate: safeSampleRate,
            filterLength: filterLength,
            fftSize: fftSize
        )

        writerLock.lock()
        defer { writerLock.unlock() }

        let nextSlot = 1 - activeSlot.load(ordering: .relaxed)
        let genStart = generation.load(ordering: .relaxed)
        generation.store(genStart &+ 1, ordering: .releasing)

        let dstLR = nextSlot == 0 ? specLReal.0 : specLReal.1
        let dstLI = nextSlot == 0 ? specLImag.0 : specLImag.1
        let dstRR = nextSlot == 0 ? specRReal.0 : specRReal.1
        let dstRI = nextSlot == 0 ? specRImag.0 : specRImag.1

        dstLR.initialize(repeating: 0.0, count: fftSize)
        dstLI.initialize(repeating: 0.0, count: fftSize)
        dstRR.initialize(repeating: 0.0, count: fftSize)
        dstRI.initialize(repeating: 0.0, count: fftSize)

        let copyCount = min(kernel.tapsL.count, fftSize)
        for i in 0..<copyCount {
            dstLR[i] = kernel.tapsL[i]
            dstRR[i] = kernel.tapsR[i]
        }

        if let setup = fftSetup {
            var splitL = DSPDoubleSplitComplex(realp: dstLR, imagp: dstLI)
            vDSP_fft_zipD(setup, &splitL, 1, log2n, FFTDirection(FFT_FORWARD))
            var splitR = DSPDoubleSplitComplex(realp: dstRR, imagp: dstRI)
            vDSP_fft_zipD(setup, &splitR, 1, log2n, FFTDirection(FFT_FORWARD))
        }

        headers[nextSlot] = LinearPhaseSpectrumHeader(
            preampLinear: kernel.preampLinear,
            isBypassed: kernel.isBypassed || !enabled,
            usesMidSide: kernel.usesMidSide,
            enabled: enabled
        )

        lastPublishedParameters = sanitizedParameters
        lastPublishedSampleRate = safeSampleRate
        lastPublishedEnabled = enabled

        activeSlot.store(nextSlot, ordering: .releasing)
        generation.store(genStart &+ 2, ordering: .releasing)
    }

    @inline(__always)
    fileprivate func tryReadUpdate(
        lastGeneration: inout UInt64,
        outHeader: inout LinearPhaseSpectrumHeader,
        dstLR: UnsafeMutablePointer<Double>,
        dstLI: UnsafeMutablePointer<Double>,
        dstRR: UnsafeMutablePointer<Double>,
        dstRI: UnsafeMutablePointer<Double>
    ) -> Bool {
        let g1 = generation.load(ordering: .acquiring)
        if g1 == lastGeneration || (g1 & 1) != 0 {
            return false
        }
        let slot = activeSlot.load(ordering: .acquiring)
        let hdr = headers[slot]
        let srcLR = slot == 0 ? specLReal.0 : specLReal.1
        let srcLI = slot == 0 ? specLImag.0 : specLImag.1
        let srcRR = slot == 0 ? specRReal.0 : specRReal.1
        let srcRI = slot == 0 ? specRImag.0 : specRImag.1

        dstLR.update(from: srcLR, count: fftSize)
        dstLI.update(from: srcLI, count: fftSize)
        dstRR.update(from: srcRR, count: fftSize)
        dstRI.update(from: srcRI, count: fftSize)

        let g2 = generation.load(ordering: .acquiring)
        guard g1 == g2 else { return false }
        outHeader = hdr
        lastGeneration = g2
        return true
    }
}

// MARK: - Pre-Allocated Real-Time Overlap-Add Kernel

/// Zero-allocation, lock-free 64-bit Double overlap-add FFT convolution kernel.
/// Input block = `blockSize` (2048), FIR length = `filterLength` (2049), FFT size = `fftSize` (4096).
nonisolated final class LinearPhaseEQKernel: @unchecked Sendable {
    let filterLength: Int
    let fftSize: Int
    let blockSize: Int
    var groupDelaySamples: Int { (filterLength - 1) / 2 }

    private let log2n: vDSP_Length
    private let fftSetup: FFTSetupD?
    private let invFFTScale: Double

    private var sampleRate: Double = 48_000.0
    private var lastAppliedGeneration: UInt64 = 0
    private var header = LinearPhaseSpectrumHeader()

    // Active transferred spectra
    private let hLR: UnsafeMutablePointer<Double>
    private let hLI: UnsafeMutablePointer<Double>
    private let hRR: UnsafeMutablePointer<Double>
    private let hRI: UnsafeMutablePointer<Double>

    // Scratch FFT buffers
    private let workLR: UnsafeMutablePointer<Double>
    private let workLI: UnsafeMutablePointer<Double>
    private let workRR: UnsafeMutablePointer<Double>
    private let workRI: UnsafeMutablePointer<Double>
    private let prodReal: UnsafeMutablePointer<Double>
    private let prodImag: UnsafeMutablePointer<Double>

    // Overlap-add staging & output queues
    private let inBufL: UnsafeMutablePointer<Double>
    private let inBufR: UnsafeMutablePointer<Double>
    private let outRingL: UnsafeMutablePointer<Double>
    private let outRingR: UnsafeMutablePointer<Double>
    private let overlapL: UnsafeMutablePointer<Double>
    private let overlapR: UnsafeMutablePointer<Double>
    private var inPos: Int = 0
    private var outReadPos: Int = 0

    init(
        filterLength: Int = LinearPhaseFIRDesigner.defaultFilterLength,
        fftSize: Int = LinearPhaseFIRDesigner.defaultFFTSize,
        blockSize: Int = LinearPhaseFIRDesigner.defaultBlockSize
    ) {
        self.filterLength = filterLength
        self.fftSize = fftSize
        self.blockSize = blockSize
        self.log2n = vDSP_Length(log2(Double(fftSize)))
        self.fftSetup = vDSP_create_fftsetupD(log2n, FFTRadix(kFFTRadix2))
        self.invFFTScale = 1.0 / Double(fftSize)

        func allocZero(_ count: Int) -> UnsafeMutablePointer<Double> {
            let p = UnsafeMutablePointer<Double>.allocate(capacity: count)
            p.initialize(repeating: 0.0, count: count)
            return p
        }
        hLR = allocZero(fftSize); hLI = allocZero(fftSize)
        hRR = allocZero(fftSize); hRI = allocZero(fftSize)
        workLR = allocZero(fftSize); workLI = allocZero(fftSize)
        workRR = allocZero(fftSize); workRI = allocZero(fftSize)
        prodReal = allocZero(fftSize); prodImag = allocZero(fftSize)
        inBufL = allocZero(blockSize); inBufR = allocZero(blockSize)
        outRingL = allocZero(blockSize); outRingR = allocZero(blockSize)
        overlapL = allocZero(fftSize); overlapR = allocZero(fftSize)
    }

    deinit {
        if let setup = fftSetup {
            vDSP_destroy_fftsetupD(setup)
        }
        func free(_ p: UnsafeMutablePointer<Double>, _ count: Int) {
            p.deinitialize(count: count)
            p.deallocate()
        }
        free(hLR, fftSize); free(hLI, fftSize)
        free(hRR, fftSize); free(hRI, fftSize)
        free(workLR, fftSize); free(workLI, fftSize)
        free(workRR, fftSize); free(workRI, fftSize)
        free(prodReal, fftSize); free(prodImag, fftSize)
        free(inBufL, blockSize); free(inBufR, blockSize)
        free(outRingL, blockSize); free(outRingR, blockSize)
        free(overlapL, fftSize); free(overlapR, fftSize)
    }

    func configure(sampleRate: Double) {
        let sr = (sampleRate.isFinite && sampleRate > 0.0) ? sampleRate : 48_000.0
        if abs(sr - self.sampleRate) > 0.5 {
            self.sampleRate = sr
            resetStates()
        }
    }

    func resetStates() {
        inBufL.initialize(repeating: 0.0, count: blockSize)
        inBufR.initialize(repeating: 0.0, count: blockSize)
        outRingL.initialize(repeating: 0.0, count: blockSize)
        outRingR.initialize(repeating: 0.0, count: blockSize)
        overlapL.initialize(repeating: 0.0, count: fftSize)
        overlapR.initialize(repeating: 0.0, count: fftSize)
        inPos = 0
        outReadPos = 0
    }

    @inline(__always)
    func syncFromState(_ state: LinearPhaseEQState) {
        _ = state.tryReadUpdate(
            lastGeneration: &lastAppliedGeneration,
            outHeader: &header,
            dstLR: hLR,
            dstLI: hLI,
            dstRR: hRR,
            dstRI: hRI
        )
    }

    /// Synchronously applies a designed kernel for offline unit tests.
    func applyKernel(_ kernel: LinearPhaseFIRKernelData, enabled: Bool = true) {
        header = LinearPhaseSpectrumHeader(
            preampLinear: kernel.preampLinear,
            isBypassed: kernel.isBypassed || !enabled,
            usesMidSide: kernel.usesMidSide,
            enabled: enabled
        )
        hLR.initialize(repeating: 0.0, count: fftSize)
        hLI.initialize(repeating: 0.0, count: fftSize)
        hRR.initialize(repeating: 0.0, count: fftSize)
        hRI.initialize(repeating: 0.0, count: fftSize)
        let copyCount = min(kernel.tapsL.count, fftSize)
        for i in 0..<copyCount {
            hLR[i] = kernel.tapsL[i]
            hRR[i] = kernel.tapsR[i]
        }
        if let setup = fftSetup {
            var splitL = DSPDoubleSplitComplex(realp: hLR, imagp: hLI)
            vDSP_fft_zipD(setup, &splitL, 1, log2n, FFTDirection(FFT_FORWARD))
            var splitR = DSPDoubleSplitComplex(realp: hRR, imagp: hRI)
            vDSP_fft_zipD(setup, &splitR, 1, log2n, FFTDirection(FFT_FORWARD))
        }
    }

    func processInPlace(
        channels: UnsafePointer<UnsafeMutablePointer<Float>>,
        channelCount: Int,
        offset: Int,
        frameCount: Int
    ) {
        guard frameCount > 0, channelCount >= 2, header.enabled, !header.isBypassed else { return }

        let lPtr = channels[0].advanced(by: offset)
        let rPtr = channels[1].advanced(by: offset)
        let preamp = header.preampLinear

        for i in 0..<frameCount {
            let xL = Double(lPtr[i]) * preamp
            let xR = Double(rPtr[i]) * preamp

            inBufL[inPos] = xL
            inBufR[inPos] = xR

            lPtr[i] = Float(outRingL[outReadPos])
            rPtr[i] = Float(outRingR[outReadPos])

            inPos += 1
            outReadPos += 1

            if inPos >= blockSize {
                processBlock()
                inPos = 0
                outReadPos = 0
            }
        }
    }

    private func processBlock() {
        guard let setup = fftSetup else { return }

        workLR.initialize(repeating: 0.0, count: fftSize)
        workLI.initialize(repeating: 0.0, count: fftSize)
        workRR.initialize(repeating: 0.0, count: fftSize)
        workRI.initialize(repeating: 0.0, count: fftSize)

        if header.usesMidSide {
            for k in 0..<blockSize {
                let l = inBufL[k]
                let r = inBufR[k]
                workLR[k] = 0.5 * (l + r)
                workRR[k] = 0.5 * (l - r)
            }
        } else {
            workLR.update(from: inBufL, count: blockSize)
            workRR.update(from: inBufR, count: blockSize)
        }

        // Forward FFT of input hop
        var splitL = DSPDoubleSplitComplex(realp: workLR, imagp: workLI)
        vDSP_fft_zipD(setup, &splitL, 1, log2n, FFTDirection(FFT_FORWARD))
        var splitR = DSPDoubleSplitComplex(realp: workRR, imagp: workRI)
        vDSP_fft_zipD(setup, &splitR, 1, log2n, FFTDirection(FFT_FORWARD))

        // Complex multiply by precomputed linear-phase transfer function
        for k in 0..<fftSize {
            let ar = workLR[k], ai = workLI[k]
            let br = hLR[k], bi = hLI[k]
            workLR[k] = ar * br - ai * bi
            workLI[k] = ar * bi + ai * br

            let cr = workRR[k], ci = workRI[k]
            let dr = hRR[k], di = hRI[k]
            workRR[k] = cr * dr - ci * di
            workRI[k] = cr * di + ci * dr
        }

        // Inverse FFT back to time domain
        vDSP_fft_zipD(setup, &splitL, 1, log2n, FFTDirection(FFT_INVERSE))
        vDSP_fft_zipD(setup, &splitR, 1, log2n, FFTDirection(FFT_INVERSE))

        let scale = invFFTScale
        if header.usesMidSide {
            for k in 0..<blockSize {
                let m = workLR[k] * scale
                let s = workRR[k] * scale
                outRingL[k] = (m + s) + overlapL[k]
                outRingR[k] = (m - s) + overlapR[k]
            }
            for k in blockSize..<fftSize {
                let m = workLR[k] * scale
                let s = workRR[k] * scale
                overlapL[k - blockSize] = m + s
                overlapR[k - blockSize] = m - s
            }
        } else {
            for k in 0..<blockSize {
                outRingL[k] = workLR[k] * scale + overlapL[k]
                outRingR[k] = workRR[k] * scale + overlapR[k]
            }
            for k in blockSize..<fftSize {
                overlapL[k - blockSize] = workLR[k] * scale
                overlapR[k - blockSize] = workRR[k] * scale
            }
        }
        // Clear tail beyond overlap length
        let overlapLen = fftSize - blockSize
        if overlapLen < fftSize {
            overlapL.advanced(by: overlapLen).initialize(repeating: 0.0, count: fftSize - overlapLen)
            overlapR.advanced(by: overlapLen).initialize(repeating: 0.0, count: fftSize - overlapLen)
        }
    }
}
