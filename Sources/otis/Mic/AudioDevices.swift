import Combine
import CoreAudio
import Foundation
import IOKit

/// What a press would record from, resolved at press time.
struct MicInputStatus: Equatable {
    let name: String
    let isInternalMic: Bool
    let lidClosed: Bool

    /// Apple silicon MacBooks disconnect the internal mic in hardware while
    /// the lid is closed; it then delivers only zeros. A headset on the
    /// jack shares the built-in transport but keeps working.
    var isLidBlocked: Bool { isInternalMic && lidClosed }
}

/// One selectable input device, identified by its CoreAudio UID. The UID is
/// what we persist: device IDs are reassigned across reboots and replugs,
/// UIDs are stable for the same physical device.
struct AudioInputDevice: Equatable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

enum AudioDevices {
    static func inputs() -> [AudioInputDevice] {
        var address = address(kAudioHardwarePropertyDevices)
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            systemObject, &address, 0, nil, &size
        ) == noErr, size > 0 else { return [] }

        var ids = [AudioDeviceID](
            repeating: 0,
            count: Int(size) / MemoryLayout<AudioDeviceID>.size
        )
        guard AudioObjectGetPropertyData(
            systemObject, &address, 0, nil, &size, &ids
        ) == noErr else { return [] }

        return ids.compactMap { id in
            guard inputChannelCount(id) > 0,
                  isPickable(id),
                  let uid = stringProperty(id, kAudioDevicePropertyDeviceUID),
                  let name = stringProperty(id, kAudioObjectPropertyName)
            else { return nil }
            return AudioInputDevice(id: id, uid: uid, name: name)
        }
    }

    /// Sound settings hides these too: transient aggregates coreaudiod builds
    /// to fuse default input+output for some app (CADefaultDeviceAggregate-*)
    /// die without notice and their UIDs never come back, so a pin to one
    /// would silently break. Same for devices flagged hidden by their driver.
    private static func isPickable(_ id: AudioDeviceID) -> Bool {
        if uint32Property(
            id,
            kAudioDevicePropertyTransportType
        ) == kAudioDeviceTransportTypeAggregate {
            return false
        }
        return uint32Property(id, kAudioDevicePropertyIsHidden) != 1
    }

    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        inputs().first { $0.uid == uid }?.id
    }

    static func containsDevice(uid: String) -> Bool {
        deviceID(forUID: uid) != nil
    }

    /// Every device CoreAudio reports, including ones `inputs()` filters
    /// out, so a log shows why a pinned UID failed to resolve.
    static func describeAll() -> String {
        var address = address(kAudioHardwarePropertyDevices)
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            systemObject, &address, 0, nil, &size
        ) == noErr, size > 0 else { return "none" }
        var ids = [AudioDeviceID](
            repeating: 0,
            count: Int(size) / MemoryLayout<AudioDeviceID>.size
        )
        guard AudioObjectGetPropertyData(
            systemObject, &address, 0, nil, &size, &ids
        ) == noErr else { return "none" }
        return ids.map { id in
            let uid = stringProperty(id, kAudioDevicePropertyDeviceUID) ?? "?"
            let name = stringProperty(id, kAudioObjectPropertyName) ?? "?"
            let alive = uint32Property(id, kAudioDevicePropertyDeviceIsAlive)
                .map(String.init) ?? "?"
            return "[\(id) \(name) uid=\(uid) in=\(inputChannelCount(id))"
                + " pickable=\(isPickable(id)) alive=\(alive)]"
        }.joined(separator: " ")
    }

    /// Name and transport (`blue`, `bltn`, `usb `, `virt`, ...) for logs.
    static func label(_ id: AudioDeviceID) -> String {
        let name = stringProperty(id, kAudioObjectPropertyName) ?? "?"
        guard let transport = uint32Property(
            id, kAudioDevicePropertyTransportType
        ) else { return "\(name) (?)" }
        let bytes = withUnsafeBytes(of: transport.bigEndian) { Array($0) }
        let code = String(bytes: bytes, encoding: .ascii) ?? "\(transport)"
        return "\(name) (\(code))"
    }

    /// Device-side state for Bluetooth experiments: the nominal rate and
    /// whether any process has its IO running (e.g. HFP mic open).
    static func probe(_ id: AudioDeviceID) -> String {
        var address = address(kAudioDevicePropertyNominalSampleRate)
        var size = UInt32(MemoryLayout<Float64>.size)
        var rate: Float64 = 0
        let rateStatus = AudioObjectGetPropertyData(
            id, &address, 0, nil, &size, &rate
        )
        let running = uint32Property(
            id, kAudioDevicePropertyDeviceIsRunningSomewhere
        )
        return String(
            format: "nominal %@ · running-somewhere %@",
            rateStatus == noErr ? String(format: "%.0f", rate) : "?",
            running.map(String.init) ?? "?"
        )
    }

    static func nominalSampleRate(_ id: AudioDeviceID) -> Double? {
        guard id != kAudioObjectUnknown else { return nil }
        var address = address(kAudioDevicePropertyNominalSampleRate)
        var size = UInt32(MemoryLayout<Float64>.size)
        var rate: Float64 = 0
        guard AudioObjectGetPropertyData(
            id, &address, 0, nil, &size, &rate
        ) == noErr, rate > 0 else { return nil }
        return rate
    }

    /// Resolves the real default input: Otis itself may be bound to a
    /// per-process CADefaultDeviceAggregate that hides the device.
    static func inputStatus(pinnedUID: String?) -> MicInputStatus? {
        let id = pinnedUID.map(translate(uid:)) ?? defaultInputID()
        guard let id, id != kAudioObjectUnknown else { return nil }
        let isInternalMic = stringProperty(id, kAudioDevicePropertyDeviceUID)
            == "BuiltInMicrophoneDevice"
        return MicInputStatus(
            name: stringProperty(id, kAudioObjectPropertyName) ?? "Microphone",
            isInternalMic: isInternalMic,
            lidClosed: isInternalMic && isLidClosed()
        )
    }

    static func defaultInputIsBluetooth() -> Bool {
        guard let id = defaultInputID() else { return false }
        let transport = uint32Property(id, kAudioDevicePropertyTransportType)
        return transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func defaultInputID() -> AudioDeviceID? {
        uint32Property(
            AudioObjectID(kAudioObjectSystemObject),
            kAudioHardwarePropertyDefaultInputDevice
        )
    }

    /// One HAL read instead of enumerating every device on the press path.
    private static func translate(uid: String) -> AudioDeviceID? {
        var address = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var cfUID = uid as CFString
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: &cfUID) { uidPointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                uidPointer,
                &size,
                &id
            )
        }
        guard status == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    static func isLidClosed() -> Bool {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("IOPMrootDomain")
        )
        guard service != 0 else { return false }
        defer { IOObjectRelease(service) }
        let value = IORegistryEntryCreateCFProperty(
            service,
            "AppleClamshellState" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue()
        return value as? Bool ?? false
    }

    static func addDeviceListListener(
        queue: DispatchQueue,
        handler: @escaping () -> Void
    ) -> AudioObjectPropertyListenerBlock? {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyDevices)
        var block: AudioObjectPropertyListenerBlock!
        block = { _, _ in
            queue.async(execute: handler)
        }
        guard AudioObjectAddPropertyListenerBlock(
            systemObject,
            &address,
            queue,
            block
        ) == noErr else { return nil }
        return block
    }

    static func removeDeviceListListener(
        _ block: @escaping AudioObjectPropertyListenerBlock,
        queue: DispatchQueue
    ) {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)
        var address = address(kAudioHardwarePropertyDevices)
        AudioObjectRemovePropertyListenerBlock(
            systemObject,
            &address,
            queue,
            block
        )
    }

    private static func inputChannelCount(_ id: AudioDeviceID) -> Int {
        var address = address(
            kAudioDevicePropertyStreamConfiguration,
            scope: kAudioDevicePropertyScopeInput
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            id, &address, 0, nil, &size
        ) == noErr, size > 0
        else { return 0 }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(
            id, &address, 0, nil, &size, raw
        ) == noErr else { return 0 }

        let buffers = UnsafeMutableAudioBufferListPointer(
            raw.assumingMemoryBound(to: AudioBufferList.self)
        )
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// nil when the device doesn't implement the property (common: IsHidden
    /// is only present on devices that are actually hidden).
    private static func uint32Property(
        _ id: AudioDeviceID,
        _ selector: AudioObjectPropertySelector
    ) -> UInt32? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<UInt32>.size)
        var value: UInt32 = 0
        guard AudioObjectGetPropertyData(
            id, &address, 0, nil, &size, &value
        ) == noErr else { return nil }
        return value
    }

    private static func stringProperty(
        _ id: AudioDeviceID,
        _ selector: AudioObjectPropertySelector
    ) -> String? {
        var address = address(selector)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: CFString?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}

