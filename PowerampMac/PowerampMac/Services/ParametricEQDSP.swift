//
//  ParametricEQDSP.swift
//  PowerampMac
//
//  64-bit Double-precision Transposed Direct Form II RBJ Parametric EQ & Tone Engine
//  with lock-free generation-stamped double buffering and fixed pre-allocated pool.
//

import Foundation
import Synchronization

// MARK: - PEQ Domain Models

nonisolated enum PEQFilterType: String, CaseIterable, Codable, Identifiable, Sendable {
    case peaking
    case lowShelf
    case highShelf
    case lowPass
    case highPass
    case notch
    case bandPass

    var id: String { rawValue }

    var shortCode: String {
        switch self {
        case .peaking: "PK"
        case .lowShelf: "LS"
        case .highShelf: "HS"
        case .lowPass: "LP"
        case .highPass: "HP"
        case .notch: "NO"
        case .bandPass: "BP"
        }
    }

    var displayName: String {
        switch self {
        case .peaking: "Peaking"
        case .lowShelf: "Low Shelf"
        case .highShelf: "High Shelf"
        case .lowPass: "Low Pass"
        case .highPass: "High Pass"
        case .notch: "Notch"
        case .bandPass: "Band Pass"
        }
    }

    var supportsGain: Bool {
        switch self {
        case .peaking, .lowShelf, .highShelf: true
        case .lowPass, .highPass, .notch, .bandPass: false
        }
    }

    var symbolName: String {
        switch self {
        case .peaking: "waveform.path.ecg"
        case .lowShelf: "chart.line.downtrend.xyaxis"
        case .highShelf: "chart.line.uptrend.xyaxis"
        case .lowPass: "arrow.down.right"
        case .highPass: "arrow.up.right"
        case .notch: "chevron.down"
        case .bandPass: "chevron.up"
        }
    }

    fileprivate var rawIndex: Int32 {
        switch self {
        case .peaking: 0
        case .lowShelf: 1
        case .highShelf: 2
        case .lowPass: 3
        case .highPass: 4
        case .notch: 5
        case .bandPass: 6
        }
    }

    fileprivate static func fromRawIndex(_ idx: Int32) -> PEQFilterType {
        switch idx {
        case 0: .peaking
        case 1: .lowShelf
        case 2: .highShelf
        case 3: .lowPass
        case 4: .highPass
        case 5: .notch
        case 6: .bandPass
        default: .peaking
        }
    }
}

nonisolated enum PEQChannelRouting: String, CaseIterable, Codable, Identifiable, Sendable {
    case stereo
    case mid
    case side
    case left
    case right

    var id: String { rawValue }

    var label: String {
        switch self {
        case .stereo: "L+R"
        case .mid: "M"
        case .side: "S"
        case .left: "L"
        case .right: "R"
        }
    }

    var next: PEQChannelRouting {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .stereo }
        return all[(idx + 1) % all.count]
    }

    fileprivate var rawIndex: Int32 {
        switch self {
        case .stereo: 0
        case .mid: 1
        case .side: 2
        case .left: 3
        case .right: 4
        }
    }

    fileprivate static func fromRawIndex(_ idx: Int32) -> PEQChannelRouting {
        switch idx {
        case 0: .stereo
        case 1: .mid
        case 2: .side
        case 3: .left
        case 4: .right
        default: .stereo
        }
    }
}

nonisolated enum PEQConstants {
    static let maxBands = 32
    static let minFreqHz: Double = 10.0
    static let maxFreqHz: Double = 24_000.0
    static let minGainDB: Double = -24.0
    static let maxGainDB: Double = 24.0
    static let minQ: Double = 0.1
    static let maxQ: Double = 20.0
    static let minPreampDB: Double = -24.0
    static let maxPreampDB: Double = 12.0
    static let minToneDB: Double = -12.0
    static let maxToneDB: Double = 12.0
    static let bassShelfFreqHz: Double = 100.0
    static let trebleShelfFreqHz: Double = 10_000.0
    static let toneShelfQ: Double = 0.7071067811865476

    static let defaultBandColors: [String] = [
        "#6F110B",
        "#0D1E7A",
        "#125429",
        "#6C440C",
        "#45136B",
        "#0B5C6B",
        "#6E1448",
        "#3A4F10"
    ]

    static func defaultColor(forIndex index: Int) -> String {
        defaultBandColors[abs(index) % defaultBandColors.count]
    }

    static func clampedFreq(_ value: Double) -> Double {
        guard value.isFinite else { return 1_000.0 }
        return min(maxFreqHz, max(minFreqHz, value))
    }

    static func clampedGainDB(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(maxGainDB, max(minGainDB, value))
    }

    static func clampedQ(_ value: Double) -> Double {
        guard value.isFinite else { return 1.4 }
        return min(maxQ, max(minQ, value))
    }

    static func clampedPreampDB(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(maxPreampDB, max(minPreampDB, value))
    }

    static func clampedToneDB(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(maxToneDB, max(minToneDB, value))
    }

    static func formatFrequency(_ hz: Double) -> String {
        let f = clampedFreq(hz)
        if f >= 1000.0 {
            let khz = f / 1000.0
            if abs(khz - khz.rounded()) < 0.05 {
                return String(format: "%.0fk", khz)
            }
            return String(format: "%.1fk", khz)
        }
        return f < 100.0 && abs(f - f.rounded()) >= 0.05
            ? String(format: "%.1f", f)
            : String(format: "%.0f", f)
    }
}

