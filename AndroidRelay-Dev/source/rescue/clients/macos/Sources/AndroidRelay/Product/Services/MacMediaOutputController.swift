import AndroidRelayCore
import Combine
import CoreAudio
import Foundation

struct MacMediaOutputDevice: Identifiable, Equatable, Sendable {
    let id: String
    let objectID: AudioDeviceID
    let name: String
}

struct MacMediaOutputSnapshot: Equatable, Sendable {
    let devices: [MacMediaOutputDevice]
    let selectedID: String?
}

enum MacMediaOutputFailure: Error, Equatable {
    case unavailable, deviceGone, notApplied
    var message: String {
        switch self {
        case .unavailable: L10n.render("출력 장치를 확인할 수 없어요. 시스템 설정에서 소리 출력을 확인해 주세요.")
        case .deviceGone: L10n.render("출력 장치가 연결 해제됐어요. 다시 연결하거나 다른 장치를 선택해 주세요.")
        case .notApplied: L10n.render("출력 장치를 변경하지 못했어요. 다른 장치를 선택하거나 다시 시도해 주세요.")
        }
    }
}

enum MacMediaVolumeFailure: Equatable {
    case unsupported, volumeUnsupported, muteUnsupported, unavailable, deviceChanged, notApplied
    var message: String {
        switch self {
        case .unsupported: L10n.render("이 출력 장치에서는 앱으로 음량과 음소거를 조절할 수 없어요. 장치의 버튼을 사용해 주세요.")
        case .volumeUnsupported: L10n.render("이 출력 장치에서는 앱으로 음량을 조절할 수 없어요. 장치의 버튼을 사용해 주세요.")
        case .muteUnsupported: L10n.render("음소거를 지원하지 않아요.")
        case .unavailable: L10n.render("Mac 음량을 확인하지 못했어요.")
        case .deviceChanged: L10n.render("Mac 출력 장치가 바뀌거나 연결 해제되어 음량 변경을 확인하지 못했어요.")
        case .notApplied: L10n.render("Mac 음량 변경을 확인하지 못했어요.")
        }
    }
}

protocol MacMediaOutputHardware: Sendable {
    func snapshot() async throws -> MacMediaOutputSnapshot
    func select(_ device: MacMediaOutputDevice) async throws -> MacMediaOutputSnapshot
    func select(_ device: MacMediaOutputDevice, authorized: @escaping @Sendable () -> Bool) async throws
        -> MacMediaOutputSnapshot
}

extension MacMediaOutputHardware {
    func select(_ device: MacMediaOutputDevice, authorized: @escaping @Sendable () -> Bool) async throws
        -> MacMediaOutputSnapshot
    {
        guard authorized() else { throw MacControlErrorCode.stale }
        return try await select(device)
    }
}

actor CoreAudioMediaOutputHardware: MacMediaOutputHardware {
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func integer(
        _ device: AudioObjectID, _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) throws -> UInt32 {
        var property = address(selector, scope: scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, &value) == noErr,
            size == MemoryLayout<UInt32>.size
        else { throw MacMediaOutputFailure.unavailable }
        return value
    }
    static func text(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
        var property = address(selector)
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(device, &property, 0, nil, &size, $0)
        }
        guard status == noErr, let value, !(value as String).isEmpty else { throw MacMediaOutputFailure.unavailable }
        return value as String
    }
    static func read() throws -> MacMediaOutputSnapshot {
        var property = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr,
            size <= 4_096, size.isMultiple(of: UInt32(MemoryLayout<AudioDeviceID>.size))
        else { throw MacMediaOutputFailure.unavailable }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        if size > 0 {
            let status = ids.withUnsafeMutableBytes {
                AudioObjectGetPropertyData(system, &property, 0, nil, &size, $0.baseAddress!)
            }
            guard status == noErr else { throw MacMediaOutputFailure.unavailable }
        }
        let selected = try integer(system, kAudioHardwarePropertyDefaultOutputDevice)
        var devices: [MacMediaOutputDevice] = []
        for id in ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size) where id != kAudioObjectUnknown {
            guard (try? integer(id, kAudioDevicePropertyDeviceIsAlive)) == 1,
                (try? integer(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, scope: kAudioDevicePropertyScopeOutput))
                    == 1,
                let uid = try? text(id, kAudioDevicePropertyDeviceUID),
                let name = try? text(id, kAudioObjectPropertyName)
            else { continue }
            devices.append(.init(id: uid, objectID: id, name: name))
        }
        devices.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return .init(devices: devices, selectedID: devices.first { $0.objectID == selected }?.id)
    }
    nonisolated func snapshot() async throws -> MacMediaOutputSnapshot {
        try await Task.detached(priority: .utility) { try Self.read() }.value
    }
    func select(_ device: MacMediaOutputDevice) throws -> MacMediaOutputSnapshot {
        try select(device, authorized: { true })
    }
    func select(_ device: MacMediaOutputDevice, authorized: @escaping @Sendable () -> Bool) throws
        -> MacMediaOutputSnapshot
    {
        let current = try Self.read()
        guard authorized() else { throw MacControlErrorCode.stale }
        guard current.devices.contains(where: { $0.id == device.id && $0.objectID == device.objectID }) else {
            throw MacMediaOutputFailure.deviceGone
        }
        if current.selectedID == device.id { return current }
        var property = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var settable = DarwinBoolean(false)
        var value = device.objectID
        guard AudioObjectIsPropertySettable(Self.system, &property, &settable) == noErr, settable.boolValue
        else { throw MacMediaOutputFailure.notApplied }
        guard authorized() else { throw MacControlErrorCode.stale }
        guard
            AudioObjectSetPropertyData(Self.system, &property, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &value)
                == noErr
        else { throw MacMediaOutputFailure.notApplied }
        let actual = try Self.read()
        guard actual.selectedID == device.id else { throw MacMediaOutputFailure.notApplied }
        return actual
    }
}

