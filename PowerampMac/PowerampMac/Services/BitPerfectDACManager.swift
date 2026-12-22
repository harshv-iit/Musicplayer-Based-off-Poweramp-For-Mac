//
//  BitPerfectDACManager.swift
//  PowerampMac
//
//  CoreAudio Exclusive (Hog Mode) & Integer Physical Stream Format controller
//  for true bit-perfect DAC playback. Runs independently of DSP render math.
//

import CoreAudio
import Foundation
import Observation

// MARK: - Output Device Option

nonisolated struct OutputDeviceOption: Identifiable, Equatable, Sendable {
    let id: AudioDeviceID
    let name: String
}

// MARK: - Status Model

nonisolated struct BitPerfectStatus: Equatable, Sendable {
    var isEnabled: Bool = false
    var preferIntegerMode: Bool = true
    var hasExclusiveLock: Bool = false
    var isIntegerFormatActive: Bool = false
    var activeDeviceName: String = "Default Output"
    var boundEngineDeviceName: String = "—"
    var lastBindOSStatus: OSStatus = noErr
    var trackSampleRate: Double = 0
    var hardwareSampleRate: Double = 0
    var activePhysicalBitDepth: Int = 0
    var activePhysicalFormatLabel: String = "—"
    var statusMessage: String?

    var isSampleRateExactMatch: Bool {
        BitPerfectDACManager.isExactRateMatch(
            trackRate: trackSampleRate,
            hardwareRate: hardwareSampleRate
        )
    }

    var rateReadout: String {
        guard trackSampleRate > 0 else {
            return hardwareSampleRate > 0 ? "\(Self.formatRateKHz(hardwareSampleRate)) kHz" : "—"
        }
        return "\(Self.formatRateKHz(trackSampleRate)) / \(Self.formatRateKHz(hardwareSampleRate)) kHz"
    }

    static func formatRateKHz(_ hz: Double) -> String {
        guard hz > 0, hz.isFinite else { return "—" }
        let khz = hz / 1000.0
        if abs(khz - khz.rounded()) < 0.01 {
            return String(format: "%.0f", khz.rounded())
        }
        return String(format: "%.1f", khz)
    }
}

// MARK: - Manager

@MainActor
@Observable
final class BitPerfectDACManager {
    private static let enabledKey = "PowerampMac.bitPerfectEnabled"
    private static let preferIntegerKey = "PowerampMac.bitPerfectPreferInteger"

    private(set) var status = BitPerfectStatus()
    var availableOutputDevices: [OutputDeviceOption] = []
    var selectedDeviceID: AudioDeviceID = kAudioObjectUnknown

    @ObservationIgnored nonisolated(unsafe) private var hoggedDeviceID: AudioDeviceID = kAudioObjectUnknown
    @ObservationIgnored nonisolated(unsafe) private var modifiedStreamID: AudioStreamID = kAudioObjectUnknown
    @ObservationIgnored nonisolated(unsafe) private var originalPhysicalFormat: AudioStreamBasicDescription?
    private var isMutatingHardware = false

    func refreshAvailableOutputDevices() {
        availableOutputDevices = Self.queryOutputDevices()
    }

    func setBindDiagnostics(actualBoundDeviceID: AudioDeviceID, status osStatus: OSStatus) {
        status.lastBindOSStatus = osStatus
        if actualBoundDeviceID != kAudioObjectUnknown {
            status.boundEngineDeviceName = Self.queryDeviceName(actualBoundDeviceID) ?? "ID \(actualBoundDeviceID)"
        } else {
            status.boundEngineDeviceName = "Unbound"
        }
    }

    var lockedDeviceID: AudioDeviceID {
        hoggedDeviceID
    }

    var isEnabled: Bool {
        status.isEnabled
    }

    var preferIntegerMode: Bool {
        status.preferIntegerMode
    }

    func isHoldingActiveLock(onOtherThan deviceID: AudioDeviceID) -> Bool {
        hoggedDeviceID != kAudioObjectUnknown
            && hoggedDeviceID != deviceID
            && Self.isDeviceAlive(hoggedDeviceID)
    }

