//
//  OutputDeviceProfileManager.swift
//  PowerampMac
//
//  Per-output hardware device binding & automatic DSP profile switching.
//  Reuses SystemVolumeObserver's default-output listener and watches only the
//  active device's kAudioDevicePropertyDataSource for shared 3.5 mm jack changes.
//

import CoreAudio
import Foundation
import Observation

// MARK: - Core Data Models

nonisolated struct OutputDeviceIdentity: Equatable, Sendable {
    let hardwareKey: String
    let deviceUID: String
    let dataSourceID: String
    let deviceName: String
    let dataSourceName: String?

    var displayLabel: String {
        if let ds = dataSourceName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ds.isEmpty,
           ds.caseInsensitiveCompare(deviceName) != .orderedSame {
            return "\(deviceName) · \(ds)"
        }
        return deviceName
    }

    static func makeHardwareKey(deviceUID: String, dataSourceID: String?) -> String {
        let uid = deviceUID.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeUID = uid.isEmpty ? "unknown-device" : uid
        let rawDS = dataSourceID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let safeDS = rawDS.isEmpty ? "default" : rawDS
        return "\(safeUID)::\(safeDS)"
    }
}

nonisolated struct EQProfileSnapshot: Codable, Equatable, Sendable {
    var enabled: Bool
    var selectedPresetID: String?
    var eqPreampDB: Double
    var bands: [PEQBand]
    var toneEnabled: Bool
    var toneBassDB: Double
    var toneTrebleDB: Double

    static let safeFlat = EQProfileSnapshot(
        enabled: false,
        selectedPresetID: PEQPreset.flat.id,
        eqPreampDB: 0.0,
        bands: PEQBand.defaultStarterBands,
        toneEnabled: false,
        toneBassDB: 0.0,
        toneTrebleDB: 0.0
    )
}

nonisolated struct StereoProfileSnapshot: Codable, Equatable, Sendable {
    var stereoWidth: Double
    var stereoWidthBypassed: Bool
    var balance: Double
    var monoEnabled: Bool

    static let safeFlat = StereoProfileSnapshot(
        stereoWidth: 0.0,
        stereoWidthBypassed: false,
        balance: 0.0,
        monoEnabled: false
    )
}

nonisolated struct ReverbProfileSnapshot: Codable, Equatable, Sendable {
    var enabled: Bool
    var selectedPresetID: String?
    var parameters: ReverbParameters

    static let safeFlat = ReverbProfileSnapshot(
        enabled: false,
        selectedPresetID: ReverbPreset.dailyDepth.id,
        parameters: .dailyDepth
    )
}

nonisolated struct DSPProfileSnapshot: Codable, Equatable, Sendable {
    var eq: EQProfileSnapshot
    var iso226: ISO226LoudnessSettings
    var stereo: StereoProfileSnapshot
    var reverb: ReverbProfileSnapshot

    static let safeFlat = DSPProfileSnapshot(
        eq: .safeFlat,
        iso226: .default,
        stereo: .safeFlat,
        reverb: .safeFlat
    )
}

nonisolated struct OutputSubProfile: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    var snapshot: DSPProfileSnapshot
    var updatedAt: Date

    static func safeFlat(name: String = "Safe Flat") -> OutputSubProfile {
        OutputSubProfile(
            id: "sub.\(UUID().uuidString)",
            name: name,
            snapshot: .safeFlat,
            updatedAt: .now
        )
    }
}

nonisolated struct OutputDeviceProfileRecord: Codable, Equatable, Identifiable, Sendable {
    var id: String { hardwareKey }
    let hardwareKey: String
    let deviceUID: String
    let dataSourceID: String
    var deviceName: String
    var dataSourceName: String?
    var activeSubProfileID: String
    var subProfiles: [OutputSubProfile]

    var displayLabel: String {
        if let ds = dataSourceName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ds.isEmpty,
           ds.caseInsensitiveCompare(deviceName) != .orderedSame {
            return "\(deviceName) · \(ds)"
        }
        return deviceName
    }

    var activeSubProfile: OutputSubProfile? {
        subProfiles.first(where: { $0.id == activeSubProfileID }) ?? subProfiles.first
    }
}

nonisolated struct OutputProfilesDocument: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int = OutputProfilesDocument.currentVersion
    var autoSwitchEnabled: Bool = true
    var autoSaveEnabled: Bool = true
    var devices: [String: OutputDeviceProfileRecord] = [:]
}

// MARK: - Persistence Store

