//
//  SampleRateManager.swift
//  PowerampMac
//

import CoreAudio
import Foundation

nonisolated struct SampleRateSyncStatus: Sendable {
    let deviceID: AudioDeviceID
    let currentHardwareRate: Double
    let targetHardwareRate: Double
    let switchRequested: Bool
}

@MainActor
final class SampleRateManager {
    var onSampleRateChanged: ((Double) -> Void)?
    var onOutputDeviceChanged: ((AudioDeviceID, Double) -> Void)?

    private(set) var currentDeviceID: AudioDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private(set) var currentNominalSampleRate: Double = 48_000
    private(set) var supportedSampleRateRanges: [AudioValueRange] = []

    private var desiredTrackSampleRate: Double?
    private let bridge: CoreAudioListenerBridge

    init() {
        self.bridge = CoreAudioListenerBridge()
        self.bridge.onDeviceSwitch = { [weak self] newDevice, ranges, nominalRate in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.currentDeviceID = newDevice
                self.supportedSampleRateRanges = ranges
                self.currentNominalSampleRate = nominalRate
                self.onOutputDeviceChanged?(newDevice, nominalRate)
                if let desired = self.desiredTrackSampleRate {
                    _ = self.requestSampleRate(desired)
                }
            }
        }
        self.bridge.onRateChange = { [weak self] deviceID, nominalRate in
            Task { @MainActor [weak self] in
                guard let self, deviceID == self.currentDeviceID else { return }
                self.currentNominalSampleRate = nominalRate
                self.onSampleRateChanged?(nominalRate)
            }
        }
        self.bridge.onAvailableRatesChange = { [weak self] deviceID, ranges in
            Task { @MainActor [weak self] in
                guard let self, deviceID == self.currentDeviceID else { return }
                self.supportedSampleRateRanges = ranges
                if let desired = self.desiredTrackSampleRate {
                    _ = self.requestSampleRate(desired)
                }
            }
        }