nonisolated struct PEQBand: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var enabled: Bool
    var type: PEQFilterType
    var freqHz: Double
    var gainDB: Double
    var q: Double
    var routing: PEQChannelRouting
    var colorHex: String
    var isLocked: Bool

    init(
        id: UUID = UUID(),
        enabled: Bool = true,
        type: PEQFilterType = .peaking,
        freqHz: Double = 1_000.0,
        gainDB: Double = 0.0,
        q: Double = 1.4,
        routing: PEQChannelRouting = .stereo,
        colorHex: String = "#0D1E7A",
        isLocked: Bool = false
    ) {
        self.id = id
        self.enabled = enabled
        self.type = type
        self.freqHz = PEQConstants.clampedFreq(freqHz)
        self.gainDB = PEQConstants.clampedGainDB(gainDB)
        self.q = PEQConstants.clampedQ(q)
        self.routing = routing
        self.colorHex = colorHex
        self.isLocked = isLocked
    }

    func sanitized() -> PEQBand {
        var copy = self
        copy.freqHz = PEQConstants.clampedFreq(freqHz)
        copy.gainDB = PEQConstants.clampedGainDB(gainDB)
        copy.q = PEQConstants.clampedQ(q)
        if copy.colorHex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.colorHex = PEQConstants.defaultBandColors[0]
        }
        return copy
    }

    func approximatelyEquals(_ other: PEQBand, tolerance: Double = 1e-4) -> Bool {
        enabled == other.enabled &&
        type == other.type &&
        routing == other.routing &&
        abs(freqHz - other.freqHz) <= tolerance &&
        abs(gainDB - other.gainDB) <= tolerance &&
        abs(q - other.q) <= tolerance
    }

    static let defaultStarterBands: [PEQBand] = [
        PEQBand(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, enabled: true, type: .lowShelf, freqHz: 60.0, gainDB: 0.0, q: 0.707, routing: .stereo, colorHex: "#6F110B"),
        PEQBand(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, enabled: true, type: .peaking, freqHz: 230.0, gainDB: 0.0, q: 1.40, routing: .stereo, colorHex: "#0D1E7A"),
        PEQBand(id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!, enabled: true, type: .peaking, freqHz: 910.0, gainDB: 0.0, q: 1.40, routing: .stereo, colorHex: "#125429"),
        PEQBand(id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!, enabled: true, type: .peaking, freqHz: 3600.0, gainDB: 0.0, q: 1.40, routing: .stereo, colorHex: "#6C440C"),
        PEQBand(id: UUID(uuidString: "00000000-0000-0000-0000-000000000005")!, enabled: true, type: .highShelf, freqHz: 14000.0, gainDB: 0.0, q: 0.707, routing: .stereo, colorHex: "#45136B")
    ]
}

nonisolated struct PEQParameters: Codable, Equatable, Sendable {
    var eqEnabled: Bool
    var toneEnabled: Bool
    var eqPreampDB: Double
    var bassDB: Double
    var trebleDB: Double
    var bands: [PEQBand]

    static let flat = PEQParameters(
        eqEnabled: false,
        toneEnabled: false,
        eqPreampDB: 0.0,
        bassDB: 0.0,
        trebleDB: 0.0,
        bands: PEQBand.defaultStarterBands
    )

    func sanitized() -> PEQParameters {
        let limitedBands = Array(bands.prefix(PEQConstants.maxBands)).map { $0.sanitized() }
        return PEQParameters(
            eqEnabled: eqEnabled,
            toneEnabled: toneEnabled,
            eqPreampDB: PEQConstants.clampedPreampDB(eqPreampDB),
            bassDB: PEQConstants.clampedToneDB(bassDB),
            trebleDB: PEQConstants.clampedToneDB(trebleDB),
            bands: limitedBands
        )
    }

    func matchesProfile(_ other: PEQParameters, tolerance: Double = 1e-4) -> Bool {
        guard abs(eqPreampDB - other.eqPreampDB) <= tolerance,
              bands.count == other.bands.count else {
            return false
        }
        for (a, b) in zip(bands, other.bands) where !a.approximatelyEquals(b, tolerance: tolerance) {
            return false
        }
        return true
    }
}

// MARK: - PEQ Preset Store (UserDefaults JSON)

nonisolated struct PEQPreset: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var preampDB: Double
    var bands: [PEQBand]
    let isBuiltIn: Bool

    static let flat = PEQPreset(
        id: "builtin.flat",
        name: "Flat",
        preampDB: 0.0,
        bands: PEQBand.defaultStarterBands,
        isBuiltIn: true
    )

    static let builtInPresets: [PEQPreset] = [.flat]
}

