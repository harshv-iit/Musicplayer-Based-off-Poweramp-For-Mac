//
//  ISO226LoudnessDSP.swift
//  PowerampMac
//
//  ISO 226:2023 (3rd Edition) Adaptive Equal-Loudness Compensation (Stage 3):
//  - Settings model & UserDefaults persistence with full sanitization
//  - CoreAudio system-volume observer with hot-plug rebinding & debouncing
//  - Official ISO 226:2023 29-band differential loudness curve calculator
//  - Fast deterministic 4-band damped Gauss-Newton RBJ biquad fitter
//  - Lock-free generation-stamped atomic double buffer & 64-bit TDF-II DSP kernel
//

import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

// MARK: - Domain Model & Persistence

nonisolated enum ISO226CompensationMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case quietOnly
    case bidirectional
    case loudOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .quietOnly: "Quiet Only"
        case .bidirectional: "Bidirectional"
        case .loudOnly: "Loud Only"
        }
    }

    var shortName: String {
        switch self {
        case .quietOnly: "QUIET"
        case .bidirectional: "BI-DIR"
        case .loudOnly: "LOUD"
        }
    }
}

nonisolated struct ISO226LoudnessSettings: Codable, Equatable, Sendable {
    static let manualSPLRange: ClosedRange<Double> = 40.0...110.0
    static let calibrationSPLRange: ClosedRange<Double> = 70.0...130.0
    static let programOffsetDBRange: ClosedRange<Double> = -30.0...0.0
    static let referencePhonRange: ClosedRange<Double> = 60.0...95.0
    static let strengthPercentRange: ClosedRange<Double> = 0.0...150.0
    static let bandScalePercentRange: ClosedRange<Double> = 0.0...150.0
    static let maxBoostDBRange: ClosedRange<Double> = 0.0...18.0
    static let maxCutDBRange: ClosedRange<Double> = -12.0...0.0
    static let smoothingMsRange: ClosedRange<Double> = 10.0...250.0

    var enabled: Bool = false
    var useManualSPL: Bool = false
    var manualSPL: Double = 78.0
    var trackAppVolume: Bool = true
    var trackSystemVolume: Bool = true
    var trackReplayGain: Bool = true
    var calibrationSPL: Double = 105.0
    var programOffsetDB: Double = -18.0
    var referencePhon: Double = 83.0
    var strengthPercent: Double = 100.0
    var compensationMode: ISO226CompensationMode = .quietOnly
    var bassEnabled: Bool = true
    var bassScalePercent: Double = 100.0
    var trebleEnabled: Bool = true
    var trebleScalePercent: Double = 100.0
    var maxBoostDB: Double = 12.0
    var maxCutDB: Double = -6.0
    var autoHeadroom: Bool = true
    var smoothingMs: Double = 40.0

    static let `default` = ISO226LoudnessSettings()

    private static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    func sanitized() -> ISO226LoudnessSettings {
        ISO226LoudnessSettings(
            enabled: enabled,
            useManualSPL: useManualSPL,
            manualSPL: Self.clamp(manualSPL, to: Self.manualSPLRange, fallback: 78.0),
            trackAppVolume: trackAppVolume,
            trackSystemVolume: trackSystemVolume,
            trackReplayGain: trackReplayGain,
            calibrationSPL: Self.clamp(calibrationSPL, to: Self.calibrationSPLRange, fallback: 105.0),
            programOffsetDB: Self.clamp(programOffsetDB, to: Self.programOffsetDBRange, fallback: -18.0),
            referencePhon: Self.clamp(referencePhon, to: Self.referencePhonRange, fallback: 83.0),
            strengthPercent: Self.clamp(strengthPercent, to: Self.strengthPercentRange, fallback: 100.0),
            compensationMode: compensationMode,
            bassEnabled: bassEnabled,
            bassScalePercent: Self.clamp(bassScalePercent, to: Self.bandScalePercentRange, fallback: 100.0),
            trebleEnabled: trebleEnabled,
            trebleScalePercent: Self.clamp(trebleScalePercent, to: Self.bandScalePercentRange, fallback: 100.0),
            maxBoostDB: Self.clamp(maxBoostDB, to: Self.maxBoostDBRange, fallback: 12.0),
            maxCutDB: Self.clamp(maxCutDB, to: Self.maxCutDBRange, fallback: -6.0),
            autoHeadroom: autoHeadroom,
            smoothingMs: Self.clamp(smoothingMs, to: Self.smoothingMsRange, fallback: 40.0)
        )
    }

    private enum Keys {
        static let enabled = "PowerampMac.iso226.enabled"
        static let useManualSPL = "PowerampMac.iso226.useManualSPL"
        static let manualSPL = "PowerampMac.iso226.manualSPL"
        static let trackAppVolume = "PowerampMac.iso226.trackAppVolume"
        static let trackSystemVolume = "PowerampMac.iso226.trackSystemVolume"
        static let trackReplayGain = "PowerampMac.iso226.trackReplayGain"
        static let calibrationSPL = "PowerampMac.iso226.calibrationSPL"
        static let programOffsetDB = "PowerampMac.iso226.programOffsetDB"
        static let referencePhon = "PowerampMac.iso226.referencePhon"
        static let strengthPercent = "PowerampMac.iso226.strengthPercent"
        static let compensationMode = "PowerampMac.iso226.compensationMode"
        static let bassEnabled = "PowerampMac.iso226.bassEnabled"
        static let bassScalePercent = "PowerampMac.iso226.bassScalePercent"
        static let trebleEnabled = "PowerampMac.iso226.trebleEnabled"
        static let trebleScalePercent = "PowerampMac.iso226.trebleScalePercent"
        static let maxBoostDB = "PowerampMac.iso226.maxBoostDB"
        static let maxCutDB = "PowerampMac.iso226.maxCutDB"
        static let autoHeadroom = "PowerampMac.iso226.autoHeadroom"
        static let smoothingMs = "PowerampMac.iso226.smoothingMs"
    }

    static func load(from defaults: UserDefaults = .standard) -> ISO226LoudnessSettings {
        var s = ISO226LoudnessSettings.default
        if defaults.object(forKey: Keys.enabled) != nil {
            s.enabled = defaults.bool(forKey: Keys.enabled)
        }
        if defaults.object(forKey: Keys.useManualSPL) != nil {
            s.useManualSPL = defaults.bool(forKey: Keys.useManualSPL)
        }
        if defaults.object(forKey: Keys.manualSPL) != nil {
            s.manualSPL = defaults.double(forKey: Keys.manualSPL)
        }
        if defaults.object(forKey: Keys.trackAppVolume) != nil {
            s.trackAppVolume = defaults.bool(forKey: Keys.trackAppVolume)
        }
        if defaults.object(forKey: Keys.trackSystemVolume) != nil {
            s.trackSystemVolume = defaults.bool(forKey: Keys.trackSystemVolume)
        }
        if defaults.object(forKey: Keys.trackReplayGain) != nil {
            s.trackReplayGain = defaults.bool(forKey: Keys.trackReplayGain)
        }
        if defaults.object(forKey: Keys.calibrationSPL) != nil {
            s.calibrationSPL = defaults.double(forKey: Keys.calibrationSPL)
        }
        if defaults.object(forKey: Keys.programOffsetDB) != nil {
            s.programOffsetDB = defaults.double(forKey: Keys.programOffsetDB)
        }
        if defaults.object(forKey: Keys.referencePhon) != nil {
            s.referencePhon = defaults.double(forKey: Keys.referencePhon)
        }
        if defaults.object(forKey: Keys.strengthPercent) != nil {
            s.strengthPercent = defaults.double(forKey: Keys.strengthPercent)
        }
        if let rawMode = defaults.string(forKey: Keys.compensationMode),
           let parsed = ISO226CompensationMode(rawValue: rawMode) {
            s.compensationMode = parsed
        }
        if defaults.object(forKey: Keys.bassEnabled) != nil {
            s.bassEnabled = defaults.bool(forKey: Keys.bassEnabled)
        }
        if defaults.object(forKey: Keys.bassScalePercent) != nil {
            s.bassScalePercent = defaults.double(forKey: Keys.bassScalePercent)
        }
        if defaults.object(forKey: Keys.trebleEnabled) != nil {
            s.trebleEnabled = defaults.bool(forKey: Keys.trebleEnabled)
        }
        if defaults.object(forKey: Keys.trebleScalePercent) != nil {
            s.trebleScalePercent = defaults.double(forKey: Keys.trebleScalePercent)
        }
        if defaults.object(forKey: Keys.maxBoostDB) != nil {
            s.maxBoostDB = defaults.double(forKey: Keys.maxBoostDB)
        }
        if defaults.object(forKey: Keys.maxCutDB) != nil {
            s.maxCutDB = defaults.double(forKey: Keys.maxCutDB)
        }
        if defaults.object(forKey: Keys.autoHeadroom) != nil {
            s.autoHeadroom = defaults.bool(forKey: Keys.autoHeadroom)
        }
        if defaults.object(forKey: Keys.smoothingMs) != nil {
            s.smoothingMs = defaults.double(forKey: Keys.smoothingMs)
        }
        return s.sanitized()
    }

    func save(to defaults: UserDefaults = .standard) {
        let clean = sanitized()
        defaults.set(clean.enabled, forKey: Keys.enabled)
        defaults.set(clean.useManualSPL, forKey: Keys.useManualSPL)
        defaults.set(clean.manualSPL, forKey: Keys.manualSPL)
        defaults.set(clean.trackAppVolume, forKey: Keys.trackAppVolume)
        defaults.set(clean.trackSystemVolume, forKey: Keys.trackSystemVolume)
        defaults.set(clean.trackReplayGain, forKey: Keys.trackReplayGain)
        defaults.set(clean.calibrationSPL, forKey: Keys.calibrationSPL)
        defaults.set(clean.programOffsetDB, forKey: Keys.programOffsetDB)
        defaults.set(clean.referencePhon, forKey: Keys.referencePhon)
        defaults.set(clean.strengthPercent, forKey: Keys.strengthPercent)
        defaults.set(clean.compensationMode.rawValue, forKey: Keys.compensationMode)
        defaults.set(clean.bassEnabled, forKey: Keys.bassEnabled)
        defaults.set(clean.bassScalePercent, forKey: Keys.bassScalePercent)
        defaults.set(clean.trebleEnabled, forKey: Keys.trebleEnabled)
        defaults.set(clean.trebleScalePercent, forKey: Keys.trebleScalePercent)
        defaults.set(clean.maxBoostDB, forKey: Keys.maxBoostDB)
        defaults.set(clean.maxCutDB, forKey: Keys.maxCutDB)
        defaults.set(clean.autoHeadroom, forKey: Keys.autoHeadroom)
        defaults.set(clean.smoothingMs, forKey: Keys.smoothingMs)
    }
}