    init() {
        let savedEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        let hasSavedInteger = UserDefaults.standard.object(forKey: Self.preferIntegerKey) != nil
        let savedInteger = hasSavedInteger ? UserDefaults.standard.bool(forKey: Self.preferIntegerKey) : true
        self.status.isEnabled = savedEnabled
        self.status.preferIntegerMode = savedInteger
    }

    deinit {
        if modifiedStreamID != kAudioObjectUnknown, let orig = originalPhysicalFormat {
            var fmt = orig
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioStreamPropertyPhysicalFormat,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            _ = AudioObjectSetPropertyData(
                modifiedStreamID,
                &addr,
                0,
                nil,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
                &fmt
            )
        }
        if hoggedDeviceID != kAudioObjectUnknown {
            var pid: pid_t = -1
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyHogMode,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            _ = AudioObjectSetPropertyData(
                hoggedDeviceID,
                &addr,
                0,
                nil,
                UInt32(MemoryLayout<pid_t>.size),
                &pid
            )
        }
    }

    // MARK: - Public Controls

    func setEnabled(_ enabled: Bool, deviceID: AudioDeviceID, trackSampleRate: Double, trackBitDepth: Int) {
        status.isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        if enabled {
            // If switching to a freshly chosen device, release any stale lock first.
            if hoggedDeviceID != kAudioObjectUnknown && hoggedDeviceID != deviceID {
                releaseHardwareOverrides()
            }
            syncForDeviceAndTrack(
                deviceID: deviceID,
                trackSampleRate: trackSampleRate,
                trackBitDepth: trackBitDepth
            )
        } else {
            releaseHardwareOverrides()
            refreshReadoutOnly(deviceID: deviceID, trackSampleRate: trackSampleRate)
            status.statusMessage = "Standard shared mode · DSP & software volume active."
        }
    }

    func setPreferIntegerMode(_ prefer: Bool, deviceID: AudioDeviceID, trackSampleRate: Double, trackBitDepth: Int) {
        status.preferIntegerMode = prefer
        UserDefaults.standard.set(prefer, forKey: Self.preferIntegerKey)
        guard status.isEnabled else { return }
        if !prefer {
            restorePhysicalFormatIfNeeded()
        }
        syncForDeviceAndTrack(
            deviceID: deviceID,
            trackSampleRate: trackSampleRate,
            trackBitDepth: trackBitDepth
        )
    }

    func syncForDeviceAndTrack(
        deviceID: AudioDeviceID,
        trackSampleRate: Double,
        trackBitDepth: Int
    ) {
        guard !isMutatingHardware else { return }
        guard deviceID != kAudioObjectUnknown else {
            status.activeDeviceName = "No Output Device"
            status.hasExclusiveLock = false
            status.isIntegerFormatActive = false
            status.statusMessage = "No active audio output device detected."
            return
        }

        // Prevent Hog Mode ping-pong: when our process hogs the DAC, macOS coreaudiod
        // temporarily kicks kAudioHardwarePropertyDefaultOutputDevice to the built-in
        // speakers. Keep our lock pinned to the DAC as long as it is still connected!
        let targetDeviceID: AudioDeviceID
        if hoggedDeviceID != kAudioObjectUnknown && hoggedDeviceID != deviceID {
            if Self.isDeviceAlive(hoggedDeviceID) {
                targetDeviceID = hoggedDeviceID
            } else {
                // Locked DAC was physically unplugged; release and move to the new device.
                releaseHardwareOverrides()
                targetDeviceID = deviceID
            }
        } else {
            targetDeviceID = deviceID
        }

        status.activeDeviceName = Self.queryDeviceName(targetDeviceID) ?? "Output Device"
        status.trackSampleRate = trackSampleRate
        status.hardwareSampleRate = SampleRateManager.queryNominalSampleRate(for: targetDeviceID) ?? 0

        guard status.isEnabled else {
            refreshReadoutOnly(deviceID: targetDeviceID, trackSampleRate: trackSampleRate)
            return
        }

        isMutatingHardware = true
        defer { isMutatingHardware = false }

        // 1. Acquire CoreAudio Exclusive / Hog Mode (skipping redundant set if already owned by us).
        let hogResult = acquireHogMode(on: targetDeviceID)
        status.hasExclusiveLock = hogResult.acquired

        // 2. Optionally switch physical stream format to Integer PCM matching track rate.
        if status.preferIntegerMode && trackSampleRate > 0 {
            applyBestPhysicalFormat(
                on: targetDeviceID,
                trackRate: trackSampleRate,
                trackBitDepth: max(16, trackBitDepth)
            )
        } else {
            updateCurrentPhysicalFormatReadout(on: targetDeviceID)
        }

        // Refresh hardware nominal rate after physical format switch.
        if let hwRate = SampleRateManager.queryNominalSampleRate(for: targetDeviceID) {
            status.hardwareSampleRate = hwRate
        }

        if hogResult.acquired {
            if status.isIntegerFormatActive {
                status.statusMessage = "Exclusive Integer lock active · DSP, fades & software volume bypassed."
            } else {
                status.statusMessage = "Exclusive lock active · DSP, fades & software volume bypassed."
            }
        } else if let ownerPID = hogResult.otherOwnerPID {
            status.statusMessage = "DAC locked by another app (PID \(ownerPID)). DSP bypass is still active."
        } else {
            status.statusMessage = "Device declined exclusive lock (shared mode). DSP bypass is still active."
        }
    }