nonisolated final class PEQPresetStore: @unchecked Sendable {
    private enum Keys {
        static let eqEnabled = "PowerampMac.peqEnabled"
        static let toneEnabled = "PowerampMac.toneEnabled"
        static let preampDB = "PowerampMac.peqPreampDB"
        static let bassDB = "PowerampMac.toneBassDB"
        static let trebleDB = "PowerampMac.toneTrebleDB"
        static let bands = "PowerampMac.peqBands"
        static let selectedPresetID = "PowerampMac.peqSelectedPresetID"
        static let customPresets = "PowerampMac.peqCustomPresets"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadState() -> (parameters: PEQParameters, selectedPresetID: String?, customPresets: [PEQPreset]) {
        // Default PEQ and Tone OFF on fresh launch.
        let eqEnabled = defaults.object(forKey: Keys.eqEnabled) != nil ? defaults.bool(forKey: Keys.eqEnabled) : false
        let toneEnabled = defaults.object(forKey: Keys.toneEnabled) != nil ? defaults.bool(forKey: Keys.toneEnabled) : false
        let preampDB = defaults.object(forKey: Keys.preampDB) != nil
            ? PEQConstants.clampedPreampDB(defaults.double(forKey: Keys.preampDB))
            : 0.0
        let bassDB = defaults.object(forKey: Keys.bassDB) != nil
            ? PEQConstants.clampedToneDB(defaults.double(forKey: Keys.bassDB))
            : 0.0
        let trebleDB = defaults.object(forKey: Keys.trebleDB) != nil
            ? PEQConstants.clampedToneDB(defaults.double(forKey: Keys.trebleDB))
            : 0.0

        let bands: [PEQBand]
        if let data = defaults.data(forKey: Keys.bands),
           let decoded = try? JSONDecoder().decode([PEQBand].self, from: data) {
            bands = Array(decoded.prefix(PEQConstants.maxBands)).map { $0.sanitized() }
        } else {
            bands = PEQBand.defaultStarterBands
        }

        let selectedPresetID = defaults.string(forKey: Keys.selectedPresetID) ?? PEQPreset.flat.id

        let customPresets: [PEQPreset]
        if let data = defaults.data(forKey: Keys.customPresets),
           let decoded = try? JSONDecoder().decode([PEQPreset].self, from: data) {
            customPresets = decoded.map { preset in
                PEQPreset(
                    id: preset.id,
                    name: preset.name,
                    preampDB: PEQConstants.clampedPreampDB(preset.preampDB),
                    bands: Array(preset.bands.prefix(PEQConstants.maxBands)).map { $0.sanitized() },
                    isBuiltIn: false
                )
            }
        } else {
            customPresets = []
        }

        let params = PEQParameters(
            eqEnabled: eqEnabled,
            toneEnabled: toneEnabled,
            eqPreampDB: preampDB,
            bassDB: bassDB,
            trebleDB: trebleDB,
            bands: bands
        ).sanitized()
        return (params, selectedPresetID, customPresets)
    }

    func saveParameters(_ params: PEQParameters) {
        let p = params.sanitized()
        defaults.set(p.eqEnabled, forKey: Keys.eqEnabled)
        defaults.set(p.toneEnabled, forKey: Keys.toneEnabled)
        defaults.set(p.eqPreampDB, forKey: Keys.preampDB)
        defaults.set(p.bassDB, forKey: Keys.bassDB)
        defaults.set(p.trebleDB, forKey: Keys.trebleDB)
        if let data = try? JSONEncoder().encode(p.bands) {
            defaults.set(data, forKey: Keys.bands)
        }
    }

    func saveSelectedPresetID(_ id: String?) {
        defaults.set(id, forKey: Keys.selectedPresetID)
    }

    func saveCustomPresets(_ presets: [PEQPreset]) {
        if let data = try? JSONEncoder().encode(presets) {
            defaults.set(data, forKey: Keys.customPresets)
        }
    }
}

// MARK: - 64-Bit RBJ Biquad Math (Transposed Direct Form II)

nonisolated struct RBJBiquadCoefficients: Equatable, Sendable {
    var b0: Double = 1.0
    var b1: Double = 0.0
    var b2: Double = 0.0
    var a1: Double = 0.0
    var a2: Double = 0.0
    var isBypassed: Bool = true

    static let identity = RBJBiquadCoefficients()

    static func compute(
        type: PEQFilterType,
        freqHz: Double,
        gainDB: Double,
        q: Double,
        sampleRate: Double,
        enabled: Bool = true
    ) -> RBJBiquadCoefficients {
        guard enabled,
              sampleRate.isFinite, sampleRate > 0.0,
              freqHz.isFinite, freqHz > 0.0,
              q.isFinite, q > 0.0,
              gainDB.isFinite else {
            return .identity
        }

        // Safely bypass any band at or above 0.49 * sampleRate (prevents NaN/Inf near Nyquist).
        guard freqHz < 0.49 * sampleRate else {
            return .identity
        }

        let safeFreq = min(0.489999 * sampleRate, max(PEQConstants.minFreqHz, freqHz))
        let safeQ = min(PEQConstants.maxQ, max(PEQConstants.minQ, q))
        let safeGainDB = min(PEQConstants.maxGainDB, max(PEQConstants.minGainDB, gainDB))

        if type.supportsGain && abs(safeGainDB) < 1e-6 {
            return .identity
        }

        let omega0 = 2.0 * Double.pi * safeFreq / sampleRate
        let cosW = cos(omega0)
        let sinW = sin(omega0)
        let alpha = sinW / (2.0 * safeQ)
        let a = pow(10.0, safeGainDB / 40.0)

        let rawB0: Double
        let rawB1: Double
        let rawB2: Double
        let rawA0: Double
        let rawA1: Double
        let rawA2: Double

        switch type {
        case .peaking:
            rawB0 = 1.0 + alpha * a
            rawB1 = -2.0 * cosW
            rawB2 = 1.0 - alpha * a
            rawA0 = 1.0 + alpha / a
            rawA1 = -2.0 * cosW
            rawA2 = 1.0 - alpha / a

        case .lowShelf:
            let twoSqrtAAlpha = 2.0 * a.squareRoot() * alpha
            let ap1 = a + 1.0
            let am1 = a - 1.0
            rawB0 = a * (ap1 - am1 * cosW + twoSqrtAAlpha)
            rawB1 = 2.0 * a * (am1 - ap1 * cosW)
            rawB2 = a * (ap1 - am1 * cosW - twoSqrtAAlpha)
            rawA0 = ap1 + am1 * cosW + twoSqrtAAlpha
            rawA1 = -2.0 * (am1 + ap1 * cosW)
            rawA2 = ap1 + am1 * cosW - twoSqrtAAlpha

        case .highShelf:
            let twoSqrtAAlpha = 2.0 * a.squareRoot() * alpha
            let ap1 = a + 1.0
            let am1 = a - 1.0
            rawB0 = a * (ap1 + am1 * cosW + twoSqrtAAlpha)
            rawB1 = -2.0 * a * (am1 + ap1 * cosW)
            rawB2 = a * (ap1 + am1 * cosW - twoSqrtAAlpha)
            rawA0 = ap1 - am1 * cosW + twoSqrtAAlpha
            rawA1 = 2.0 * (am1 - ap1 * cosW)
            rawA2 = ap1 - am1 * cosW - twoSqrtAAlpha

        case .lowPass:
            rawB0 = (1.0 - cosW) * 0.5
            rawB1 = 1.0 - cosW
            rawB2 = (1.0 - cosW) * 0.5
            rawA0 = 1.0 + alpha
            rawA1 = -2.0 * cosW
            rawA2 = 1.0 - alpha

        case .highPass:
            rawB0 = (1.0 + cosW) * 0.5
            rawB1 = -(1.0 + cosW)
            rawB2 = (1.0 + cosW) * 0.5
            rawA0 = 1.0 + alpha
            rawA1 = -2.0 * cosW
            rawA2 = 1.0 - alpha

        case .notch:
            rawB0 = 1.0
            rawB1 = -2.0 * cosW
            rawB2 = 1.0
            rawA0 = 1.0 + alpha
            rawA1 = -2.0 * cosW
            rawA2 = 1.0 - alpha

        case .bandPass:
            rawB0 = alpha
            rawB1 = 0.0
            rawB2 = -alpha
            rawA0 = 1.0 + alpha
            rawA1 = -2.0 * cosW
            rawA2 = 1.0 - alpha
        }

        guard rawA0.isFinite, abs(rawA0) > 1e-18 else {
            return .identity
        }

        let invA0 = 1.0 / rawA0
        let nb0 = rawB0 * invA0
        let nb1 = rawB1 * invA0
        let nb2 = rawB2 * invA0
        let na1 = rawA1 * invA0
        let na2 = rawA2 * invA0

        guard nb0.isFinite, nb1.isFinite, nb2.isFinite, na1.isFinite, na2.isFinite else {
            return .identity
        }

        return RBJBiquadCoefficients(
            b0: nb0,
            b1: nb1,
            b2: nb2,
            a1: na1,
            a2: na2,
            isBypassed: false
        )
    }

    /// Evaluates exact linear magnitude `|H(e^{j omega})|` at `freqHz` for the given `sampleRate`.
    func magnitude(atFrequencyHz freqHz: Double, sampleRate: Double) -> Double {
        if isBypassed || !sampleRate.isFinite || sampleRate <= 0.0 || !freqHz.isFinite || freqHz <= 0.0 {
            return 1.0
        }
        let w = 2.0 * Double.pi * freqHz / sampleRate
        let cosW = cos(w)
        let sinW = sin(w)
        let cos2W = cos(2.0 * w)
        let sin2W = sin(2.0 * w)

        let numRe = b0 + b1 * cosW + b2 * cos2W
        let numIm = -(b1 * sinW + b2 * sin2W)
        let denRe = 1.0 + a1 * cosW + a2 * cos2W
        let denIm = -(a1 * sinW + a2 * sin2W)

        let numMagSq = numRe * numRe + numIm * numIm
        let denMagSq = denRe * denRe + denIm * denIm
        guard denMagSq > 1e-24 else { return 1.0 }
        return (numMagSq / denMagSq).squareRoot()
    }

    /// Evaluates composite magnitude response in dB across active bands (and optional Tone shelves).
    static func totalMagnitudeDB(
        parameters: PEQParameters,
        atFrequencyHz freqHz: Double,
        sampleRate: Double,
        channelFilter: PEQChannelRouting? = nil,
        includePreamp: Bool = false
    ) -> Double {
        var totalDB = 0.0
        if parameters.eqEnabled {
            if includePreamp {
                totalDB += PEQConstants.clampedPreampDB(parameters.eqPreampDB)
            }
            for band in parameters.bands where band.enabled {
                if let channelFilter, band.routing != channelFilter {
                    continue
                }
                let coeffs = compute(
                    type: band.type,
                    freqHz: band.freqHz,
                    gainDB: band.gainDB,
                    q: band.q,
                    sampleRate: sampleRate,
                    enabled: true
                )
                if !coeffs.isBypassed {
                    let mag = max(1e-6, coeffs.magnitude(atFrequencyHz: freqHz, sampleRate: sampleRate))
                    totalDB += 20.0 * log10(mag)
                }
            }
        }
        if parameters.toneEnabled {
            let bassCoeffs = compute(
                type: .lowShelf,
                freqHz: PEQConstants.bassShelfFreqHz,
                gainDB: parameters.bassDB,
                q: PEQConstants.toneShelfQ,
                sampleRate: sampleRate,
                enabled: abs(parameters.bassDB) > 1e-6
            )
            if !bassCoeffs.isBypassed {
                let mag = max(1e-6, bassCoeffs.magnitude(atFrequencyHz: freqHz, sampleRate: sampleRate))
                totalDB += 20.0 * log10(mag)
            }
            let trebleCoeffs = compute(
                type: .highShelf,
                freqHz: PEQConstants.trebleShelfFreqHz,
                gainDB: parameters.trebleDB,
                q: PEQConstants.toneShelfQ,
                sampleRate: sampleRate,
                enabled: abs(parameters.trebleDB) > 1e-6
            )
            if !trebleCoeffs.isBypassed {
                let mag = max(1e-6, trebleCoeffs.magnitude(atFrequencyHz: freqHz, sampleRate: sampleRate))
                totalDB += 20.0 * log10(mag)
            }
        }
        return totalDB.isFinite ? totalDB : 0.0
    }
}

// MARK: - Lock-Free Generation-Stamped Snapshot Bridge

nonisolated struct PEQBandPOD {
    var enabled: Bool = false
    var typeRaw: Int32 = 0
    var routingRaw: Int32 = 0
    var freqHz: Double = 1_000.0
    var gainDB: Double = 0.0
    var q: Double = 1.4
}

nonisolated struct PEQSnapshotHeader {
    var eqEnabled: Bool = false
    var toneEnabled: Bool = false
    var eqPreampLinear: Double = 1.0
    var bassDB: Double = 0.0
    var trebleDB: Double = 0.0
    var bandCount: Int = 0
}

/// Lock-free single-producer-friendly (writer-serialized) / wait-free audio-thread snapshot publisher.
/// Uses a generation-stamped double buffer (`Atomic<UInt64>`) with odd=writing / even=committed semantics.
/// Audio thread never blocks, spins, or allocates.
nonisolated final class PEQDSPState: @unchecked Sendable {
    private let writerLock = NSLock()
    private let generation = Atomic<UInt64>(0)
    private let activeSlot = Atomic<Int>(0)

    private let headers: UnsafeMutablePointer<PEQSnapshotHeader>
    private let bandPools: (UnsafeMutablePointer<PEQBandPOD>, UnsafeMutablePointer<PEQBandPOD>)

    init() {
        headers = .allocate(capacity: 2)
        headers.initialize(repeating: PEQSnapshotHeader(), count: 2)

        let p0 = UnsafeMutablePointer<PEQBandPOD>.allocate(capacity: PEQConstants.maxBands)
        p0.initialize(repeating: PEQBandPOD(), count: PEQConstants.maxBands)
        let p1 = UnsafeMutablePointer<PEQBandPOD>.allocate(capacity: PEQConstants.maxBands)
        p1.initialize(repeating: PEQBandPOD(), count: PEQConstants.maxBands)
        bandPools = (p0, p1)
    }

    deinit {
        bandPools.0.deinitialize(count: PEQConstants.maxBands)
        bandPools.0.deallocate()
        bandPools.1.deinitialize(count: PEQConstants.maxBands)
        bandPools.1.deallocate()
        headers.deinitialize(count: 2)
        headers.deallocate()
    }

    func update(parameters: PEQParameters) {
        let p = parameters.sanitized()
        let preampLin = pow(10.0, p.eqPreampDB / 20.0)

        writerLock.lock()
        defer { writerLock.unlock() }

        let nextSlot = 1 - activeSlot.load(ordering: .relaxed)
        let genStart = generation.load(ordering: .relaxed)
        // Mark generation odd while publishing into the inactive slot.
        generation.store(genStart &+ 1, ordering: .releasing)

        let destBands = nextSlot == 0 ? bandPools.0 : bandPools.1
        let count = min(PEQConstants.maxBands, p.bands.count)
        for i in 0..<count {
            let b = p.bands[i]
            destBands[i] = PEQBandPOD(
                enabled: b.enabled,
                typeRaw: b.type.rawIndex,
                routingRaw: b.routing.rawIndex,
                freqHz: b.freqHz,
                gainDB: b.gainDB,
                q: b.q
            )
        }
        headers[nextSlot] = PEQSnapshotHeader(
            eqEnabled: p.eqEnabled,
            toneEnabled: p.toneEnabled,
            eqPreampLinear: preampLin.isFinite ? preampLin : 1.0,
            bassDB: p.bassDB,
            trebleDB: p.trebleDB,
            bandCount: count
        )

        activeSlot.store(nextSlot, ordering: .releasing)
        // Commit even generation number after data & activeSlot are published.
        generation.store(genStart &+ 2, ordering: .releasing)
    }

    /// Wait-free, allocation-free read for the audio render thread.
    /// Returns `true` if a newer coherent snapshot was copied into `outHeader` and `outBands`.
    @inline(__always)
    func tryReadUpdate(
        lastGeneration: inout UInt64,
        outHeader: inout PEQSnapshotHeader,
        outBands: UnsafeMutablePointer<PEQBandPOD>
    ) -> Bool {
        let g1 = generation.load(ordering: .acquiring)
        if g1 == lastGeneration || (g1 & 1) != 0 {
            return false
        }

        let slot = activeSlot.load(ordering: .acquiring)
        let srcHeader = headers[slot]
        let srcBands = slot == 0 ? bandPools.0 : bandPools.1
        let count = min(PEQConstants.maxBands, max(0, srcHeader.bandCount))

        var tempBandsCopied = false
        if count > 0 {
            outBands.update(from: srcBands, count: count)
            tempBandsCopied = true
        }
        let g2 = generation.load(ordering: .acquiring)
        guard g1 == g2 else {
            return false
        }

        _ = tempBandsCopied
        outHeader = srcHeader
        lastGeneration = g2
        return true
    }
}

// MARK: - Pre-Allocated 64-Bit Parametric EQ & Tone Kernel

nonisolated private struct BiquadTDF2State {
    var z1: Double = 0.0
    var z2: Double = 0.0

    @inline(__always)
    mutating func process(_ x: Double, coeffs: RBJBiquadCoefficients) -> Double {
        let y = coeffs.b0 * x + z1
        var nz1 = coeffs.b1 * x - coeffs.a1 * y + z2
        var nz2 = coeffs.b2 * x - coeffs.a2 * y
        if !nz1.isFinite || abs(nz1) < 1e-24 { nz1 = 0.0 }
        if !nz2.isFinite || abs(nz2) < 1e-24 { nz2 = 0.0 }
        z1 = nz1
        z2 = nz2
        return y.isFinite ? y : x
    }

    mutating func reset() {
        z1 = 0.0
        z2 = 0.0
    }
}

nonisolated private struct PEQBandSlot {
    var config = PEQBandPOD()
    var coeffs = RBJBiquadCoefficients.identity
    var routing: PEQChannelRouting = .stereo
    // 2 states for stereo (or M/S), or up to maxChannels for stereo-linked multichannel paths.
    var s0 = BiquadTDF2State()
    var s1 = BiquadTDF2State()
    var s2 = BiquadTDF2State()
    var s3 = BiquadTDF2State()
    var s4 = BiquadTDF2State()
    var s5 = BiquadTDF2State()
    var s6 = BiquadTDF2State()
    var s7 = BiquadTDF2State()

    mutating func resetStates() {
        s0.reset()
        s1.reset()
        s2.reset()
        s3.reset()
        s4.reset()
        s5.reset()
        s6.reset()
        s7.reset()
    }

    @inline(__always)
    mutating func processChannel(_ x: Double, channel: Int) -> Double {
        switch channel {
        case 0: s0.process(x, coeffs: coeffs)
        case 1: s1.process(x, coeffs: coeffs)
        case 2: s2.process(x, coeffs: coeffs)
        case 3: s3.process(x, coeffs: coeffs)
        case 4: s4.process(x, coeffs: coeffs)
        case 5: s5.process(x, coeffs: coeffs)
        case 6: s6.process(x, coeffs: coeffs)
        case 7: s7.process(x, coeffs: coeffs)
        default: x
        }
    }
}

/// Real-time 64-bit Double-precision RBJ Parametric EQ & Independent Tone Shelf Kernel.
/// Pre-allocates a fixed pool of 32 parametric band slots + 2 Tone shelf slots in `init()`,
/// with matching `.deallocate()` in `deinit`. Zero heap allocations or locks in render.
nonisolated final class ParametricEQKernel: @unchecked Sendable {
    static let maxBands = PEQConstants.maxBands
    static let toneBandCount = 2 // Bass (100 Hz low shelf) + Treble (10 kHz high shelf)
    static let maxChannels = 8

    // Fixed pre-allocated pools: 32 parametric + 2 Tone shelves + staging band POD array.
    private let bandSlots: UnsafeMutablePointer<PEQBandSlot>
    private let toneSlots: UnsafeMutablePointer<PEQBandSlot>
    private let stagingBands: UnsafeMutablePointer<PEQBandPOD>
    private let activeBandIndices: UnsafeMutablePointer<Int>

    private var sampleRate: Double = 48_000.0
    private var lastAppliedGeneration: UInt64 = 0
    private var currentHeader = PEQSnapshotHeader()

    private var activeBandCount: Int = 0
    private var hasActiveMidSideBand: Bool = false
    private var hasActiveStereoOrLRBand: Bool = false

    // Smoothing (~4 ms one-pole) for preamp & eq/tone engagement.
    private var smoothCoeff: Double = 1.0 - exp(-1.0 / (0.004 * 48_000.0))
    private var currentPreampGain: Double = 1.0
    private var currentEQMix: Double = 0.0
    private var currentToneMix: Double = 0.0

    init() {
        bandSlots = .allocate(capacity: Self.maxBands)
        bandSlots.initialize(repeating: PEQBandSlot(), count: Self.maxBands)

        toneSlots = .allocate(capacity: Self.toneBandCount)
        toneSlots.initialize(repeating: PEQBandSlot(), count: Self.toneBandCount)

        stagingBands = .allocate(capacity: Self.maxBands)
        stagingBands.initialize(repeating: PEQBandPOD(), count: Self.maxBands)

        activeBandIndices = .allocate(capacity: Self.maxBands)
        activeBandIndices.initialize(repeating: 0, count: Self.maxBands)

        configure(sampleRate: 48_000.0)
    }

    deinit {
        activeBandIndices.deinitialize(count: Self.maxBands)
        activeBandIndices.deallocate()

        stagingBands.deinitialize(count: Self.maxBands)
        stagingBands.deallocate()

        toneSlots.deinitialize(count: Self.toneBandCount)
        toneSlots.deallocate()

        bandSlots.deinitialize(count: Self.maxBands)
        bandSlots.deallocate()
    }

    func configure(sampleRate: Double) {
        let sr = (sampleRate.isFinite && sampleRate > 0.0) ? sampleRate : 48_000.0
        let changed = abs(sr - self.sampleRate) > 0.5
        self.sampleRate = sr
        self.smoothCoeff = 1.0 - exp(-1.0 / (0.004 * sr))

        recomputeAllCoefficients()
        if changed {
            resetFilterStates()
        }
    }

    func resetFilterStates() {
        for i in 0..<Self.maxBands {
            bandSlots[i].resetStates()
        }
        for i in 0..<Self.toneBandCount {
            toneSlots[i].resetStates()
        }
        currentPreampGain = currentHeader.eqEnabled ? currentHeader.eqPreampLinear : 1.0
        currentEQMix = currentHeader.eqEnabled ? 1.0 : 0.0
        currentToneMix = currentHeader.toneEnabled ? 1.0 : 0.0
    }

    /// Synchronously applies a `PEQParameters` snapshot (used for offline testing and `snapToTargets`).
    func applyParameters(_ parameters: PEQParameters, snapSmoothing: Bool = false) {
        let p = parameters.sanitized()
        let count = min(Self.maxBands, p.bands.count)
        let preampLin = pow(10.0, p.eqPreampDB / 20.0)

        currentHeader = PEQSnapshotHeader(
            eqEnabled: p.eqEnabled,
            toneEnabled: p.toneEnabled,
            eqPreampLinear: preampLin.isFinite ? preampLin : 1.0,
            bassDB: p.bassDB,
            trebleDB: p.trebleDB,
            bandCount: count
        )

        for i in 0..<Self.maxBands {
            if i < count {
                let b = p.bands[i]
                stagingBands[i] = PEQBandPOD(
                    enabled: b.enabled,
                    typeRaw: b.type.rawIndex,
                    routingRaw: b.routing.rawIndex,
                    freqHz: b.freqHz,
                    gainDB: b.gainDB,
                    q: b.q
                )
            } else {
                stagingBands[i] = PEQBandPOD()
            }
        }

        recomputeFromStaging()

        if snapSmoothing {
            currentPreampGain = p.eqEnabled ? currentHeader.eqPreampLinear : 1.0
            currentEQMix = p.eqEnabled ? 1.0 : 0.0
            currentToneMix = p.toneEnabled ? 1.0 : 0.0
        }
    }

    func snapToState(_ state: PEQDSPState) {
        _ = state.tryReadUpdate(
            lastGeneration: &lastAppliedGeneration,
            outHeader: &currentHeader,
            outBands: stagingBands
        )
        recomputeFromStaging()
        resetFilterStates()
    }

    /// Pulls any newer lock-free snapshot from `state` (wait-free, zero allocations).
    @inline(__always)
    func syncFromState(_ state: PEQDSPState) {
        if state.tryReadUpdate(
            lastGeneration: &lastAppliedGeneration,
            outHeader: &currentHeader,
            outBands: stagingBands
        ) {
            recomputeFromStaging()
        }
    }

    private func recomputeFromStaging() {
        let count = min(Self.maxBands, max(0, currentHeader.bandCount))
        for i in 0..<Self.maxBands {
            if i < count {
                bandSlots[i].config = stagingBands[i]
            } else {
                bandSlots[i].config = PEQBandPOD()
            }
        }
        recomputeAllCoefficients()
    }

    private func recomputeAllCoefficients() {
        let sr = self.sampleRate
        let count = min(Self.maxBands, max(0, currentHeader.bandCount))
        var activeCount = 0
        var anyMidSide = false
        var anyStereoOrLR = false

        for i in 0..<Self.maxBands {
            if i < count {
                let cfg = bandSlots[i].config
                let type = PEQFilterType.fromRawIndex(cfg.typeRaw)
                let routing = PEQChannelRouting.fromRawIndex(cfg.routingRaw)
                let coeffs = RBJBiquadCoefficients.compute(
                    type: type,
                    freqHz: cfg.freqHz,
                    gainDB: cfg.gainDB,
                    q: cfg.q,
                    sampleRate: sr,
                    enabled: cfg.enabled
                )
                bandSlots[i].coeffs = coeffs
                bandSlots[i].routing = routing
                if !coeffs.isBypassed {
                    activeBandIndices[activeCount] = i
                    activeCount += 1
                    if routing == .mid || routing == .side {
                        anyMidSide = true
                    } else {
                        anyStereoOrLR = true
                    }
                } else {
                    bandSlots[i].resetStates()
                }
            } else {
                bandSlots[i].coeffs = .identity
                bandSlots[i].routing = .stereo
                bandSlots[i].resetStates()
            }
        }

        activeBandCount = activeCount
        hasActiveMidSideBand = anyMidSide
        hasActiveStereoOrLRBand = anyStereoOrLR

        // Independent Tone shelves: Bass @ 100 Hz low shelf, Treble @ 10 kHz high shelf.
        let bassCoeffs = RBJBiquadCoefficients.compute(
            type: .lowShelf,
            freqHz: PEQConstants.bassShelfFreqHz,
            gainDB: currentHeader.bassDB,
            q: PEQConstants.toneShelfQ,
            sampleRate: sr,
            enabled: abs(currentHeader.bassDB) > 1e-6
        )
        toneSlots[0].coeffs = bassCoeffs
        toneSlots[0].routing = .stereo
        if bassCoeffs.isBypassed {
            toneSlots[0].resetStates()
        }

        let trebleCoeffs = RBJBiquadCoefficients.compute(
            type: .highShelf,
            freqHz: PEQConstants.trebleShelfFreqHz,
            gainDB: currentHeader.trebleDB,
            q: PEQConstants.toneShelfQ,
            sampleRate: sr,
            enabled: abs(currentHeader.trebleDB) > 1e-6
        )
        toneSlots[1].coeffs = trebleCoeffs
        toneSlots[1].routing = .stereo
        if trebleCoeffs.isBypassed {
            toneSlots[1].resetStates()
        }
    }

    /// Processes `channelCount` non-interleaved Float32 buffers in-place at `offset` for `frameCount` frames.
    /// Internally runs 64-bit Double Transposed Direct Form II biquads and converts only at the Float boundary.
    func processInPlace(
        channels: UnsafePointer<UnsafeMutablePointer<Float>>,
        channelCount: Int,
        offset: Int,
        frameCount: Int
    ) {
        guard frameCount > 0, channelCount > 0 else { return }

        let targetEQMix: Double = currentHeader.eqEnabled ? 1.0 : 0.0
        let targetToneMix: Double = currentHeader.toneEnabled ? 1.0 : 0.0
        let targetPreamp: Double = currentHeader.eqEnabled ? currentHeader.eqPreampLinear : 1.0

        let eqActive = targetEQMix > 0.0 || currentEQMix > 1e-6 || abs(currentPreampGain - 1.0) > 1e-6
        let bassActive = !toneSlots[0].coeffs.isBypassed
        let trebleActive = !toneSlots[1].coeffs.isBypassed
        let toneActive = (bassActive || trebleActive) && (targetToneMix > 0.0 || currentToneMix > 1e-6)

        // Bit-exact fast path when both PEQ and Tone are fully bypassed and settled.
        if !eqActive && !toneActive {
            currentPreampGain = 1.0
            currentEQMix = 0.0
            currentToneMix = 0.0
            return
        }

        let sc = smoothCoeff
        let nBands = activeBandCount
        let doMidSide = channelCount == 2 && hasActiveMidSideBand && nBands > 0

        if channelCount == 2 {
            let lPtr = channels[0].advanced(by: offset)
            let rPtr = channels[1].advanced(by: offset)

            for i in 0..<frameCount {
                currentPreampGain += sc * (targetPreamp - currentPreampGain)
                currentEQMix += sc * (targetEQMix - currentEQMix)
                currentToneMix += sc * (targetToneMix - currentToneMix)

                var l = Double(lPtr[i])
                var r = Double(rPtr[i])

                // 1. Parametric EQ stage (with Preamp & optional M/S routing)
                if eqActive {
                    let dryL = l
                    let dryR = r
                    var wetL = dryL * currentPreampGain
                    var wetR = dryR * currentPreampGain

                    if nBands > 0 {
                        // First apply Stereo / Left / Right bands in L/R domain
                        if hasActiveStereoOrLRBand {
                            for k in 0..<nBands {
                                let idx = activeBandIndices[k]
                                let routing = bandSlots[idx].routing
                                if routing == .stereo {
                                    wetL = bandSlots[idx].s0.process(wetL, coeffs: bandSlots[idx].coeffs)
                                    wetR = bandSlots[idx].s1.process(wetR, coeffs: bandSlots[idx].coeffs)
                                } else if routing == .left {
                                    wetL = bandSlots[idx].s0.process(wetL, coeffs: bandSlots[idx].coeffs)
                                } else if routing == .right {
                                    wetR = bandSlots[idx].s1.process(wetR, coeffs: bandSlots[idx].coeffs)
                                }
                            }
                        }

                        // Compute exact M/S only when at least one Mid/Side band is active
                        if doMidSide {
                            var m = 0.5 * (wetL + wetR)
                            var s = 0.5 * (wetL - wetR)
                            for k in 0..<nBands {
                                let idx = activeBandIndices[k]
                                let routing = bandSlots[idx].routing
                                if routing == .mid {
                                    m = bandSlots[idx].s0.process(m, coeffs: bandSlots[idx].coeffs)
                                } else if routing == .side {
                                    s = bandSlots[idx].s1.process(s, coeffs: bandSlots[idx].coeffs)
                                }
                            }
                            wetL = m + s
                            wetR = m - s
                        }
                    }

                    l = dryL + currentEQMix * (wetL - dryL)
                    r = dryR + currentEQMix * (wetR - dryR)
                }

                // 2. Independent Tone stage (100 Hz Low Shelf + 10 kHz High Shelf)
                if toneActive {
                    let dryL = l
                    let dryR = r
                    var wetL = dryL
                    var wetR = dryR

                    if bassActive {
                        wetL = toneSlots[0].s0.process(wetL, coeffs: toneSlots[0].coeffs)
                        wetR = toneSlots[0].s1.process(wetR, coeffs: toneSlots[0].coeffs)
                    }
                    if trebleActive {
                        wetL = toneSlots[1].s0.process(wetL, coeffs: toneSlots[1].coeffs)
                        wetR = toneSlots[1].s1.process(wetR, coeffs: toneSlots[1].coeffs)
                    }

                    l = dryL + currentToneMix * (wetL - dryL)
                    r = dryR + currentToneMix * (wetR - dryR)
                }

                lPtr[i] = Float(l.isFinite ? l : 0.0)
                rPtr[i] = Float(r.isFinite ? r : 0.0)
            }
        } else {
            let safeCh = min(channelCount, Self.maxChannels)
            for i in 0..<frameCount {
                currentPreampGain += sc * (targetPreamp - currentPreampGain)
                currentEQMix += sc * (targetEQMix - currentEQMix)
                currentToneMix += sc * (targetToneMix - currentToneMix)

                for c in 0..<safeCh {
                    let ptr = channels[c].advanced(by: offset)
                    var x = Double(ptr[i])

                    if eqActive {
                        let dry = x
                        var wet = dry * currentPreampGain
                        for k in 0..<nBands {
                            let idx = activeBandIndices[k]
                            let routing = bandSlots[idx].routing
                            if routing == .stereo || routing == .mid || (routing == .left && c == 0) || (routing == .right && c == 1) {
                                wet = bandSlots[idx].processChannel(wet, channel: c)
                            }
                        }
                        x = dry + currentEQMix * (wet - dry)
                    }

                    if toneActive {
                        let dry = x
                        var wet = dry
                        if bassActive {
                            wet = toneSlots[0].processChannel(wet, channel: c)
                        }
                        if trebleActive {
                            wet = toneSlots[1].processChannel(wet, channel: c)
                        }
                        x = dry + currentToneMix * (wet - dry)
                    }

                    ptr[i] = Float(x.isFinite ? x : 0.0)
                }
            }
        }

        // Snap tiny residuals to exact resting values to unlock fast path.
        if abs(currentEQMix - targetEQMix) < 1e-6 { currentEQMix = targetEQMix }
        if abs(currentToneMix - targetToneMix) < 1e-6 { currentToneMix = targetToneMix }
        if abs(currentPreampGain - targetPreamp) < 1e-6 { currentPreampGain = targetPreamp }
    }
}