// MARK: - CoreAudio System Volume Observer

/// Tracks the active macOS default output device's volume via CoreAudio with hot-plug rebinding
/// and debounced callbacks so volume-slider drags never flood the DSP thread.
nonisolated final class SystemVolumeObserver: @unchecked Sendable {
    enum DBSource: String, Equatable, Sendable {
        case hardwareDecibels
        case scalarToDecibels
        case scalarFallback
        case unavailable

        var label: String {
            switch self {
            case .hardwareDecibels: "CoreAudio dB"
            case .scalarToDecibels: "CoreAudio v2db"
            case .scalarFallback: "Scalar est."
            case .unavailable: "Fixed / Unavailable"
            }
        }
    }

    struct Reading: Equatable, Sendable {
        let isAvailable: Bool
        let isMuted: Bool
        let scalarVolume: Double
        let volumeDB: Double
        let deviceName: String
        let dbSource: DBSource

        static let unavailable = Reading(
            isAvailable: false,
            isMuted: false,
            scalarVolume: 1.0,
            volumeDB: 0.0,
            deviceName: "Fixed / Unavailable",
            dbSource: .unavailable
        )
    }

    static let muteFloorDB: Double = -60.0

    var onVolumeChanged: ((Reading) -> Void)?
    var onOutputDeviceChanged: ((_ deviceID: AudioObjectID, _ deviceName: String) -> Void)?

    private let queue = DispatchQueue(label: "com.powerampmac.iso226.sysvol")
    private var defaultDeviceListenerBlock: AudioObjectPropertyListenerBlock?
    private var deviceVolumeListenerBlock: AudioObjectPropertyListenerBlock?
    private var deviceMuteListenerBlock: AudioObjectPropertyListenerBlock?
    private var observedDeviceID: AudioObjectID = kAudioObjectUnknown
    private var observedVolumeChannel: UInt32 = kAudioObjectPropertyElementMain
    private var observedVolumeSelector: AudioObjectPropertySelector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
    private var usesVirtualMainVolume = false
    private var isMonitoringMute = false
    private var pendingDebounceWork: DispatchWorkItem?
    private var _currentReading: Reading = .unavailable
    private var _publishedDeviceID: AudioObjectID = kAudioObjectUnknown
    private let readingLock = NSLock()

    var currentObservedDeviceID: AudioObjectID {
        readingLock.lock()
        defer { readingLock.unlock() }
        return _publishedDeviceID
    }

    var currentReading: Reading {
        readingLock.lock()
        defer { readingLock.unlock() }
        return _currentReading
    }

    var isAvailable: Bool { currentReading.isAvailable }
    var volumeDB: Double { currentReading.volumeDB }

    init(autoStart: Bool = true) {
        if autoStart {
            start()
        }
    }

    deinit {
        stop()
    }

    func start() {
        queue.sync {
            guard defaultDeviceListenerBlock == nil else { return }

            var defaultAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )

            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.queue.async {
                    self?.rebindToDefaultOutputDevice()
                }
            }
            let status = AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defaultAddress,
                queue,
                block
            )
            if status == noErr {
                defaultDeviceListenerBlock = block
            }
            rebindToDefaultOutputDevice()
        }
    }

    func stop() {
        queue.sync {
            pendingDebounceWork?.cancel()
            pendingDebounceWork = nil
            detachDeviceListeners()

            if let block = defaultDeviceListenerBlock {
                var defaultAddress = AudioObjectPropertyAddress(
                    mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                    mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain
                )
                AudioObjectRemovePropertyListenerBlock(
                    AudioObjectID(kAudioObjectSystemObject),
                    &defaultAddress,
                    queue,
                    block
                )
                defaultDeviceListenerBlock = nil
            }
        }
    }

    /// Converts a linear CoreAudio scalar volume in `[0.0, 1.0]` to a safe finite dB value
    /// (used only when the device does not support `kAudioDevicePropertyVolumeDecibels` or
    /// `kAudioDevicePropertyVolumeScalarToDecibels`).
    static func scalarToDB(_ scalar: Double, isMuted: Bool = false) -> Double {
        if isMuted || !scalar.isFinite || scalar <= 0.0 {
            return muteFloorDB
        }
        if scalar >= 0.9999 {
            return 0.0
        }
        return max(muteFloorDB, 20.0 * log10(min(1.0, scalar)))
    }

    /// Resolves real hardware attenuation in dB using strict priority:
    /// 1. `kAudioDevicePropertyVolumeDecibels` direct values (if non-empty and finite)
    /// 2. `kAudioDevicePropertyVolumeScalarToDecibels` conversion of the active scalar
    /// 3. Log-scalar fallback (`20 * log10(scalar)`) only if neither hardware property exists.
    static func resolveVolumeDB(
        directDecibels: [Double],
        scalarToDecibels: (Double) -> Double?,
        scalar: Double,
        isMuted: Bool
    ) -> (volumeDB: Double, source: DBSource) {
        if isMuted || !scalar.isFinite || scalar <= 0.0 {
            return (muteFloorDB, !directDecibels.isEmpty ? .hardwareDecibels : (scalarToDecibels(1.0) != nil ? .scalarToDecibels : .scalarFallback))
        }
        let validDirect = directDecibels.filter { $0.isFinite }
        if !validDirect.isEmpty {
            let avg = validDirect.reduce(0.0, +) / Double(validDirect.count)
            return (max(muteFloorDB, min(12.0, avg)), .hardwareDecibels)
        }
        let clampedScalar = max(0.0, min(1.0, scalar))
        if let converted = scalarToDecibels(clampedScalar), converted.isFinite {
            return (max(muteFloorDB, min(12.0, converted)), .scalarToDecibels)
        }
        return (scalarToDB(clampedScalar, isMuted: false), .scalarFallback)
    }

    private func rebindToDefaultOutputDevice() {
        detachDeviceListeners()

        let deviceID = Self.fetchDefaultOutputDeviceID()
        guard deviceID != kAudioObjectUnknown else {
            publishReading(.unavailable, debounce: false)
            return
        }

        observedDeviceID = deviceID
        let deviceName = Self.fetchDeviceName(deviceID) ?? "Output Device"
        readingLock.lock()
        _publishedDeviceID = deviceID
        readingLock.unlock()
        onOutputDeviceChanged?(deviceID, deviceName)

        // Observe primary volume property: VirtualMainVolume -> VolumeScalar (ch 1/2) -> VolumeDecibels (ch 0/1/2).
        var virtualAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )

        if AudioObjectHasProperty(deviceID, &virtualAddr) {
            usesVirtualMainVolume = true
            observedVolumeSelector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
            observedVolumeChannel = kAudioObjectPropertyElementMain
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.scheduleDebouncedRefresh(deviceName: deviceName)
            }
            if AudioObjectAddPropertyListenerBlock(deviceID, &virtualAddr, queue, block) == noErr {
                deviceVolumeListenerBlock = block
            }
        } else {
            usesVirtualMainVolume = false
            var attached = false
            let candidates: [(AudioObjectPropertySelector, UInt32)] = [
                (kAudioDevicePropertyVolumeScalar, 1),
                (kAudioDevicePropertyVolumeScalar, 2),
                (kAudioDevicePropertyVolumeDecibels, 0),
                (kAudioDevicePropertyVolumeDecibels, 1),
                (kAudioDevicePropertyVolumeDecibels, 2)
            ]
            for (selector, ch) in candidates {
                var addr = AudioObjectPropertyAddress(
                    mSelector: selector,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: ch
                )
                guard AudioObjectHasProperty(deviceID, &addr) else { continue }
                observedVolumeSelector = selector
                observedVolumeChannel = ch
                let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                    self?.scheduleDebouncedRefresh(deviceName: deviceName)
                }
                if AudioObjectAddPropertyListenerBlock(deviceID, &addr, queue, block) == noErr {
                    deviceVolumeListenerBlock = block
                }
                attached = true
                break
            }
            if !attached {
                // Fixed-volume DAC / HDMI / aggregate with no controllable volume.
                publishReading(
                    Reading(
                        isAvailable: false,
                        isMuted: false,
                        scalarVolume: 1.0,
                        volumeDB: 0.0,
                        deviceName: deviceName,
                        dbSource: .unavailable
                    ),
                    debounce: false
                )
                return
            }
        }

        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &muteAddr) {
            isMonitoringMute = true
            let muteBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.scheduleDebouncedRefresh(deviceName: deviceName)
            }
            if AudioObjectAddPropertyListenerBlock(deviceID, &muteAddr, queue, muteBlock) == noErr {
                deviceMuteListenerBlock = muteBlock
            }
        }

        let reading = readDeviceVolume(deviceID: deviceID, deviceName: deviceName)
        publishReading(reading, debounce: false)
    }

    private func detachDeviceListeners() {
        let deviceID = observedDeviceID
        guard deviceID != kAudioObjectUnknown else { return }

        if let block = deviceVolumeListenerBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: observedVolumeSelector,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: observedVolumeChannel
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &addr, queue, block)
            deviceVolumeListenerBlock = nil
        }

        if let muteBlock = deviceMuteListenerBlock, isMonitoringMute {
            var muteAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(deviceID, &muteAddr, queue, muteBlock)
            deviceMuteListenerBlock = nil
            isMonitoringMute = false
        }

        observedDeviceID = kAudioObjectUnknown
    }

    private func scheduleDebouncedRefresh(deviceName: String) {
        pendingDebounceWork?.cancel()
        let deviceID = observedDeviceID
        guard deviceID != kAudioObjectUnknown else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.observedDeviceID == deviceID else { return }
            let reading = self.readDeviceVolume(deviceID: deviceID, deviceName: deviceName)
            self.publishReading(reading, debounce: false)
        }
        pendingDebounceWork = work
        queue.asyncAfter(deadline: .now() + .milliseconds(35), execute: work)
    }

    private func readDeviceVolume(deviceID: AudioObjectID, deviceName: String) -> Reading {
        var muted = false
        var muteAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(deviceID, &muteAddr) {
            var muteVal: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(deviceID, &muteAddr, 0, nil, &size, &muteVal) == noErr {
                muted = (muteVal != 0)
            }
        }

        var hasScalar = false
        var scalarValue: Double = 1.0

        if usesVirtualMainVolume {
            var scalar: Float32 = 1.0
            var size = UInt32(MemoryLayout<Float32>.size)
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &scalar) == noErr,
               scalar.isFinite {
                scalarValue = Double(max(0.0, min(1.0, scalar)))
                hasScalar = true
            }
        }

        if !hasScalar {
            var sum: Double = 0.0
            var count = 0
            for ch: UInt32 in [0, 1, 2] {
                var addr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyVolumeScalar,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: ch
                )
                guard AudioObjectHasProperty(deviceID, &addr) else { continue }
                var scalar: Float32 = 1.0
                var size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &scalar) == noErr,
                   scalar.isFinite {
                    sum += Double(max(0.0, min(1.0, scalar)))
                    count += 1
                    if ch == 0 { break }
                }
            }
            if count > 0 {
                scalarValue = sum / Double(count)
                hasScalar = true
            }
        }

        // Read real hardware dB via kAudioDevicePropertyVolumeDecibels (elements 0, then 1/2).
        var directDBs: [Double] = []
        if let mainDB = Self.fetchVolumeDecibels(deviceID: deviceID, element: 0) {
            directDBs = [mainDB]
        } else {
            for ch: UInt32 in [1, 2] {
                if let chDB = Self.fetchVolumeDecibels(deviceID: deviceID, element: ch) {
                    directDBs.append(chDB)
                }
            }
        }

        let hasAnyHardwareDB = !directDBs.isEmpty
        if !hasScalar && !hasAnyHardwareDB {
            return Reading(
                isAvailable: false,
                isMuted: false,
                scalarVolume: 1.0,
                volumeDB: 0.0,
                deviceName: deviceName,
                dbSource: .unavailable
            )
        }

        let resolved = Self.resolveVolumeDB(
            directDecibels: directDBs,
            scalarToDecibels: { scalar in
                Self.convertScalarToDecibels(deviceID: deviceID, scalar: scalar)
            },
            scalar: hasScalar ? scalarValue : (directDBs.isEmpty ? 1.0 : 1.0),
            isMuted: muted
        )

        return Reading(
            isAvailable: true,
            isMuted: muted,
            scalarVolume: scalarValue,
            volumeDB: resolved.volumeDB,
            deviceName: deviceName,
            dbSource: resolved.source
        )
    }

    private static func fetchVolumeDecibels(deviceID: AudioObjectID, element: UInt32) -> Double? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeDecibels,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var db: Float32 = 0.0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &db) == noErr,
              db.isFinite else {
            return nil
        }
        return Double(db)
    }

    private static func convertScalarToDecibels(deviceID: AudioObjectID, scalar: Double) -> Double? {
        let clamped = Float32(max(0.0, min(1.0, scalar)))
        for ch: UInt32 in [0, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalarToDecibels,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: ch
            )
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var val: Float32 = clamped
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &val) == noErr,
               val.isFinite {
                return Double(val)
            }
        }
        return nil
    }

    private func publishReading(_ reading: Reading, debounce: Bool) {
        _ = debounce
        readingLock.lock()
        let changed = reading != _currentReading
        _currentReading = reading
        readingLock.unlock()

        if changed {
            onVolumeChanged?(reading)
        }
    }

    private static func fetchDefaultOutputDeviceID() -> AudioObjectID {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : kAudioObjectUnknown
    }

    private static func fetchDeviceName(_ deviceID: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var unmanagedName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &unmanagedName)
        guard status == noErr, let ref = unmanagedName?.takeRetainedValue() else { return nil }
        let name = (ref as String).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}