private final class MacMediaOutputMonitor: @unchecked Sendable {
    private let block: AudioObjectPropertyListenerBlock
    private var properties: [AudioObjectPropertyAddress] = []
    init(changed: @escaping @Sendable () -> Void) {
        block = { _, _ in changed() }
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var property = AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, .main, block)
                == noErr
            {
                properties.append(property)
            }
        }
    }
    deinit {
        for var property in properties {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, .main, block)
        }
    }
}

@MainActor final class MacMediaOutputController: ObservableObject {
    @Published private(set) var devices: [MacMediaOutputDevice] = []
    @Published private(set) var selectedID: String?
    @Published private(set) var isSelecting = false
    @Published private(set) var pendingSelection: MacMediaOutputDevice?
    @Published private(set) var failure: MacMediaOutputFailure?
    @Published private(set) var volumeState: MacControlAudioState?
    @Published private(set) var volumeCapabilities: MacMediaVolumeCapabilities?
    @Published private(set) var volumeFailure: MacMediaVolumeFailure?
    @Published private(set) var isChangingVolume = false
    private let hardware: any MacMediaOutputHardware
    private let volumeHardware: any MacMediaVolumeHardware
    private var monitor: MacMediaOutputMonitor?
    private var revision = 0
    private var refreshRevision = 0
    private var refreshAfterSelection = false
    private var refreshAfterVolume = false
    private var writingVolume: Double?
    private var pendingVolume: (value: Double?, muted: Bool?, device: MacMediaOutputDevice)?
    private var deadline: Task<Void, Never>?
    private var refreshCeilingTask: Task<Void, Never>?
    private var refreshUnblocked = false
    private typealias SelectionResult = (snapshot: MacMediaOutputSnapshot?, failure: MacMediaOutputFailure?)
    private var selectionWork: (revision: Int, task: Task<SelectionResult?, Never>)?
    private let confirmationTimeout: Duration
    private let selectionRefreshCeiling: Duration
    init(
        hardware: any MacMediaOutputHardware = CoreAudioMediaOutputHardware(), observeChanges: Bool = true,
        confirmationTimeout: Duration = .seconds(5), selectionRefreshCeiling: Duration = .seconds(10),
        volumeHardware: any MacMediaVolumeHardware = CoreAudioMacVolume()
    ) {
        self.hardware = hardware
        self.volumeHardware = volumeHardware
        self.confirmationTimeout = confirmationTimeout
        self.selectionRefreshCeiling = selectionRefreshCeiling
        if observeChanges {
            monitor = MacMediaOutputMonitor { [weak self] in Task { @MainActor in await self?.refresh() } }
        }
    }
    var selectedName: String? { devices.first { $0.id == selectedID }?.name }
    var canChangeVolume: Bool {
        volumeState != nil && volumeCapabilities?.canSetVolume == true && !isSelecting && selectionWork == nil
    }
    var shownVolume: Double? {
        (isChangingVolume ? pendingVolume?.value ?? writingVolume : nil) ?? volumeState?.volume
    }
    var canChangeMute: Bool {
        volumeState?.muted != nil && volumeCapabilities?.canSetMute == true && volumeControlsIdle
    }
    private var volumeControlsIdle: Bool {
        !isSelecting && selectionWork == nil && !isChangingVolume
    }
    var displayedID: String? { pendingSelection?.id ?? selectedID }
    var displayedName: String? { pendingSelection?.name ?? selectedName }
    func refresh() async {
        guard !isChangingVolume else {
            refreshAfterVolume = true
            return
        }
        guard selectionWork == nil || refreshUnblocked else {
            refreshAfterSelection = true
            return
        }
        refreshRevision += 1
        let expected = revision
        let readRevision = refreshRevision
        do {
            let snapshot = try await hardware.snapshot()
            guard expected == revision, readRevision == refreshRevision else { return }
            apply(snapshot)
            await readVolume(revision: expected, refresh: readRevision)
        } catch {
            guard expected == revision, readRevision == refreshRevision else { return }
            selectedID = nil
            failure = .unavailable
            volumeState = nil
            volumeCapabilities = nil
            volumeFailure = .unavailable
        }
    }
    func select(_ device: MacMediaOutputDevice) async {
        guard !isChangingVolume else {
            failure = .notApplied
            return
        }
        volumeState = nil
        volumeCapabilities = nil
        revision += 1
        isSelecting = true
        let expected = revision
        let pressedAt = ContinuousClock.now
        pendingSelection = device
        deadline?.cancel()
        deadline = Task { [weak self, confirmationTimeout] in
            do { try await Task.sleep(for: confirmationTimeout) } catch { return }
            guard let self, self.revision == expected, self.isSelecting else { return }
            self.revision += 1
            self.pendingSelection = nil
            self.isSelecting = false
            self.refreshAfterSelection = true
            self.showFailure(.notApplied)
            MediaControlTiming.record(action: "output", result: "timeout", pressedAt: pressedAt, now: .now)
        }
        let predecessor = selectionWork?.task
        if predecessor == nil {
            refreshUnblocked = false
            refreshCeilingTask = Task { [weak self, selectionRefreshCeiling] in
                do { try await Task.sleep(for: selectionRefreshCeiling) } catch { return }
                guard let self else { return }
                self.refreshUnblocked = true
                await self.refresh()
            }
        }
        let work = Task { [weak self, hardware] () -> SelectionResult? in
            _ = await predecessor?.value
            guard let self, self.revision == expected else { return nil }
            do {
                let actual = try await hardware.select(device)
                return (actual, actual.selectedID == device.id ? nil : .notApplied)
            } catch {
                let reason = error as? MacMediaOutputFailure ?? .notApplied
                return (try? await hardware.snapshot(), reason)
            }
        }
        selectionWork = (expected, work)
        let result = await work.value
        if selectionWork?.revision == expected {
            selectionWork = nil
            refreshCeilingTask?.cancel()
            refreshCeilingTask = nil
            refreshUnblocked = false
        }
        if revision == expected, let result {
            if let actual = result.snapshot { apply(actual) } else { selectedID = nil }
            failure = result.failure
            deadline?.cancel()
            deadline = nil
            pendingSelection = nil
            isSelecting = false
            await readVolume(revision: expected, refresh: refreshRevision)
            MediaControlTiming.record(
                action: "output", result: failure == nil ? "confirmed" : "refused",
                pressedAt: pressedAt, now: .now)
        } else {
            refreshAfterSelection = true
        }
        if selectionWork == nil, refreshAfterSelection {
            refreshAfterSelection = false
            await refresh()
        }
    }
    private func apply(_ snapshot: MacMediaOutputSnapshot) {
        if devices != snapshot.devices || selectedID != snapshot.selectedID { failure = nil }
        if selectedDevice != snapshot.devices.first(where: { $0.id == snapshot.selectedID }) {
            volumeState = nil
            volumeCapabilities = nil
            volumeFailure = nil
        }
        devices = snapshot.devices
        selectedID = snapshot.devices.contains { $0.id == snapshot.selectedID } ? snapshot.selectedID : nil
    }
    private func showFailure(_ reason: MacMediaOutputFailure) { failure = reason }
    func dismissFailure() { failure = nil }