        let initial = bridge.start()
        self.currentDeviceID = initial.deviceID
        self.supportedSampleRateRanges = initial.ranges
        self.currentNominalSampleRate = initial.nominalRate
    }

    /// Requests CoreAudio to switch the active default output device to match `desiredRate` (or the
    /// closest supported rate). Returns immediately without assuming the hardware switch has completed;
    /// CoreAudio notifies `onSampleRateChanged` asynchronously when the change settles.
    @discardableResult
    func requestSampleRate(_ desiredRate: Double) -> SampleRateSyncStatus {
        guard desiredRate.isFinite && desiredRate > 0 else {
            return SampleRateSyncStatus(
                deviceID: currentDeviceID,
                currentHardwareRate: currentNominalSampleRate,
                targetHardwareRate: currentNominalSampleRate,
                switchRequested: false
            )
        }

        desiredTrackSampleRate = desiredRate

        let deviceID = bridge.activeDeviceID()
        if deviceID != currentDeviceID {
            currentDeviceID = deviceID
        }

        let ranges = Self.queryAvailableNominalSampleRates(for: deviceID)
        if !ranges.isEmpty {
            supportedSampleRateRanges = ranges
        }

        let actualRate = Self.queryNominalSampleRate(for: deviceID) ?? currentNominalSampleRate
        currentNominalSampleRate = actualRate

        let targetRate = Self.selectBestSupportedSampleRate(
            for: desiredRate,
            supportedRanges: supportedSampleRateRanges
        ) ?? actualRate

        guard abs(actualRate - targetRate) >= 1.0 else {
            return SampleRateSyncStatus(
                deviceID: deviceID,
                currentHardwareRate: actualRate,
                targetHardwareRate: targetRate,
                switchRequested: false
            )
        }

        let requested = bridge.requestNominalSampleRate(targetRate, on: deviceID)
        return SampleRateSyncStatus(
            deviceID: deviceID,
            currentHardwareRate: actualRate,
            targetHardwareRate: targetRate,
            switchRequested: requested
        )
    }

    func refreshCurrentState() {
        let deviceID = bridge.activeDeviceID()
        currentDeviceID = deviceID
        supportedSampleRateRanges = Self.queryAvailableNominalSampleRates(for: deviceID)
        if let actual = Self.queryNominalSampleRate(for: deviceID) {
            currentNominalSampleRate = actual
        }
    }

    // MARK: - Pure Rate Selection & CoreAudio Queries

    /// Selects the optimal hardware sample rate from `kAudioDevicePropertyAvailableNominalSampleRates`
    /// with no hardcoded upper ceiling:
    /// 1. Exact match (`abs(rate - desired) < 1.0` or inside a continuous `[min, max]` range)
    /// 2. Smallest exact integer multiple above `desiredRate` (e.g. 44.1k -> 88.2k, 48k -> 96k)
    /// 3. Nearest higher supported rate
    /// 4. If `desiredRate` exceeds the device ceiling, largest exact integer divisor (e.g. 176.4k -> 88.2k),
    ///    otherwise the highest supported rate.
    nonisolated static func selectBestSupportedSampleRate(
        for desiredRate: Double,
        supportedRanges: [AudioValueRange]
    ) -> Double? {
        guard desiredRate.isFinite && desiredRate > 0, !supportedRanges.isEmpty else {
            return nil
        }

        // 1. Exact match (discrete or inside continuous range)
        for range in supportedRanges {
            guard range.mMinimum > 0, range.mMaximum >= range.mMinimum else { continue }
            if desiredRate >= range.mMinimum - 1.0 && desiredRate <= range.mMaximum + 1.0 {
                if range.mMaximum - range.mMinimum > 2.0 {
                    // Continuous range: clamp cleanly to [mMinimum, mMaximum]
                    return min(range.mMaximum, max(range.mMinimum, desiredRate))
                }
                return range.mMinimum
            }
        }

        // Collect unique discrete endpoint candidates sorted ascending
        var candidates: [Double] = []
        for range in supportedRanges {
            if range.mMinimum > 0 { candidates.append(range.mMinimum) }
            if range.mMaximum > range.mMinimum { candidates.append(range.mMaximum) }
        }
        let sorted = Array(Set(candidates)).sorted()
        guard !sorted.isEmpty else { return nil }

        let higher = sorted.filter { $0 > desiredRate }

        // 2. Smallest exact integer multiple >= 2x (e.g. 44.1k -> 88.2k rather than 96k)
        if let integerMultiple = higher.first(where: { candidate in
            let ratio = candidate / desiredRate
            let nearestInt = ratio.rounded()
            return nearestInt >= 2.0 && abs(ratio - nearestInt) < 1e-3
        }) {
            return integerMultiple
        }

        // 3. Nearest higher supported rate
        if let nearestHigher = higher.first {
            return nearestHigher
        }

        // 4. Desired rate exceeds the device ceiling: prefer largest integer divisor, else max supported rate.
        let lower = sorted.filter { $0 < desiredRate }
        if let integerDivisor = lower.reversed().first(where: { candidate in
            let ratio = desiredRate / candidate
            let nearestInt = ratio.rounded()
            return nearestInt >= 2.0 && abs(ratio - nearestInt) < 1e-3
        }) {
            return integerDivisor
        }

        return sorted.last
    }

    nonisolated static func queryDefaultOutputDeviceID() -> AudioDeviceID {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : AudioDeviceID(kAudioObjectUnknown)
    }

    nonisolated static func queryNominalSampleRate(for deviceID: AudioDeviceID) -> Double? {
        guard deviceID != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        var sampleRate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &sampleRate)
        guard status == noErr, sampleRate.isFinite && sampleRate > 0 else { return nil }
        return sampleRate
    }

    nonisolated static func queryAvailableNominalSampleRates(for deviceID: AudioDeviceID) -> [AudioValueRange] {
        guard deviceID != AudioDeviceID(kAudioObjectUnknown) else { return [] }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioValueRange>.size) else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioValueRange>.size
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: count)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &ranges) == noErr else {
            return []
        }
        return ranges
    }
}

// MARK: - CoreAudio Listener Bridge