// MARK: - ISO 226:2023 (3rd Edition) Curve Calculator

nonisolated struct ISO226CurvePoint: Equatable, Sendable {
    let freqHz: Double
    let targetDB: Double
    let fittedDB: Double
}

nonisolated struct ISO226Readout: Equatable, Sendable {
    let enabled: Bool
    let estimatedSPL: Double
    let useManualSPL: Bool
    let calibrationSPL: Double
    let programOffsetDB: Double
    let referencePhon: Double
    let mode: ISO226CompensationMode
    let subDeltaDB: Double
    let lowMidDeltaDB: Double
    let presenceDeltaDB: Double
    let airDeltaDB: Double
    let maxPositivePeakDB: Double
    let autoHeadroomDB: Double
    let availableHeadroomDB: Double
    let stage1PreampDB: Double
    let peqPreampDB: Double
    let appVolDB: Double
    let systemVolDB: Double
    let systemVolAvailable: Bool
    let systemVolDeviceName: String
    let systemVolDBSource: SystemVolumeObserver.DBSource
    let rgDeltaDB: Double
    let effectiveAppVolDB: Double
    let effectiveSysVolDB: Double
    let effectiveRGDeltaDB: Double
    let bandGainsDB: [Double]
    let curvePoints: [ISO226CurvePoint]

    var isHeadroomActive: Bool {
        enabled && autoHeadroomDB < -0.05
    }

    static let defaultOff = ISO226Readout(
        enabled: false,
        estimatedSPL: 87.0,
        useManualSPL: false,
        calibrationSPL: 105.0,
        programOffsetDB: -18.0,
        referencePhon: 83.0,
        mode: .quietOnly,
        subDeltaDB: 0.0,
        lowMidDeltaDB: 0.0,
        presenceDeltaDB: 0.0,
        airDeltaDB: 0.0,
        maxPositivePeakDB: 0.0,
        autoHeadroomDB: 0.0,
        availableHeadroomDB: 0.0,
        stage1PreampDB: 0.0,
        peqPreampDB: 0.0,
        appVolDB: 0.0,
        systemVolDB: 0.0,
        systemVolAvailable: false,
        systemVolDeviceName: "Fixed / Unavailable",
        systemVolDBSource: .unavailable,
        rgDeltaDB: 0.0,
        effectiveAppVolDB: 0.0,
        effectiveSysVolDB: 0.0,
        effectiveRGDeltaDB: 0.0,
        bandGainsDB: [0.0, 0.0, 0.0, 0.0],
        curvePoints: []
    )
}