    private var selectedDevice: MacMediaOutputDevice? { devices.first { $0.id == selectedID } }
    private var unsupportedVolumeFailure: MacMediaVolumeFailure? {
        guard let volumeCapabilities, volumeState != nil else { return nil }
        let volume = volumeCapabilities.canSetVolume
        let mute = volumeCapabilities.canSetMute && volumeState?.muted != nil
        if !volume && !mute { return .unsupported }
        if !volume { return .volumeUnsupported }
        if !mute { return .muteUnsupported }
        return nil
    }
    private func readVolume(revision expected: Int, refresh expectedRefresh: Int) async {
        guard let device = selectedDevice else {
            volumeState = nil
            volumeCapabilities = nil
            return
        }
        do {
            let state = try await volumeHardware.state(for: device)
            let capabilities = try await volumeHardware.capabilities(for: device)
            guard revision == expected, refreshRevision == expectedRefresh, selectedDevice == device else { return }
            volumeState = state
            volumeCapabilities = capabilities
            if unsupportedVolumeFailure == .unsupported {
                volumeFailure = .unsupported
            } else if volumeFailure == .unsupported || volumeFailure == .volumeUnsupported
                || volumeFailure == .muteUnsupported || volumeFailure == .unavailable || volumeFailure == .deviceChanged
            {
                volumeFailure = nil
            }
        } catch {
            guard revision == expected, refreshRevision == expectedRefresh, selectedDevice == device else { return }
            volumeState = nil
            volumeCapabilities = nil
            volumeFailure = Self.volumeFailure(for: error)
        }
    }