nonisolated private final class CoreAudioListenerBridge: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.powerampmac.coreaudio.samplerate")
    private let lock = NSLock()

    private var observedDeviceID = AudioDeviceID(kAudioObjectUnknown)
    private var defaultDeviceBlock: AudioObjectPropertyListenerBlock?
    private var rateChangeBlock: AudioObjectPropertyListenerBlock?
    private var availableRatesBlock: AudioObjectPropertyListenerBlock?

    var onDeviceSwitch: ((AudioDeviceID, [AudioValueRange], Double) -> Void)?
    var onRateChange: ((AudioDeviceID, Double) -> Void)?
    var onAvailableRatesChange: ((AudioDeviceID, [AudioValueRange]) -> Void)?

    deinit {
        stop()
    }

    func activeDeviceID() -> AudioDeviceID {
        lock.lock()
        let current = observedDeviceID
        lock.unlock()
        if current != AudioDeviceID(kAudioObjectUnknown) {
            return current
        }
        return SampleRateManager.queryDefaultOutputDeviceID()
    }

    func start() -> (deviceID: AudioDeviceID, ranges: [AudioValueRange], nominalRate: Double) {
        let initialDevice = SampleRateManager.queryDefaultOutputDeviceID()
        let ranges = SampleRateManager.queryAvailableNominalSampleRates(for: initialDevice)
        let nominal = SampleRateManager.queryNominalSampleRate(for: initialDevice) ?? 48_000

        registerDefaultDeviceListener()
        attachDeviceListeners(to: initialDevice)

        return (initialDevice, ranges, nominal)
    }

    func stop() {
        lock.lock()
        let device = observedDeviceID
        let defaultBlock = defaultDeviceBlock
        let rateBlock = rateChangeBlock
        let availBlock = availableRatesBlock
        observedDeviceID = AudioDeviceID(kAudioObjectUnknown)
        defaultDeviceBlock = nil
        rateChangeBlock = nil
        availableRatesBlock = nil
        lock.unlock()

        if let defaultBlock {
            var addr = Self.defaultDeviceAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, defaultBlock)
        }
        if device != AudioDeviceID(kAudioObjectUnknown) {
            if let rateBlock {
                var addr = Self.nominalSampleRateAddress
                AudioObjectRemovePropertyListenerBlock(device, &addr, queue, rateBlock)
            }
            if let availBlock {
                var addr = Self.availableSampleRatesAddress
                AudioObjectRemovePropertyListenerBlock(device, &addr, queue, availBlock)
            }
        }
    }

    func requestNominalSampleRate(_ targetRate: Double, on deviceID: AudioDeviceID) -> Bool {
        guard deviceID != AudioDeviceID(kAudioObjectUnknown) else { return false }
        var addr = Self.nominalSampleRateAddress
        var isSettable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &addr, &isSettable) == noErr,
              isSettable.boolValue else {
            return false
        }

        queue.async {
            var rate = Float64(targetRate)
            let size = UInt32(MemoryLayout<Float64>.size)
            var propAddr = Self.nominalSampleRateAddress
            _ = AudioObjectSetPropertyData(deviceID, &propAddr, 0, nil, size, &rate)
        }
        return true
    }

    private func registerDefaultDeviceListener() {
        var addr = Self.defaultDeviceAddress
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleDefaultOutputDeviceChanged()
        }

        lock.lock()
        defaultDeviceBlock = block
        lock.unlock()

        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, block)
    }

    private func attachDeviceListeners(to deviceID: AudioDeviceID) {
        guard deviceID != AudioDeviceID(kAudioObjectUnknown) else { return }

        let rateBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            if let rate = SampleRateManager.queryNominalSampleRate(for: deviceID) {
                self.onRateChange?(deviceID, rate)
            }
        }

        let availBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let ranges = SampleRateManager.queryAvailableNominalSampleRates(for: deviceID)
            self.onAvailableRatesChange?(deviceID, ranges)
        }

        lock.lock()
        let oldDevice = observedDeviceID
        let oldRateBlock = rateChangeBlock
        let oldAvailBlock = availableRatesBlock
        observedDeviceID = deviceID
        rateChangeBlock = rateBlock
        availableRatesBlock = availBlock
        lock.unlock()

        if oldDevice != AudioDeviceID(kAudioObjectUnknown) {
            if let oldRateBlock {
                var rAddr = Self.nominalSampleRateAddress
                AudioObjectRemovePropertyListenerBlock(oldDevice, &rAddr, queue, oldRateBlock)
            }
            if let oldAvailBlock {
                var aAddr = Self.availableSampleRatesAddress
                AudioObjectRemovePropertyListenerBlock(oldDevice, &aAddr, queue, oldAvailBlock)
            }
        }

        var rAddr = Self.nominalSampleRateAddress
        var aAddr = Self.availableSampleRatesAddress
        AudioObjectAddPropertyListenerBlock(deviceID, &rAddr, queue, rateBlock)
        AudioObjectAddPropertyListenerBlock(deviceID, &aAddr, queue, availBlock)
    }

    private func handleDefaultOutputDeviceChanged() {
        let newDevice = SampleRateManager.queryDefaultOutputDeviceID()
        lock.lock()
        let previous = observedDeviceID
        lock.unlock()

        guard newDevice != AudioDeviceID(kAudioObjectUnknown), newDevice != previous else {
            return
        }

        attachDeviceListeners(to: newDevice)
        let ranges = SampleRateManager.queryAvailableNominalSampleRates(for: newDevice)
        let nominal = SampleRateManager.queryNominalSampleRate(for: newDevice) ?? 48_000
        onDeviceSwitch?(newDevice, ranges, nominal)
    }

    private static var defaultDeviceAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static var nominalSampleRateAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static var availableSampleRatesAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyAvailableNominalSampleRates,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}