/// Official ISO 226:2023 (3rd edition) equal-loudness-level contour model.
/// Table 1 parameters verified across all 29 preferred one-third-octave bands (20 Hz – 12.5 kHz)
/// using Formula (1) from ISO 226:2023 (updated from ISO 226:2003 to align with ISO 389-7).
nonisolated enum ISO226CurveCalculator {
    /// 29 ISO 266 preferred third-octave center frequencies (Hz).
    static let frequenciesHz: [Double] = [
        20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160,
        200, 250, 315, 400, 500, 630, 800, 1000,
        1250, 1600, 2000, 2500, 3150, 4000, 5000,
        6300, 8000, 10000, 12500
    ]

    /// ISO 226:2023 Table 1: Exponent for loudness perception (alpha_f).
    static let alphaF: [Double] = [
        0.635, 0.602, 0.569, 0.537, 0.509, 0.482, 0.456, 0.433, 0.412, 0.391,
        0.373, 0.357, 0.343, 0.330, 0.320, 0.311, 0.303, 0.300,
        0.295, 0.292, 0.290, 0.290, 0.289, 0.289, 0.289,
        0.293, 0.303, 0.323, 0.354
    ]

    /// ISO 226:2023 Table 1: Magnitude of linear transfer function normalized at 1 kHz (L_U, dB).
    static let lU: [Double] = [
        -31.5, -27.2, -23.1, -19.3, -16.1, -13.1, -10.4, -8.2, -6.3, -4.6,
        -3.2, -2.1, -1.2, -0.5, 0.0, 0.4, 0.5, 0.0,
        -2.7, -4.2, -1.2, 1.4, 2.3, 1.0, -2.3,
        -7.2, -11.2, -10.9, -3.5
    ]

    /// ISO 226:2023 Table 1: Hearing threshold (T_f, dB SPL).
    static let tF: [Double] = [
        78.1, 68.7, 59.5, 51.1, 44.0, 37.5, 31.5, 26.5, 22.1, 17.9,
        14.4, 11.4, 8.6, 6.2, 4.4, 3.0, 2.2, 2.4,
        3.5, 1.7, -1.3, -4.2, -6.0, -5.4, -1.5,
        6.0, 12.6, 13.9, 12.3
    ]

    static let indexOf1kHz = 17
    static let referencePressureSq = 4.0e-10 // (20 uPa)^2
    static let appVolumeFloorDB: Double = -80.0

    /// Converts linear app volume `[0, 1]` to a safe finite dB value.
    static func appVolumeToDB(_ linearVolume: Float) -> Double {
        guard linearVolume.isFinite, linearVolume > 1.0e-4 else {
            return appVolumeFloorDB
        }
        if linearVolume >= 0.9999 {
            return 0.0
        }
        return max(appVolumeFloorDB, 20.0 * log10(Double(min(1.0, linearVolume))))
    }

    /// Avoids double-counting ReplayGain:
    /// - When RG is ON, contributes `rgPreampDB + clippingClampDB` (clipping clamp genuinely attenuates playback below target).
    /// - When RG is OFF, contributes the raw track RG tag delta if available, else 0 dB.
    static func resolveReplayGainDeltaDB(
        replayGainEnabled: Bool,
        rgPreampDB: Double,
        clippingClampDB: Double = 0.0,
        rawTagGainDB: Double?,
        trackReplayGainEnabled: Bool
    ) -> Double {
        guard trackReplayGainEnabled else { return 0.0 }
        if replayGainEnabled {
            let preamp = rgPreampDB.isFinite ? rgPreampDB : 0.0
            let clamp = clippingClampDB.isFinite ? min(0.0, clippingClampDB) : 0.0
            return preamp + clamp
        }
        if let raw = rawTagGainDB, raw.isFinite {
            return raw
        }
        return 0.0
    }

    /// Computes estimated listening SPL (`L_actual`):
    /// `Est. SPL = Calibration + ProgramOffset + AppVol + SysVol + RGDelta`.
    /// Auto-headroom is strictly excluded to prevent oscillation.
    static func estimateSPL(
        settings: ISO226LoudnessSettings,
        appVolDB: Double,
        sysVolDB: Double,
        rgDeltaDB: Double
    ) -> Double {
        let s = settings.sanitized()
        if s.useManualSPL {
            return s.manualSPL
        }
        let appTerm = s.trackAppVolume && appVolDB.isFinite ? appVolDB : 0.0
        let sysTerm = s.trackSystemVolume && sysVolDB.isFinite ? sysVolDB : 0.0
        let rgTerm = s.trackReplayGain && rgDeltaDB.isFinite ? rgDeltaDB : 0.0
        let spl = s.calibrationSPL + s.programOffsetDB + appTerm + sysTerm + rgTerm
        return spl.isFinite ? spl : (s.calibrationSPL + s.programOffsetDB)
    }

    /// Evaluates ISO 226:2023 Formula (1) sound pressure level `L_p` (dB SPL) at band index `i` for loudness level `phon`.
    static func soundPressureLevelDB(bandIndex i: Int, phon: Double) -> Double {
        let safePhon = max(2.4, min(115.0, phon.isFinite ? phon : 83.0))
        let a = alphaF[i]
        let lu = lU[i]
        let tf = tF[i]
        let dynamicTerm = pow(referencePressureSq, 0.3 - a) * (pow(10.0, 0.03 * safePhon) - pow(10.0, 0.072))
        let thresholdTerm = pow(10.0, a * (tf + lu) / 10.0)
        let inner = max(1.0e-30, dynamicTerm + thresholdTerm)
        return (10.0 / a) * log10(inner) - lu
    }

    /// Evaluates the raw ISO 226:2023 differential loudness contour anchored to 0.0 dB at 1 kHz:
    /// `DeltaG(f) = [Lp(f, L_actual) - Lp(1000, L_actual)] - [Lp(f, L_ref) - Lp(1000, L_ref)]`.
    static func rawDifferentialDB(bandIndex i: Int, actualSPL: Double, referencePhon: Double) -> Double {
        let lpActualF = soundPressureLevelDB(bandIndex: i, phon: actualSPL)
        let lpActual1k = soundPressureLevelDB(bandIndex: indexOf1kHz, phon: actualSPL)
        let lpRefF = soundPressureLevelDB(bandIndex: i, phon: referencePhon)
        let lpRef1k = soundPressureLevelDB(bandIndex: indexOf1kHz, phon: referencePhon)
        let delta = (lpActualF - lpActual1k) - (lpRefF - lpRef1k)
        return delta.isFinite ? delta : 0.0
    }

    /// Computes customized 29-band `DeltaG(f)` applying mode, strength, bass/treble isolation & scaling, and boost/cut clamps.
    static func computeTargetCurveDB(
        actualSPL: Double,
        settings: ISO226LoudnessSettings
    ) -> [Double] {
        let s = settings.sanitized()
        let ref = s.referencePhon
        let actual = actualSPL.isFinite ? actualSPL : ref

        switch s.compensationMode {
        case .quietOnly:
            if actual >= ref - 1.0e-6 {
                return Array(repeating: 0.0, count: frequenciesHz.count)
            }
        case .loudOnly:
            if actual <= ref + 1.0e-6 {
                return Array(repeating: 0.0, count: frequenciesHz.count)
            }
        case .bidirectional:
            break
        }

        let strengthScale = s.strengthPercent / 100.0
        let bassScale = s.bassEnabled ? (s.bassScalePercent / 100.0) : 0.0
        let trebleScale = s.trebleEnabled ? (s.trebleScalePercent / 100.0) : 0.0

        var out = Array(repeating: 0.0, count: frequenciesHz.count)
        for i in 0..<frequenciesHz.count {
            if i == indexOf1kHz {
                out[i] = 0.0
                continue
            }
            var g = rawDifferentialDB(bandIndex: i, actualSPL: actual, referencePhon: ref) * strengthScale
            if i < indexOf1kHz {
                g *= bassScale
            } else {
                g *= trebleScale
            }
            g = min(s.maxBoostDB, max(s.maxCutDB, g))
            out[i] = g.isFinite ? g : 0.0
        }
        return out
    }

    /// Log-interpolates target curve gain at an arbitrary frequency in `[20, 20000]` Hz.
    static func interpolateTargetDB(_ curve: [Double], atFrequencyHz freqHz: Double) -> Double {
        guard curve.count == frequenciesHz.count else { return 0.0 }
        if freqHz <= frequenciesHz[0] { return curve[0] }
        let last = frequenciesHz.count - 1
        if freqHz >= frequenciesHz[last] { return curve[last] }
        let logF = log10(freqHz)
        for i in 0..<last {
            let f0 = frequenciesHz[i]
            let f1 = frequenciesHz[i + 1]
            if freqHz >= f0 && freqHz <= f1 {
                let t = (logF - log10(f0)) / (log10(f1) - log10(f0))
                return curve[i] + (curve[i + 1] - curve[i]) * t
            }
        }
        return 0.0
    }
}

// MARK: - 4-Band Deterministic Damped Gauss-Newton RBJ Biquad Fitter

nonisolated struct ISO226FitResult: Sendable {
    let bandGainsDB: [Double] // 4 bands: 60 Hz LS, 220 Hz PK, 3150 Hz PK, 10000 Hz HS
    let coeffs: (RBJBiquadCoefficients, RBJBiquadCoefficients, RBJBiquadCoefficients, RBJBiquadCoefficients)
    let targetCurve29: [Double]
    let maxPositivePeakDB: Double
    let autoHeadroomDB: Double
    let curvePoints: [ISO226CurvePoint]

    static let identity = ISO226FitResult(
        bandGainsDB: [0.0, 0.0, 0.0, 0.0],
        coeffs: (.identity, .identity, .identity, .identity),
        targetCurve29: Array(repeating: 0.0, count: ISO226CurveCalculator.frequenciesHz.count),
        maxPositivePeakDB: 0.0,
        autoHeadroomDB: 0.0,
        curvePoints: []
    )
}