    func setVolume(_ value: Double? = nil, muted: Bool? = nil, for expectedDevice: MacMediaOutputDevice? = nil) async {
        guard !isSelecting, selectionWork == nil, let device = selectedDevice else { return }
        guard expectedDevice == nil || expectedDevice == device else {
            volumeFailure = .deviceChanged
            return
        }
        guard value == nil || (value!.isFinite && (0...1).contains(value!)) else {
            volumeFailure = .notApplied
            return
        }
        guard (value == nil || volumeCapabilities?.canSetVolume == true),
            (muted == nil || (volumeCapabilities?.canSetMute == true && volumeState?.muted != nil))
        else {
            volumeFailure = unsupportedVolumeFailure ?? .unsupported
            return
        }
        if isChangingVolume {
            pendingVolume = (value ?? pendingVolume?.value, muted ?? pendingVolume?.muted, device)
            return
        }
        revision += 1
        let expected = revision
        isChangingVolume = true
        writingVolume = value
        defer {
            isChangingVolume = false
            let pending = pendingVolume
            let refreshNeeded = refreshAfterVolume
            pendingVolume = nil
            if pending != nil || refreshNeeded {
                Task { [weak self] in
                    guard let self else { return }
                    if revision == expected, let pending {
                        await setVolume(pending.value, muted: pending.muted, for: pending.device)
                    }
                    guard refreshAfterVolume, !isChangingVolume else { return }
                    refreshAfterVolume = false
                    await refresh()
                }
            }
        }
        let previousVolume = volumeState?.volume
        var errorReason: MacMediaVolumeFailure?
        do { _ = try await volumeHardware.setVolume(value, muted: muted, for: device) } catch {
            errorReason = Self.volumeFailure(for: error)
        }
        do {
            let actual = try await hardware.snapshot()
            guard revision == expected else { return }
            apply(actual)
            guard selectedDevice == device else {
                volumeFailure = .deviceChanged
                await readVolume(revision: expected, refresh: refreshRevision)
                return
            }
            let state = try await volumeHardware.state(for: device)
            let capabilities = try await volumeHardware.capabilities(for: device)
            guard revision == expected, selectedDevice == device else { return }
            volumeState = state
            volumeCapabilities = capabilities
            let volumeConfirmed =
                value.map { target in
                    let distance = abs(state.volume - target)
                    return distance <= 0.005
                        || (distance <= 0.03125
                            && previousVolume.map {
                                state.volume != $0 && distance < abs($0 - target)
                            } == true)
                } ?? true
            let confirmed = volumeConfirmed && (muted == nil || state.muted == muted)
            volumeFailure = errorReason ?? (confirmed ? nil : .notApplied)
        } catch {
            guard revision == expected else { return }
            volumeState = nil
            volumeCapabilities = nil
            volumeFailure = errorReason ?? Self.volumeFailure(for: error)
        }
    }

    private static func volumeFailure(for error: Error) -> MacMediaVolumeFailure {
        if case MacControlHardwareError.unsupported = error { return .unsupported }
        if case MacMediaOutputFailure.deviceGone = error { return .deviceChanged }
        return .unavailable
    }
}