nonisolated struct OutputDeviceProfileStore: Sendable {
    let fileURL: URL

    static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport
            .appendingPathComponent("PowerampMac", isDirectory: true)
            .appendingPathComponent("OutputProfiles.json")
    }

    init(fileURL: URL = OutputDeviceProfileStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    func load() -> OutputProfilesDocument {
        guard let data = try? Data(contentsOf: fileURL) else {
            return OutputProfilesDocument()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var doc = try? decoder.decode(OutputProfilesDocument.self, from: data) else {
            return OutputProfilesDocument()
        }
        if doc.version <= 0 {
            doc.version = OutputProfilesDocument.currentVersion
        }
        return doc
    }

    func save(_ document: OutputProfilesDocument) {
        let parent = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(document) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - Manager

@MainActor
@Observable
final class OutputDeviceProfileManager {
    private let store: OutputDeviceProfileStore
    private let eventQueue = DispatchQueue(label: "com.powerampmac.outputprofiles.events")
    @ObservationIgnored nonisolated(unsafe) private var observedDeviceID: AudioObjectID = kAudioObjectUnknown
    @ObservationIgnored nonisolated(unsafe) private var dataSourceListenerBlock: AudioObjectPropertyListenerBlock?
    @ObservationIgnored nonisolated(unsafe) private var pendingSwitchWork: DispatchWorkItem?

    private(set) var document: OutputProfilesDocument
    private(set) var activeIdentity: OutputDeviceIdentity?
    private(set) var isApplyingProfile: Bool = false

    var onApplyProfile: ((DSPProfileSnapshot) -> Void)?
    var captureCurrentSnapshot: (() -> DSPProfileSnapshot)?

    var autoSwitchEnabled: Bool {
        get { document.autoSwitchEnabled }
        set {
            guard document.autoSwitchEnabled != newValue else { return }
            document.autoSwitchEnabled = newValue
            persist()
        }
    }

    var autoSaveEnabled: Bool {
        get { document.autoSaveEnabled }
        set {
            guard document.autoSaveEnabled != newValue else { return }
            document.autoSaveEnabled = newValue
            persist()
        }
    }

    var activeRecord: OutputDeviceProfileRecord? {
        guard let key = activeIdentity?.hardwareKey else { return nil }
        return document.devices[key]
    }

    var activeSubProfile: OutputSubProfile? {
        activeRecord?.activeSubProfile
    }

    var savedDevicesSorted: [OutputDeviceProfileRecord] {
        document.devices.values.sorted {
            $0.displayLabel.localizedStandardCompare($1.displayLabel) == .orderedAscending
        }
    }

    init(store: OutputDeviceProfileStore = OutputDeviceProfileStore()) {
        self.store = store
        self.document = store.load()
    }

    deinit {
        pendingSwitchWork?.cancel()
        if let block = dataSourceListenerBlock, observedDeviceID != kAudioObjectUnknown {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDataSource,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &addr, eventQueue, block)
        }
    }

    // MARK: - CoreAudio Device Binding (reusing SystemVolumeObserver)

    /// Called when SystemVolumeObserver detects a default-output change.
    /// Registers a scoped kAudioDevicePropertyDataSource listener only on the active device.
    func handleObservedDeviceChanged(deviceID: AudioObjectID, fallbackDeviceName: String) {
        eventQueue.async { [weak self] in
            guard let self else { return }
            self.rebindDataSourceListener(to: deviceID)
            self.scheduleDebouncedIdentityResolution(deviceID: deviceID, fallbackDeviceName: fallbackDeviceName)
        }
    }

    nonisolated private func rebindDataSourceListener(to deviceID: AudioObjectID) {
        if let oldBlock = dataSourceListenerBlock, observedDeviceID != kAudioObjectUnknown {
            var oldAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDataSource,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &oldAddr, eventQueue, oldBlock)
            dataSourceListenerBlock = nil
        }
        observedDeviceID = deviceID
        guard deviceID != kAudioObjectUnknown else { return }

        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let name = Self.fetchDeviceName(deviceID) ?? "Output Device"
            self.scheduleDebouncedIdentityResolution(deviceID: deviceID, fallbackDeviceName: name)
        }
        if AudioObjectAddPropertyListenerBlock(deviceID, &addr, eventQueue, block) == noErr {
            dataSourceListenerBlock = block
        }
    }

    nonisolated private func scheduleDebouncedIdentityResolution(deviceID: AudioObjectID, fallbackDeviceName: String) {
        pendingSwitchWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard deviceID != kAudioObjectUnknown else { return }
            let identity = Self.resolveIdentity(deviceID: deviceID, fallbackDeviceName: fallbackDeviceName)
            Task { @MainActor [weak self] in
                self?.switchToDevice(identity, applyIfAutoSwitchOn: true)
            }
        }
        pendingSwitchWork = work
        eventQueue.asyncAfter(deadline: .now() + .milliseconds(200), execute: work)
    }

    // MARK: - Profile Switching & Re-Entrancy Guard

    /// Switches active hardware identity. Unknown outputs always initialize to Safe Flat
    /// rather than copying the outgoing device's live DSP settings.
    func switchToDevice(_ identity: OutputDeviceIdentity, applyIfAutoSwitchOn: Bool = true) {
        let isSameDevice = activeIdentity?.hardwareKey == identity.hardwareKey
        activeIdentity = identity

        if var existing = document.devices[identity.hardwareKey] {
            var metadataChanged = false
            if existing.deviceName != identity.deviceName {
                existing.deviceName = identity.deviceName
                metadataChanged = true
            }
            if existing.dataSourceName != identity.dataSourceName {
                existing.dataSourceName = identity.dataSourceName
                metadataChanged = true
            }
            if existing.subProfiles.isEmpty {
                let flat = OutputSubProfile.safeFlat()
                existing.subProfiles = [flat]
                existing.activeSubProfileID = flat.id
                metadataChanged = true
            } else if !existing.subProfiles.contains(where: { $0.id == existing.activeSubProfileID }) {
                existing.activeSubProfileID = existing.subProfiles[0].id
                metadataChanged = true
            }
            if metadataChanged {
                document.devices[identity.hardwareKey] = existing
                persist()
            }
        } else {
            let flat = OutputSubProfile.safeFlat()
            let record = OutputDeviceProfileRecord(
                hardwareKey: identity.hardwareKey,
                deviceUID: identity.deviceUID,
                dataSourceID: identity.dataSourceID,
                deviceName: identity.deviceName,
                dataSourceName: identity.dataSourceName,
                activeSubProfileID: flat.id,
                subProfiles: [flat]
            )
            document.devices[identity.hardwareKey] = record
            persist()
        }

        guard !isSameDevice,
              applyIfAutoSwitchOn,
              autoSwitchEnabled,
              let targetSnapshot = activeSubProfile?.snapshot else {
            return
        }
        applySnapshotSafely(targetSnapshot)
    }

    /// Saves live tweaks to the active sub-profile when auto-save is enabled
    /// and we are not currently inside a profile switch (re-entrancy guard).
    func recordLiveTweaks(_ snapshot: DSPProfileSnapshot? = nil) {
        guard !isApplyingProfile,
              autoSaveEnabled,
              let key = activeIdentity?.hardwareKey,
              var record = document.devices[key],
              let idx = record.subProfiles.firstIndex(where: { $0.id == record.activeSubProfileID }) else {
            return
        }
        guard let resolved = snapshot ?? captureCurrentSnapshot?() else { return }
        if record.subProfiles[idx].snapshot == resolved {
            return
        }
        record.subProfiles[idx].snapshot = resolved
        record.subProfiles[idx].updatedAt = .now
        document.devices[key] = record
        persist()
    }

    private func applySnapshotSafely(_ snapshot: DSPProfileSnapshot) {
        isApplyingProfile = true
        defer { isApplyingProfile = false }
        onApplyProfile?(snapshot)
    }

    // MARK: - Sub-Profile CRUD

    func selectSubProfile(id: String) {
        guard let key = activeIdentity?.hardwareKey,
              var record = document.devices[key],
              let sub = record.subProfiles.first(where: { $0.id == id }) else {
            return
        }
        record.activeSubProfileID = sub.id
        document.devices[key] = record
        persist()
        applySnapshotSafely(sub.snapshot)
    }

    @discardableResult
    func addSubProfile(name: String, snapshot: DSPProfileSnapshot? = nil) -> OutputSubProfile? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let key = activeIdentity?.hardwareKey,
              var record = document.devices[key] else {
            return nil
        }
        let initialSnapshot = snapshot ?? captureCurrentSnapshot?() ?? .safeFlat
        let sub = OutputSubProfile(
            id: "sub.\(UUID().uuidString)",
            name: trimmed,
            snapshot: initialSnapshot,
            updatedAt: .now
        )
        record.subProfiles.append(sub)
        record.activeSubProfileID = sub.id
        document.devices[key] = record
        persist()
        return sub
    }

    func renameSubProfile(id: String, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let key = activeIdentity?.hardwareKey,
              var record = document.devices[key],
              let idx = record.subProfiles.firstIndex(where: { $0.id == id }) else {
            return
        }
        record.subProfiles[idx].name = trimmed
        record.subProfiles[idx].updatedAt = .now
        document.devices[key] = record
        persist()
    }

    @discardableResult
    func duplicateSubProfile(id: String, newName: String? = nil) -> OutputSubProfile? {
        guard let key = activeIdentity?.hardwareKey,
              var record = document.devices[key],
              let source = record.subProfiles.first(where: { $0.id == id }) else {
            return nil
        }
        let resolvedName = newName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let copyName = (resolvedName?.isEmpty == false) ? resolvedName! : "\(source.name) Copy"
        let copy = OutputSubProfile(
            id: "sub.\(UUID().uuidString)",
            name: copyName,
            snapshot: source.snapshot,
            updatedAt: .now
        )
        record.subProfiles.append(copy)
        record.activeSubProfileID = copy.id
        document.devices[key] = record
        persist()
        return copy
    }

    func deleteSubProfile(id: String) {
        guard let key = activeIdentity?.hardwareKey,
              var record = document.devices[key],
              record.subProfiles.count > 1 else {
            return
        }
        let wasActive = record.activeSubProfileID == id
        record.subProfiles.removeAll { $0.id == id }
        if wasActive, let fallback = record.subProfiles.first {
            record.activeSubProfileID = fallback.id
            document.devices[key] = record
            persist()
            applySnapshotSafely(fallback.snapshot)
            return
        }
        document.devices[key] = record
        persist()
    }

    func resetActiveToFlat() {
        guard let key = activeIdentity?.hardwareKey,
              var record = document.devices[key],
              let idx = record.subProfiles.firstIndex(where: { $0.id == record.activeSubProfileID }) else {
            applySnapshotSafely(.safeFlat)
            return
        }
        record.subProfiles[idx].snapshot = .safeFlat
        record.subProfiles[idx].updatedAt = .now
        document.devices[key] = record
        persist()
        applySnapshotSafely(.safeFlat)
    }

    private func persist() {
        store.save(document)
    }

    // MARK: - CoreAudio Identity Helpers

    nonisolated static func resolveIdentity(deviceID: AudioObjectID, fallbackDeviceName: String) -> OutputDeviceIdentity {
        let uid = fetchDeviceUID(deviceID) ?? "unknown-\(deviceID)"
        let name = fetchDeviceName(deviceID) ?? fallbackDeviceName
        let dsID = fetchDataSourceID(deviceID)
        let dsString = dsID.map { String($0) }
        let dsName = dsID.flatMap { fetchDataSourceName(deviceID, dataSourceID: $0) }
        return OutputDeviceIdentity(
            hardwareKey: OutputDeviceIdentity.makeHardwareKey(deviceUID: uid, dataSourceID: dsString),
            deviceUID: uid,
            dataSourceID: dsString ?? "default",
            deviceName: name,
            dataSourceName: dsName
        )
    }

    nonisolated private static func fetchDeviceUID(_ deviceID: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var unmanagedUID: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &unmanagedUID) == noErr,
              let ref = unmanagedUID?.takeRetainedValue() else {
            return nil
        }
        let uid = (ref as String).trimmingCharacters(in: .whitespacesAndNewlines)
        return uid.isEmpty ? nil : uid
    }

    nonisolated private static func fetchDeviceName(_ deviceID: AudioObjectID) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var unmanagedName: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &unmanagedName) == noErr,
              let ref = unmanagedName?.takeRetainedValue() else {
            return nil
        }
        let name = (ref as String).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    nonisolated private static func fetchDataSourceID(_ deviceID: AudioObjectID) -> UInt32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSource,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var dataSourceID: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &dataSourceID) == noErr else {
            return nil
        }
        return dataSourceID
    }

    nonisolated private static func fetchDataSourceName(_ deviceID: AudioObjectID, dataSourceID: UInt32) -> String? {
        var dsID = dataSourceID
        var cfName: Unmanaged<CFString>?
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDataSourceNameForIDCFString,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
        var size = UInt32(MemoryLayout<AudioValueTranslation>.size)
        let status: OSStatus = withUnsafeMutablePointer(to: &dsID) { dsPtr in
            withUnsafeMutablePointer(to: &cfName) { namePtr in
                var translation = AudioValueTranslation(
                    mInputData: dsPtr,
                    mInputDataSize: UInt32(MemoryLayout<UInt32>.size),
                    mOutputData: namePtr,
                    mOutputDataSize: UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
                )
                return AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &translation)
            }
        }
        guard status == noErr,
              let ref = cfName?.takeRetainedValue() else {
            return nil
        }
        let name = (ref as String).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}