@MainActor
final class MicrophoneSelection: ObservableObject {
    struct Snapshot: Equatable {
        let devices: [AudioInputDevice]
        let selectedUID: String?
        let selectedName: String?
        let hasLoaded: Bool

        var isDisconnected: Bool {
            guard hasLoaded, let selectedUID else { return false }
            return !devices.contains { $0.uid == selectedUID }
        }

        var displayName: String {
            guard let selectedUID else { return "System default" }
            return devices.first { $0.uid == selectedUID }?.name
                ?? selectedName
                ?? "Selected microphone"
        }
    }

    @Published private(set) var snapshot: Snapshot
    @Published var isSelectionEnabled = false
    private let loadDevices: @Sendable () async -> [AudioInputDevice]
    private var refreshTask: Task<Void, Never>?
    private var refreshRequested = false
    private var observer: AudioObjectPropertyListenerBlock?

    init(
        uid: String?,
        name: String?,
        loadDevices: @escaping @Sendable () async -> [AudioInputDevice] = {
            await Task.detached(priority: .userInitiated) {
                AudioDevices.inputs()
            }.value
        },
        observeDeviceChanges: Bool = true
    ) {
        snapshot = Snapshot(
            devices: [],
            selectedUID: uid,
            selectedName: name,
            hasLoaded: false
        )
        self.loadDevices = loadDevices
        if observeDeviceChanges {
            observer = AudioDevices.addDeviceListListener(
                queue: .main
            ) { [weak self] in
                self?.refresh()
            }
        }
        refresh()
    }

    deinit {
        refreshTask?.cancel()
        if let observer {
            AudioDevices.removeDeviceListListener(
                observer,
                queue: .main
            )
        }
    }

    func refresh() {
        guard refreshTask == nil else {
            refreshRequested = true
            return
        }
        let loadDevices = loadDevices
        refreshTask = Task { [weak self] in
            let devices = await loadDevices()
            guard !Task.isCancelled else { return }
            self?.didLoad(devices)
        }
    }

    func apply(uid: String?, name: String?) {
        snapshot = Snapshot(
            devices: snapshot.devices,
            selectedUID: uid,
            selectedName: name,
            hasLoaded: snapshot.hasLoaded
        )
    }

    private func didLoad(_ devices: [AudioInputDevice]) {
        snapshot = Snapshot(
            devices: devices,
            selectedUID: snapshot.selectedUID,
            selectedName: snapshot.selectedName,
            hasLoaded: true
        )
        refreshTask = nil
        if refreshRequested {
            refreshRequested = false
            refresh()
        }
    }
}