nonisolated enum ISO226BiquadFitter {
    struct BandSpec: Sendable {
        let type: PEQFilterType
        let freqHz: Double
        let q: Double
    }

    static let bands: [BandSpec] = [
        BandSpec(type: .lowShelf, freqHz: 60.0, q: 0.7071067811865476),
        BandSpec(type: .peaking, freqHz: 220.0, q: 0.9),
        BandSpec(type: .peaking, freqHz: 3150.0, q: 1.1),
        BandSpec(type: .highShelf, freqHz: 10000.0, q: 0.7071067811865476)
    ]

    static let fitAnchor16kHz: Double = 16_000.0

    /// Evaluates composite magnitude in dB of the 4 fitted RBJ biquads at `freqHz`.
    static func cascadeMagnitudeDB(
        coeffs: (RBJBiquadCoefficients, RBJBiquadCoefficients, RBJBiquadCoefficients, RBJBiquadCoefficients),
        atFrequencyHz freqHz: Double,
        sampleRate: Double
    ) -> Double {
        let m0 = coeffs.0.isBypassed ? 1.0 : max(1.0e-6, coeffs.0.magnitude(atFrequencyHz: freqHz, sampleRate: sampleRate))
        let m1 = coeffs.1.isBypassed ? 1.0 : max(1.0e-6, coeffs.1.magnitude(atFrequencyHz: freqHz, sampleRate: sampleRate))
        let m2 = coeffs.2.isBypassed ? 1.0 : max(1.0e-6, coeffs.2.magnitude(atFrequencyHz: freqHz, sampleRate: sampleRate))
        let m3 = coeffs.3.isBypassed ? 1.0 : max(1.0e-6, coeffs.3.magnitude(atFrequencyHz: freqHz, sampleRate: sampleRate))
        let db = 20.0 * log10(max(1.0e-12, m0 * m1 * m2 * m3))
        return db.isFinite ? db : 0.0
    }

    static func computeAvailableHeadroomDB(
        appVolDB: Double,
        stage1PreampDB: Double = 0.0,
        peqPreampDB: Double = 0.0,
        peqMaxBoostDB: Double = 0.0
    ) -> Double {
        let appH = appVolDB.isFinite ? max(0.0, -appVolDB) : 0.0
        let stage1H = stage1PreampDB.isFinite ? max(0.0, -stage1PreampDB) : 0.0
        let peqPre = peqPreampDB.isFinite ? peqPreampDB : 0.0
        let peqBoost = peqMaxBoostDB.isFinite ? max(0.0, peqMaxBoostDB) : 0.0
        let peqH = max(0.0, -(peqPre + peqBoost))
        return appH + stage1H + peqH
    }

    static func computeAutoHeadroomDB(
        autoHeadroomEnabled: Bool,
        maxPositivePeakDB: Double,
        appVolDB: Double,
        stage1PreampDB: Double = 0.0,
        peqPreampDB: Double = 0.0,
        peqMaxBoostDB: Double = 0.0
    ) -> Double {
        guard autoHeadroomEnabled else { return 0.0 }
        let peak = maxPositivePeakDB.isFinite ? max(0.0, maxPositivePeakDB) : 0.0
        let availableHeadroom = computeAvailableHeadroomDB(
            appVolDB: appVolDB,
            stage1PreampDB: stage1PreampDB,
            peqPreampDB: peqPreampDB,
            peqMaxBoostDB: peqMaxBoostDB
        )
        return -max(0.0, peak - availableHeadroom)
    }

    /// Computes a deterministic 4-band damped ridge/Gauss-Newton fit over log-magnitude
    /// across the 29 ISO 226:2023 bands plus a 16 kHz anchor (respecting Nyquist safety).
    static func fit(
        actualSPL: Double,
        settings: ISO226LoudnessSettings,
        sampleRate: Double,
        appVolDB: Double,
        stage1PreampDB: Double = 0.0,
        peqPreampDB: Double = 0.0,
        peqMaxBoostDB: Double = 0.0,
        includePreviewCurve: Bool = true
    ) -> ISO226FitResult {
        let s = settings.sanitized()
        let sr = (sampleRate.isFinite && sampleRate > 1_000.0) ? sampleRate : 48_000.0
        let nyquistSafe = 0.49 * sr

        let target29 = ISO226CurveCalculator.computeTargetCurveDB(actualSPL: actualSPL, settings: s)
        let allZero = target29.allSatisfy { abs($0) < 1.0e-4 }

        if !s.enabled || allZero {
            let preview: [ISO226CurvePoint] = includePreviewCurve
                ? makePreviewPoints(target29: target29, coeffs: (.identity, .identity, .identity, .identity), sampleRate: sr)
                : []
            return ISO226FitResult(
                bandGainsDB: [0.0, 0.0, 0.0, 0.0],
                coeffs: (.identity, .identity, .identity, .identity),
                targetCurve29: target29,
                maxPositivePeakDB: 0.0,
                autoHeadroomDB: 0.0,
                curvePoints: preview
            )
        }

        // Build target frequency list (29 ISO bands + 16 kHz anchor below Nyquist safety limit).
        var fitFreqs: [Double] = []
        var fitTargets: [Double] = []
        var fitWeights: [Double] = []
        fitFreqs.reserveCapacity(30)
        fitTargets.reserveCapacity(30)
        fitWeights.reserveCapacity(30)

        for i in 0..<ISO226CurveCalculator.frequenciesHz.count {
            let f = ISO226CurveCalculator.frequenciesHz[i]
            guard f < nyquistSafe else { continue }
            fitFreqs.append(f)
            fitTargets.append(target29[i])
            let w: Double
            if i == ISO226CurveCalculator.indexOf1kHz {
                w = 4.0 // Strong 1 kHz anchor keeps fit neutral near reference frequency
            } else if f <= 100.0 || (f >= 2_000.0 && f <= 6_300.0) {
                w = 1.25
            } else {
                w = 1.0
            }
            fitWeights.append(w)
        }
        if fitAnchor16kHz < nyquistSafe {
            fitFreqs.append(fitAnchor16kHz)
            // Anchor 16 kHz slightly conservative relative to 12.5 kHz so high shelf behaves naturally
            fitTargets.append(target29[target29.count - 1])
            fitWeights.append(0.9)
        }

        let m = fitFreqs.count
        var gains = [0.0, 0.0, 0.0, 0.0]
        let activeBandMask = bands.map { $0.freqHz < nyquistSafe }
        let minAllowedGain = max(PEQConstants.minGainDB, min(s.maxCutDB - 2.0, -18.0))
        let maxAllowedGain = min(PEQConstants.maxGainDB, max(s.maxBoostDB + 2.0, 18.0))
        let ridge = 0.05

        // Helper for exact single-band dB response
        func bandDB(_ k: Int, _ g: Double, _ f: Double) -> Double {
            guard activeBandMask[k], abs(g) > 1.0e-6 else { return 0.0 }
            let c = RBJBiquadCoefficients.compute(
                type: bands[k].type,
                freqHz: bands[k].freqHz,
                gainDB: g,
                q: bands[k].q,
                sampleRate: sr,
                enabled: true
            )
            if c.isBypassed { return 0.0 }
            return 20.0 * log10(max(1.0e-6, c.magnitude(atFrequencyHz: f, sampleRate: sr)))
        }

        // 5 iterations of damped Gauss-Newton converge to <0.02 dB residual error.
        let eps = 0.1
        var jac = Array(repeating: Array(repeating: 0.0, count: 4), count: m)
        var res = Array(repeating: 0.0, count: m)

        for _ in 0..<5 {
            for i in 0..<m {
                let f = fitFreqs[i]
                var pred = 0.0
                for k in 0..<4 {
                    pred += bandDB(k, gains[k], f)
                }
                res[i] = fitTargets[i] - pred
                for k in 0..<4 {
                    if !activeBandMask[k] {
                        jac[i][k] = 0.0
                    } else {
                        let hp = bandDB(k, min(maxAllowedGain, gains[k] + eps), f)
                        let hm = bandDB(k, max(minAllowedGain, gains[k] - eps), f)
                        let denom = max(1.0e-4, min(maxAllowedGain, gains[k] + eps) - max(minAllowedGain, gains[k] - eps))
                        jac[i][k] = (hp - hm) / denom
                    }
                }
            }

            // Build normal equations (J^T W J + lambda I) delta = J^T W r
            var jtwj = Array(repeating: Array(repeating: 0.0, count: 4), count: 4)
            var jtwr = Array(repeating: 0.0, count: 4)

            for r in 0..<4 {
                jtwj[r][r] = ridge
                if !activeBandMask[r] {
                    jtwj[r][r] = 1.0
                    continue
                }
                for c in 0..<4 {
                    guard activeBandMask[c] else { continue }
                    var acc = 0.0
                    for i in 0..<m {
                        acc += fitWeights[i] * jac[i][r] * jac[i][c]
                    }
                    jtwj[r][c] += acc
                }
                var rhs = 0.0
                for i in 0..<m {
                    rhs += fitWeights[i] * jac[i][r] * res[i]
                }
                jtwr[r] = rhs
            }

            guard let delta = solve4x4(jtwj, jtwr) else { break }
            var maxStep = 0.0
            for k in 0..<4 where activeBandMask[k] {
                let d = delta[k].isFinite ? max(-6.0, min(6.0, delta[k])) : 0.0
                gains[k] = min(maxAllowedGain, max(minAllowedGain, gains[k] + d))
                maxStep = max(maxStep, abs(d))
            }
            if maxStep < 0.01 { break }
        }

        // Enforce Bass/Treble disable strictly on corresponding bands.
        if !s.bassEnabled {
            gains[0] = 0.0
            gains[1] = 0.0
        }
        if !s.trebleEnabled {
            gains[2] = 0.0
            gains[3] = 0.0
        }

        let coeffs = (
            RBJBiquadCoefficients.compute(type: bands[0].type, freqHz: bands[0].freqHz, gainDB: gains[0], q: bands[0].q, sampleRate: sr, enabled: activeBandMask[0]),
            RBJBiquadCoefficients.compute(type: bands[1].type, freqHz: bands[1].freqHz, gainDB: gains[1], q: bands[1].q, sampleRate: sr, enabled: activeBandMask[1]),
            RBJBiquadCoefficients.compute(type: bands[2].type, freqHz: bands[2].freqHz, gainDB: gains[2], q: bands[2].q, sampleRate: sr, enabled: activeBandMask[2]),
            RBJBiquadCoefficients.compute(type: bands[3].type, freqHz: bands[3].freqHz, gainDB: gains[3], q: bands[3].q, sampleRate: sr, enabled: activeBandMask[3])
        )

        // Scan 64 log-spaced frequencies across audible range for true positive peak (including filter overshoot).
        let maxEvalFreq = min(20_000.0, max(20.0, nyquistSafe - 1.0))
        var maxPositivePeakDB = 0.0
        let logMin = log10(20.0)
        let logMax = log10(maxEvalFreq)
        let scanCount = 64
        for i in 0..<scanCount {
            let t = Double(i) / Double(scanCount - 1)
            let f = pow(10.0, logMin + t * (logMax - logMin))
            let db = cascadeMagnitudeDB(coeffs: coeffs, atFrequencyHz: f, sampleRate: sr)
            if db > maxPositivePeakDB {
                maxPositivePeakDB = db
            }
        }

        let headroomDB = computeAutoHeadroomDB(
            autoHeadroomEnabled: s.autoHeadroom,
            maxPositivePeakDB: maxPositivePeakDB,
            appVolDB: appVolDB,
            stage1PreampDB: stage1PreampDB,
            peqPreampDB: peqPreampDB,
            peqMaxBoostDB: peqMaxBoostDB
        )

        let preview = includePreviewCurve
            ? makePreviewPoints(target29: target29, coeffs: coeffs, sampleRate: sr)
            : []

        return ISO226FitResult(
            bandGainsDB: gains,
            coeffs: coeffs,
            targetCurve29: target29,
            maxPositivePeakDB: maxPositivePeakDB,
            autoHeadroomDB: headroomDB,
            curvePoints: preview
        )
    }

    static func makePreviewPoints(
        target29: [Double],
        coeffs: (RBJBiquadCoefficients, RBJBiquadCoefficients, RBJBiquadCoefficients, RBJBiquadCoefficients),
        sampleRate: Double,
        pointCount: Int = 72
    ) -> [ISO226CurvePoint] {
        let count = max(16, pointCount)
        let logMin = log10(20.0)
        let logMax = log10(20_000.0)
        var pts: [ISO226CurvePoint] = []
        pts.reserveCapacity(count)
        for i in 0..<count {
            let t = Double(i) / Double(count - 1)
            let f = pow(10.0, logMin + t * (logMax - logMin))
            let targetDB = ISO226CurveCalculator.interpolateTargetDB(target29, atFrequencyHz: f)
            let fittedDB = cascadeMagnitudeDB(coeffs: coeffs, atFrequencyHz: f, sampleRate: sampleRate)
            pts.append(ISO226CurvePoint(freqHz: f, targetDB: targetDB, fittedDB: fittedDB))
        }
        return pts
    }

    private static func solve4x4(_ aIn: [[Double]], _ bIn: [Double]) -> [Double]? {
        var a = aIn
        var b = bIn
        let n = 4
        for i in 0..<n {
            var pivotRow = i
            var maxAbs = abs(a[i][i])
            for r in (i + 1)..<n {
                let v = abs(a[r][i])
                if v > maxAbs {
                    maxAbs = v
                    pivotRow = r
                }
            }
            guard maxAbs > 1.0e-12 else { return nil }
            if pivotRow != i {
                a.swapAt(i, pivotRow)
                b.swapAt(i, pivotRow)
            }
            let pivot = a[i][i]
            for r in (i + 1)..<n {
                let factor = a[r][i] / pivot
                for c in i..<n {
                    a[r][c] -= factor * a[i][c]
                }
                b[r] -= factor * b[i]
            }
        }
        var x = [0.0, 0.0, 0.0, 0.0]
        for i in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[i]
            for c in (i + 1)..<n {
                sum -= a[i][c] * x[c]
            }
            guard abs(a[i][i]) > 1.0e-12 else { return nil }
            x[i] = sum / a[i][i]
        }
        return x
    }
}