    func refreshReadoutOnly(deviceID: AudioDeviceID, trackSampleRate: Double) {
        let effectiveDeviceID: AudioDeviceID
        if status.isEnabled && isHoldingActiveLock(onOtherThan: deviceID) {
            effectiveDeviceID = hoggedDeviceID
        } else {
            effectiveDeviceID = deviceID
        }
        guard effectiveDeviceID != kAudioObjectUnknown else { return }
        status.activeDeviceName = Self.queryDeviceName(effectiveDeviceID) ?? "Output Device"
        status.trackSampleRate = trackSampleRate
        status.hardwareSampleRate = SampleRateManager.queryNominalSampleRate(for: effectiveDeviceID) ?? status.hardwareSampleRate
        updateCurrentPhysicalFormatReadout(on: effectiveDeviceID)
    }

    func releaseHardwareOverrides() {
        restorePhysicalFormatIfNeeded()
        releaseHogModeIfNeeded()
        status.hasExclusiveLock = false
        status.isIntegerFormatActive = false
    }

    // MARK: - CoreAudio Hog Mode

    private func acquireHogMode(on deviceID: AudioDeviceID) -> (acquired: Bool, otherOwnerPID: pid_t?) {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else {
            return (false, nil)
        }

        let myPID = getpid()
        var currentPID: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &currentPID) == noErr {
            if currentPID == myPID {
                hoggedDeviceID = deviceID
                return (true, nil)
            }
            if currentPID != -1 && currentPID != 0 {
                return (false, currentPID)
            }
        }