// MARK: - Lock-Free Generation-Stamped Snapshot Bridge

nonisolated struct ISO226Snapshot: Sendable {
    var enabled: Bool = false
    var smoothingMs: Double = 40.0
    var headroomLinearGain: Double = 1.0
    var c0: RBJBiquadCoefficients = .identity
    var c1: RBJBiquadCoefficients = .identity
    var c2: RBJBiquadCoefficients = .identity
    var c3: RBJBiquadCoefficients = .identity

    static let bypassed = ISO226Snapshot()
}

/// Lock-free double-buffered snapshot bridge for the ISO 226:2023 real-time DSP kernel.
/// Uses `Synchronization.Atomic<UInt64>` odd=writing / even=committed generation stamping.
/// Audio thread never blocks, spins, or allocates.
nonisolated final class ISO226DSPState: @unchecked Sendable {
    private let writerLock = NSLock()
    private let generation = Atomic<UInt64>(0)
    private let activeSlot = Atomic<Int>(0)
    private let snapshots: UnsafeMutablePointer<ISO226Snapshot>

    // Non-audio-thread cache for hysteresis & sample-rate re-fitting (guarded by writerLock).
    private var lastSettings: ISO226LoudnessSettings = .default
    private var lastSampleRate: Double = 48_000.0
    private var lastAppVolDB: Double = 0.0
    private var lastSysVolDB: Double = 0.0
    private var lastSysVolAvailable: Bool = false
    private var lastSysVolDeviceName: String = "Fixed / Unavailable"
    private var lastSysVolDBSource: SystemVolumeObserver.DBSource = .unavailable
    private var lastRGDeltaDB: Double = 0.0
    private var lastStage1PreampDB: Double = 0.0
    private var lastPEQPreampDB: Double = 0.0
    private var lastPEQMaxBoostDB: Double = 0.0
    private var lastFittedActualSPL: Double = .nan
    private var lastHeadroomTotalDB: Double = .nan
    private var lastFitResult: ISO226FitResult = .identity
    private var lastReadout: ISO226Readout = .defaultOff
    private var lastPublishedSnapshot: ISO226Snapshot = .bypassed
    private var hasPublishedOnce = false

    init() {
        snapshots = .allocate(capacity: 2)
        snapshots.initialize(repeating: .bypassed, count: 2)
    }

    deinit {
        snapshots.deinitialize(count: 2)
        snapshots.deallocate()
    }

    var currentReadout: ISO226Readout {
        writerLock.lock()
        defer { writerLock.unlock() }
        return lastReadout
    }

    var latestSnapshot: ISO226Snapshot {
        writerLock.lock()
        defer { writerLock.unlock() }
        return lastPublishedSnapshot
    }

    /// Publishes an explicit snapshot directly (useful for offline/unit tests).
    func publishSnapshot(_ snapshot: ISO226Snapshot) {
        writerLock.lock()
        defer { writerLock.unlock() }
        lastPublishedSnapshot = snapshot
        publishLocked(snapshot)
    }

    /// Recomputes and publishes only when settings, sample rate, or `L_actual` / available headroom change by `>= 0.25 dB`.
    @discardableResult
    func update(
        settings: ISO226LoudnessSettings,
        sampleRate: Double? = nil,
        appVolDB: Double,
        sysVolDB: Double,
        sysVolAvailable: Bool = false,
        sysVolDeviceName: String = "Fixed / Unavailable",
        sysVolDBSource: SystemVolumeObserver.DBSource = .unavailable,
        rgDeltaDB: Double,
        stage1PreampDB: Double = 0.0,
        peqPreampDB: Double = 0.0,
        peqMaxBoostDB: Double = 0.0,
        force: Bool = false
    ) -> ISO226Readout {
        writerLock.lock()
        defer { writerLock.unlock() }

        let clean = settings.sanitized()
        let sr = (sampleRate != nil && sampleRate!.isFinite && sampleRate! > 1_000.0)
            ? sampleRate!
            : lastSampleRate
        let actualSPL = ISO226CurveCalculator.estimateSPL(
            settings: clean,
            appVolDB: appVolDB,
            sysVolDB: sysVolAvailable ? sysVolDB : 0.0,
            rgDeltaDB: rgDeltaDB
        )
        let availableHeadroom = ISO226BiquadFitter.computeAvailableHeadroomDB(
            appVolDB: appVolDB,
            stage1PreampDB: stage1PreampDB,
            peqPreampDB: peqPreampDB,
            peqMaxBoostDB: peqMaxBoostDB
        )

        let settingsChanged = clean != lastSettings
        let srChanged = abs(sr - lastSampleRate) > 0.5
        let splDelta = lastFittedActualSPL.isFinite ? abs(actualSPL - lastFittedActualSPL) : .infinity
        let headroomDelta = lastHeadroomTotalDB.isFinite ? abs(availableHeadroom - lastHeadroomTotalDB) : .infinity
        let sysMetaChanged = sysVolAvailable != lastSysVolAvailable
            || sysVolDeviceName != lastSysVolDeviceName
            || sysVolDBSource != lastSysVolDBSource
            || abs(stage1PreampDB - lastStage1PreampDB) >= 0.05
            || abs(peqPreampDB - lastPEQPreampDB) >= 0.05
            || abs(peqMaxBoostDB - lastPEQMaxBoostDB) >= 0.05

        let needsRefit = force || !hasPublishedOnce || settingsChanged || srChanged || splDelta >= 0.25
        let needsHeadroomUpdate = needsRefit || headroomDelta >= 0.25

        lastSettings = clean
        lastSampleRate = sr
        lastAppVolDB = appVolDB
        lastSysVolDB = sysVolDB
        lastSysVolAvailable = sysVolAvailable
        lastSysVolDeviceName = sysVolDeviceName
        lastSysVolDBSource = sysVolDBSource
        lastRGDeltaDB = rgDeltaDB
        lastStage1PreampDB = stage1PreampDB
        lastPEQPreampDB = peqPreampDB
        lastPEQMaxBoostDB = peqMaxBoostDB

        if needsRefit {
            let fit = ISO226BiquadFitter.fit(
                actualSPL: actualSPL,
                settings: clean,
                sampleRate: sr,
                appVolDB: appVolDB,
                stage1PreampDB: stage1PreampDB,
                peqPreampDB: peqPreampDB,
                peqMaxBoostDB: peqMaxBoostDB,
                includePreviewCurve: true
            )
            lastFitResult = fit
            lastFittedActualSPL = actualSPL
            lastHeadroomTotalDB = availableHeadroom
            hasPublishedOnce = true

            let headroomLin = clean.enabled ? pow(10.0, fit.autoHeadroomDB / 20.0) : 1.0
            let snap = ISO226Snapshot(
                enabled: clean.enabled,
                smoothingMs: clean.smoothingMs,
                headroomLinearGain: headroomLin.isFinite ? min(1.0, max(1.0e-4, headroomLin)) : 1.0,
                c0: fit.coeffs.0,
                c1: fit.coeffs.1,
                c2: fit.coeffs.2,
                c3: fit.coeffs.3
            )
            lastPublishedSnapshot = snap
            publishLocked(snap)
            lastReadout = buildReadout(
                settings: clean,
                actualSPL: actualSPL,
                sampleRate: sr,
                fit: fit,
                headroomDB: fit.autoHeadroomDB,
                availableHeadroomDB: availableHeadroom
            )
        } else if needsHeadroomUpdate {
            lastHeadroomTotalDB = availableHeadroom
            let headroomDB = clean.enabled
                ? ISO226BiquadFitter.computeAutoHeadroomDB(
                    autoHeadroomEnabled: clean.autoHeadroom,
                    maxPositivePeakDB: lastFitResult.maxPositivePeakDB,
                    appVolDB: appVolDB,
                    stage1PreampDB: stage1PreampDB,
                    peqPreampDB: peqPreampDB,
                    peqMaxBoostDB: peqMaxBoostDB
                )
                : 0.0
            let headroomLin = clean.enabled ? pow(10.0, headroomDB / 20.0) : 1.0
            let snap = ISO226Snapshot(
                enabled: clean.enabled,
                smoothingMs: clean.smoothingMs,
                headroomLinearGain: headroomLin.isFinite ? min(1.0, max(1.0e-4, headroomLin)) : 1.0,
                c0: lastFitResult.coeffs.0,
                c1: lastFitResult.coeffs.1,
                c2: lastFitResult.coeffs.2,
                c3: lastFitResult.coeffs.3
            )
            lastPublishedSnapshot = snap
            publishLocked(snap)
            lastReadout = buildReadout(
                settings: clean,
                actualSPL: actualSPL,
                sampleRate: sr,
                fit: lastFitResult,
                headroomDB: headroomDB,
                availableHeadroomDB: availableHeadroom
            )
        } else if sysMetaChanged {
            lastReadout = buildReadout(
                settings: clean,
                actualSPL: actualSPL,
                sampleRate: sr,
                fit: lastFitResult,
                headroomDB: lastReadout.autoHeadroomDB,
                availableHeadroomDB: availableHeadroom
            )
        }

        return lastReadout
    }

    /// Called from `allocateRenderResources()` when hardware sample rate changes.
    func recomputeForSampleRate(_ sampleRate: Double) {
        writerLock.lock()
        let settings = lastSettings
        let appVolDB = lastAppVolDB
        let sysVolDB = lastSysVolDB
        let sysAvail = lastSysVolAvailable
        let sysName = lastSysVolDeviceName
        let sysSource = lastSysVolDBSource
        let rgDeltaDB = lastRGDeltaDB
        let stage1DB = lastStage1PreampDB
        let peqDB = lastPEQPreampDB
        let peqBoostDB = lastPEQMaxBoostDB
        let published = hasPublishedOnce
        writerLock.unlock()

        guard published else { return }
        _ = update(
            settings: settings,
            sampleRate: sampleRate,
            appVolDB: appVolDB,
            sysVolDB: sysVolDB,
            sysVolAvailable: sysAvail,
            sysVolDeviceName: sysName,
            sysVolDBSource: sysSource,
            rgDeltaDB: rgDeltaDB,
            stage1PreampDB: stage1DB,
            peqPreampDB: peqDB,
            peqMaxBoostDB: peqBoostDB,
            force: true
        )
    }

    private func buildReadout(
        settings: ISO226LoudnessSettings,
        actualSPL: Double,
        sampleRate: Double,
        fit: ISO226FitResult,
        headroomDB: Double,
        availableHeadroomDB: Double
    ) -> ISO226Readout {
        let effApp = settings.trackAppVolume && lastAppVolDB.isFinite ? lastAppVolDB : 0.0
        let effSys = settings.trackSystemVolume && lastSysVolAvailable && lastSysVolDB.isFinite ? lastSysVolDB : 0.0
        let effRG = settings.trackReplayGain && lastRGDeltaDB.isFinite ? lastRGDeltaDB : 0.0
        return ISO226Readout(
            enabled: settings.enabled,
            estimatedSPL: actualSPL,
            useManualSPL: settings.useManualSPL,
            calibrationSPL: settings.calibrationSPL,
            programOffsetDB: settings.programOffsetDB,
            referencePhon: settings.referencePhon,
            mode: settings.compensationMode,
            subDeltaDB: ISO226BiquadFitter.cascadeMagnitudeDB(coeffs: fit.coeffs, atFrequencyHz: 60.0, sampleRate: sampleRate),
            lowMidDeltaDB: ISO226BiquadFitter.cascadeMagnitudeDB(coeffs: fit.coeffs, atFrequencyHz: 220.0, sampleRate: sampleRate),
            presenceDeltaDB: ISO226BiquadFitter.cascadeMagnitudeDB(coeffs: fit.coeffs, atFrequencyHz: 3150.0, sampleRate: sampleRate),
            airDeltaDB: ISO226BiquadFitter.cascadeMagnitudeDB(coeffs: fit.coeffs, atFrequencyHz: 10000.0, sampleRate: sampleRate),
            maxPositivePeakDB: fit.maxPositivePeakDB,
            autoHeadroomDB: headroomDB,
            availableHeadroomDB: availableHeadroomDB,
            stage1PreampDB: lastStage1PreampDB,
            peqPreampDB: lastPEQPreampDB,
            appVolDB: lastAppVolDB,
            systemVolDB: lastSysVolAvailable ? lastSysVolDB : 0.0,
            systemVolAvailable: lastSysVolAvailable,
            systemVolDeviceName: lastSysVolDeviceName,
            systemVolDBSource: lastSysVolDBSource,
            rgDeltaDB: lastRGDeltaDB,
            effectiveAppVolDB: effApp,
            effectiveSysVolDB: effSys,
            effectiveRGDeltaDB: effRG,
            bandGainsDB: fit.bandGainsDB,
            curvePoints: fit.curvePoints
        )
    }

    private func publishLocked(_ snapshot: ISO226Snapshot) {
        let nextSlot = 1 - activeSlot.load(ordering: .relaxed)
        let genStart = generation.load(ordering: .relaxed)
        generation.store(genStart &+ 1, ordering: .releasing)
        snapshots[nextSlot] = snapshot
        activeSlot.store(nextSlot, ordering: .releasing)
        generation.store(genStart &+ 2, ordering: .releasing)
    }

    /// Wait-free, zero-allocation read for the audio render thread.
    @inline(__always)
    func tryReadUpdate(lastGeneration: inout UInt64, outSnapshot: inout ISO226Snapshot) -> Bool {
        let g1 = generation.load(ordering: .acquiring)
        if g1 == lastGeneration || (g1 & 1) != 0 {
            return false
        }
        let slot = activeSlot.load(ordering: .acquiring)
        let snap = snapshots[slot]
        let g2 = generation.load(ordering: .acquiring)
        guard g1 == g2 else { return false }
        outSnapshot = snap
        lastGeneration = g2
        return true
    }
}

// MARK: - 64-Bit Real-Time Transposed Direct Form II DSP Kernel

nonisolated private struct ISO226TDF2State {
    var z1: Double = 0.0
    var z2: Double = 0.0

    @inline(__always)
    mutating func process(_ x: Double, b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) -> Double {
        let y = b0 * x + z1
        var nz1 = b1 * x - a1 * y + z2
        var nz2 = b2 * x - a2 * y
        if !nz1.isFinite || abs(nz1) < 1.0e-24 { nz1 = 0.0 }
        if !nz2.isFinite || abs(nz2) < 1.0e-24 { nz2 = 0.0 }
        z1 = nz1
        z2 = nz2
        return y.isFinite ? y : x
    }

    mutating func reset() {
        z1 = 0.0
        z2 = 0.0
    }
}

/// Real-time 4-band 64-bit Double Transposed Direct Form II ISO 226:2023 Adaptive Loudness Kernel.
/// Pre-allocates filter states in `init()` with matching cleanup in `deinit`.
/// Zero heap allocations or locks inside `processInPlace`. Bit-exact zero-CPU bypass when disabled.
nonisolated final class ISO226LoudnessKernel: @unchecked Sendable {
    static let bandCount = 4
    static let maxChannels = 8

    private let states: UnsafeMutablePointer<ISO226TDF2State>

    private var sampleRate: Double = 48_000.0
    private var lastAppliedGeneration: UInt64 = 0
    private var targetSnapshot: ISO226Snapshot = .bypassed

    // Smoothed live coefficients & gain (render thread only)
    private var curC0: RBJBiquadCoefficients = .identity
    private var curC1: RBJBiquadCoefficients = .identity
    private var curC2: RBJBiquadCoefficients = .identity
    private var curC3: RBJBiquadCoefficients = .identity
    private var curMix: Double = 0.0
    private var curHeadroomGain: Double = 1.0
    private var smoothCoeff: Double = 1.0 - exp(-1.0 / (0.040 * 48_000.0))

    init() {
        let totalStates = Self.bandCount * Self.maxChannels
        states = .allocate(capacity: totalStates)
        states.initialize(repeating: ISO226TDF2State(), count: totalStates)
        configure(sampleRate: 48_000.0)
    }

    deinit {
        let totalStates = Self.bandCount * Self.maxChannels
        states.deinitialize(count: totalStates)
        states.deallocate()
    }

    func configure(sampleRate: Double) {
        let sr = (sampleRate.isFinite && sampleRate > 1_000.0) ? sampleRate : 48_000.0
        let changed = abs(sr - self.sampleRate) > 0.5
        self.sampleRate = sr
        updateSmoothCoeff(smoothingMs: targetSnapshot.smoothingMs)
        if changed {
            resetFilterStates()
        }
    }

    func resetFilterStates() {
        let totalStates = Self.bandCount * Self.maxChannels
        for i in 0..<totalStates {
            states[i].reset()
        }
        curC0 = targetSnapshot.c0
        curC1 = targetSnapshot.c1
        curC2 = targetSnapshot.c2
        curC3 = targetSnapshot.c3
        curMix = targetSnapshot.enabled ? 1.0 : 0.0
        curHeadroomGain = targetSnapshot.enabled ? targetSnapshot.headroomLinearGain : 1.0
    }

    func syncFromState(_ state: ISO226DSPState) {
        if state.tryReadUpdate(lastGeneration: &lastAppliedGeneration, outSnapshot: &targetSnapshot) {
            updateSmoothCoeff(smoothingMs: targetSnapshot.smoothingMs)
        }
    }

    func snapToState(_ state: ISO226DSPState) {
        _ = state.tryReadUpdate(lastGeneration: &lastAppliedGeneration, outSnapshot: &targetSnapshot)
        updateSmoothCoeff(smoothingMs: targetSnapshot.smoothingMs)
        resetFilterStates()
    }

    func applySnapshot(_ snapshot: ISO226Snapshot, snapSmoothing: Bool = false) {
        targetSnapshot = snapshot
        updateSmoothCoeff(smoothingMs: snapshot.smoothingMs)
        if snapSmoothing {
            resetFilterStates()
        }
    }

    @inline(__always)
    private func updateSmoothCoeff(smoothingMs: Double) {
        let ms = smoothingMs.isFinite ? min(250.0, max(10.0, smoothingMs)) : 40.0
        let tauSeconds = ms / 1000.0
        smoothCoeff = 1.0 - exp(-1.0 / max(1.0, tauSeconds * sampleRate))
    }

    @inline(__always)
    private static func isStableBiquad(_ c: RBJBiquadCoefficients) -> Bool {
        c.b0.isFinite && c.b1.isFinite && c.b2.isFinite && c.a1.isFinite && c.a2.isFinite
            && abs(c.a2) < 0.999999 && abs(c.a1) < (1.0 + c.a2)
    }

    @inline(__always)
    private static func stepCoeffs(_ cur: inout RBJBiquadCoefficients, toward tgt: RBJBiquadCoefficients, alpha: Double) {
        let nb0 = cur.b0 + alpha * (tgt.b0 - cur.b0)
        let nb1 = cur.b1 + alpha * (tgt.b1 - cur.b1)
        let nb2 = cur.b2 + alpha * (tgt.b2 - cur.b2)
        let na1 = cur.a1 + alpha * (tgt.a1 - cur.a1)
        let na2 = cur.a2 + alpha * (tgt.a2 - cur.a2)
        let candidate = RBJBiquadCoefficients(b0: nb0, b1: nb1, b2: nb2, a1: na1, a2: na2, isBypassed: false)
        if isStableBiquad(candidate) {
            cur = candidate
        } else {
            cur = tgt
        }
    }

    @inline(__always)
    private static func coeffsDiffers(_ a: RBJBiquadCoefficients, _ b: RBJBiquadCoefficients) -> Bool {
        abs(a.b0 - b.b0) > 1.0e-7 || abs(a.b1 - b.b1) > 1.0e-7 || abs(a.b2 - b.b2) > 1.0e-7
            || abs(a.a1 - b.a1) > 1.0e-7 || abs(a.a2 - b.a2) > 1.0e-7
    }

    /// Processes `channelCount` non-interleaved Float32 buffers in-place starting at `offset`.
    /// Bit-exact zero-CPU early exit when bypassed and fully settled.
    @inline(__always)
    func processInPlace(
        channels: UnsafePointer<UnsafeMutablePointer<Float>>,
        channelCount: Int,
        offset: Int,
        frameCount: Int
    ) {
        guard frameCount > 0, channelCount > 0 else { return }

        let targetMix: Double = targetSnapshot.enabled ? 1.0 : 0.0
        let targetHeadroom: Double = targetSnapshot.enabled ? targetSnapshot.headroomLinearGain : 1.0

        // Bit-exact zero-CPU bypass when OFF and fully ramped down.
        if !targetSnapshot.enabled && curMix <= 1.0e-6 && abs(curHeadroomGain - 1.0) <= 1.0e-6 {
            curMix = 0.0
            curHeadroomGain = 1.0
            return
        }

        let chCount = min(channelCount, Self.maxChannels)
        let alpha = smoothCoeff

        let t0 = targetSnapshot.c0
        let t1 = targetSnapshot.c1
        let t2 = targetSnapshot.c2
        let t3 = targetSnapshot.c3

        let needRamp = abs(curMix - targetMix) > 1.0e-6
            || abs(curHeadroomGain - targetHeadroom) > 1.0e-6
            || Self.coeffsDiffers(curC0, t0)
            || Self.coeffsDiffers(curC1, t1)
            || Self.coeffsDiffers(curC2, t2)
            || Self.coeffsDiffers(curC3, t3)

        if !needRamp {
            // Fast steady-state path: snap exact and skip interpolation math.
            curMix = targetMix
            curHeadroomGain = targetHeadroom
            curC0 = t0
            curC1 = t1
            curC2 = t2
            curC3 = t3

            let bypassAllBands = curC0.isBypassed && curC1.isBypassed && curC2.isBypassed && curC3.isBypassed
            if bypassAllBands && abs(curHeadroomGain - 1.0) <= 1.0e-6 {
                return
            }

            let hg = curHeadroomGain
            let b0_0 = curC0.b0, b1_0 = curC0.b1, b2_0 = curC0.b2, a1_0 = curC0.a1, a2_0 = curC0.a2
            let b0_1 = curC1.b0, b1_1 = curC1.b1, b2_1 = curC1.b2, a1_1 = curC1.a1, a2_1 = curC1.a2
            let b0_2 = curC2.b0, b1_2 = curC2.b1, b2_2 = curC2.b2, a1_2 = curC2.a1, a2_2 = curC2.a2
            let b0_3 = curC3.b0, b1_3 = curC3.b1, b2_3 = curC3.b2, a1_3 = curC3.a1, a2_3 = curC3.a2

            let run0 = !curC0.isBypassed
            let run1 = !curC1.isBypassed
            let run2 = !curC2.isBypassed
            let run3 = !curC3.isBypassed

            for c in 0..<chCount {
                let ptr = channels[c].advanced(by: offset)
                let base0 = c
                let base1 = Self.maxChannels + c
                let base2 = 2 * Self.maxChannels + c
                let base3 = 3 * Self.maxChannels + c
                for i in 0..<frameCount {
                    var x = Double(ptr[i])
                    if run0 { x = states[base0].process(x, b0: b0_0, b1: b1_0, b2: b2_0, a1: a1_0, a2: a2_0) }
                    if run1 { x = states[base1].process(x, b0: b0_1, b1: b1_1, b2: b2_1, a1: a1_1, a2: a2_1) }
                    if run2 { x = states[base2].process(x, b0: b0_2, b1: b1_2, b2: b2_2, a1: a1_2, a2: a2_2) }
                    if run3 { x = states[base3].process(x, b0: b0_3, b1: b1_3, b2: b2_3, a1: a1_3, a2: a2_3) }
                    let out = x * hg
                    ptr[i] = out.isFinite ? Float(out) : 0.0
                }
            }
            return
        }

        // Smooth transition path (click-free over smoothingMs).
        for i in 0..<frameCount {
            curMix += alpha * (targetMix - curMix)
            curHeadroomGain += alpha * (targetHeadroom - curHeadroomGain)
            Self.stepCoeffs(&curC0, toward: t0, alpha: alpha)
            Self.stepCoeffs(&curC1, toward: t1, alpha: alpha)
            Self.stepCoeffs(&curC2, toward: t2, alpha: alpha)
            Self.stepCoeffs(&curC3, toward: t3, alpha: alpha)

            let mix = min(1.0, max(0.0, curMix))
            let dry = 1.0 - mix
            let hg = curHeadroomGain

            for c in 0..<chCount {
                let ptr = channels[c].advanced(by: offset)
                let drySample = Double(ptr[i])
                var wet = drySample
                wet = states[c].process(wet, b0: curC0.b0, b1: curC0.b1, b2: curC0.b2, a1: curC0.a1, a2: curC0.a2)
                wet = states[Self.maxChannels + c].process(wet, b0: curC1.b0, b1: curC1.b1, b2: curC1.b2, a1: curC1.a1, a2: curC1.a2)
                wet = states[2 * Self.maxChannels + c].process(wet, b0: curC2.b0, b1: curC2.b1, b2: curC2.b2, a1: curC2.a1, a2: curC2.a2)
                wet = states[3 * Self.maxChannels + c].process(wet, b0: curC3.b0, b1: curC3.b1, b2: curC3.b2, a1: curC3.a1, a2: curC3.a2)
                let out = (drySample * dry + wet * mix) * hg
                ptr[i] = out.isFinite ? Float(out) : 0.0
            }
        }
    }
}