        var isSettable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &addr, &isSettable) == noErr,
              isSettable.boolValue else {
            return (false, nil)
        }

        var desiredPID = myPID
        let err = AudioObjectSetPropertyData(
            deviceID,
            &addr,
            0,
            nil,
            UInt32(MemoryLayout<pid_t>.size),
            &desiredPID
        )
        if err == noErr {
            hoggedDeviceID = deviceID
            return (true, nil)
        }
        return (false, nil)
    }

    private func releaseHogModeIfNeeded() {
        let deviceID = hoggedDeviceID
        guard deviceID != kAudioObjectUnknown else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = -1
        _ = AudioObjectSetPropertyData(
            deviceID,
            &addr,
            0,
            nil,
            UInt32(MemoryLayout<pid_t>.size),
            &pid
        )
        hoggedDeviceID = kAudioObjectUnknown
    }

    // MARK: - CoreAudio Physical Stream Format (Integer Mode)

    private func applyBestPhysicalFormat(
        on deviceID: AudioDeviceID,
        trackRate: Double,
        trackBitDepth: Int
    ) {
        guard let streamID = Self.queryPrimaryOutputStreamID(for: deviceID) else {
            status.isIntegerFormatActive = false
            return
        }

        let currentFmt = Self.queryPhysicalFormat(for: streamID)
        let available = Self.queryAvailablePhysicalFormats(for: streamID)
        guard let targetFmt = Self.selectBestPhysicalFormat(
            forTrackRate: trackRate,
            trackBitDepth: trackBitDepth,
            available: available
        ) else {
            updateCurrentPhysicalFormatReadout(on: deviceID)
            return
        }

        if let currentFmt,
           abs(currentFmt.mSampleRate - targetFmt.mSampleRate) < 1.0,
           currentFmt.mBitsPerChannel == targetFmt.mBitsPerChannel,
           currentFmt.mFormatFlags == targetFmt.mFormatFlags {
            status.activePhysicalBitDepth = Int(currentFmt.mBitsPerChannel)
            status.activePhysicalFormatLabel = Self.formatBitDepthLabel(for: currentFmt)
            status.isIntegerFormatActive = Self.isIntegerPCM(currentFmt)
            return
        }

        if modifiedStreamID == kAudioObjectUnknown, let currentFmt {
            modifiedStreamID = streamID
            originalPhysicalFormat = currentFmt
        }

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyPhysicalFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutableFmt = targetFmt
        let err = AudioObjectSetPropertyData(
            streamID,
            &addr,
            0,
            nil,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &mutableFmt
        )
        if err == noErr {
            status.activePhysicalBitDepth = Int(targetFmt.mBitsPerChannel)
            status.activePhysicalFormatLabel = Self.formatBitDepthLabel(for: targetFmt)
            status.isIntegerFormatActive = Self.isIntegerPCM(targetFmt)
        } else {
            updateCurrentPhysicalFormatReadout(on: deviceID)
        }
    }

    private func restorePhysicalFormatIfNeeded() {
        let streamID = modifiedStreamID
        guard streamID != kAudioObjectUnknown, var orig = originalPhysicalFormat else {
            modifiedStreamID = kAudioObjectUnknown
            originalPhysicalFormat = nil
            return
        }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyPhysicalFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        _ = AudioObjectSetPropertyData(
            streamID,
            &addr,
            0,
            nil,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size),
            &orig
        )
        modifiedStreamID = kAudioObjectUnknown
        originalPhysicalFormat = nil
    }

    private func updateCurrentPhysicalFormatReadout(on deviceID: AudioDeviceID) {
        guard let streamID = Self.queryPrimaryOutputStreamID(for: deviceID),
              let fmt = Self.queryPhysicalFormat(for: streamID) else {
            status.activePhysicalBitDepth = 0
            status.activePhysicalFormatLabel = "—"
            status.isIntegerFormatActive = false
            return
        }
        status.activePhysicalBitDepth = Int(fmt.mBitsPerChannel)
        status.activePhysicalFormatLabel = Self.formatBitDepthLabel(for: fmt)
        status.isIntegerFormatActive = Self.isIntegerPCM(fmt)
    }

    // MARK: - Pure Testable Helpers

    nonisolated static func isExactRateMatch(trackRate: Double, hardwareRate: Double) -> Bool {
        guard trackRate > 0, hardwareRate > 0, trackRate.isFinite, hardwareRate.isFinite else {
            return false
        }
        return abs(trackRate - hardwareRate) < 1.0
    }

    nonisolated static func isIntegerPCM(_ format: AudioStreamBasicDescription) -> Bool {
        format.mFormatID == kAudioFormatLinearPCM
            && (format.mFormatFlags & kAudioFormatFlagIsFloat) == 0
    }

    nonisolated static func formatBitDepthLabel(for format: AudioStreamBasicDescription) -> String {
        let bits = Int(format.mBitsPerChannel)
        guard bits > 0 else { return "PCM" }
        if format.mFormatID == kAudioFormatLinearPCM {
            let kind = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0 ? "Float" : "Int"
            return "\(bits)-bit \(kind)"
        }
        return "\(bits)-bit"
    }

    /// Picks the best physical stream format for bit-perfect playback:
    /// 1. Exact sample rate, integer PCM, smallest bit depth >= `trackBitDepth` (e.g. 16->16 or 24, 24->24 or 32)
    /// 2. Exact sample rate, integer PCM, highest available bit depth
    /// 3. Exact sample rate, float PCM, highest available bit depth
    nonisolated static func selectBestPhysicalFormat(
        forTrackRate trackRate: Double,
        trackBitDepth: Int,
        available: [AudioStreamRangedDescription]
    ) -> AudioStreamBasicDescription? {
        guard trackRate.isFinite, trackRate > 0 else { return nil }

        let matchingRate: [AudioStreamBasicDescription] = available.compactMap { ranged in
            let fmt = ranged.mFormat
            guard fmt.mFormatID == kAudioFormatLinearPCM, fmt.mChannelsPerFrame >= 2 else {
                return nil
            }
            let minR = ranged.mSampleRateRange.mMinimum
            let maxR = ranged.mSampleRateRange.mMaximum
            if trackRate >= minR - 1.0 && trackRate <= maxR + 1.0 {
                var exact = fmt
                exact.mSampleRate = trackRate
                return exact
            }
            return nil
        }

        guard !matchingRate.isEmpty else { return nil }

        let intFormats = matchingRate.filter { isIntegerPCM($0) }
        if let bestIntGE = intFormats
            .filter({ Int($0.mBitsPerChannel) >= max(16, trackBitDepth) })
            .min(by: { $0.mBitsPerChannel < $1.mBitsPerChannel }) {
            return bestIntGE
        }
        if let highestInt = intFormats.max(by: { $0.mBitsPerChannel < $1.mBitsPerChannel }) {
            return highestInt
        }
        return matchingRate.max(by: { $0.mBitsPerChannel < $1.mBitsPerChannel })
    }

    // MARK: - CoreAudio Property Queries

    nonisolated static func isDeviceAlive(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != kAudioObjectUnknown else { return false }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &alive) == noErr && alive != 0
    }

    nonisolated static func queryOutputDevices() -> [OutputDeviceOption] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioDeviceID>.size) else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else {
            return []
        }
        return ids.compactMap { id in
            guard id != kAudioObjectUnknown,
                  queryPrimaryOutputStreamID(for: id) != nil,
                  let name = queryDeviceName(id),
                  !name.isEmpty else {
                return nil
            }
            return OutputDeviceOption(id: id, name: name)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated static func queryDeviceName(_ deviceID: AudioDeviceID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var unmanaged: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &unmanaged) == noErr,
              let cf = unmanaged?.takeRetainedValue() else {
            return nil
        }
        return (cf as String).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func queryPrimaryOutputStreamID(for deviceID: AudioDeviceID) -> AudioStreamID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioStreamID>.size) else {
            return nil
        }
        let count = Int(size) / MemoryLayout<AudioStreamID>.size
        var streams = [AudioStreamID](repeating: kAudioObjectUnknown, count: count)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &streams) == noErr else {
            return nil
        }
        return streams.first(where: { $0 != kAudioObjectUnknown })
    }

    nonisolated private static func queryPhysicalFormat(for streamID: AudioStreamID) -> AudioStreamBasicDescription? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyPhysicalFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var fmt = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(streamID, &addr, 0, nil, &size, &fmt) == noErr else {
            return nil
        }
        return fmt
    }

    nonisolated private static func queryAvailablePhysicalFormats(for streamID: AudioStreamID) -> [AudioStreamRangedDescription] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioStreamPropertyAvailablePhysicalFormats,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(streamID, &addr, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioStreamRangedDescription>.size) else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioStreamRangedDescription>.size
        var list = [AudioStreamRangedDescription](repeating: AudioStreamRangedDescription(), count: count)
        guard AudioObjectGetPropertyData(streamID, &addr, 0, nil, &size, &list) == noErr else {
            return []
        }
        return list
    }
}
