import AndroidRelayCore
import AppKit
import AudioToolbox
import CoreAudio
import CoreGraphics
import Darwin
import Foundation

protocol MacLockPerforming: Sendable {
    func isSupported() async -> Bool
    func lock() async throws
    func lock(authorized: @escaping @Sendable () -> Bool) async throws
}

extension MacLockPerforming {
    func lock(authorized: @escaping @Sendable () -> Bool) async throws {
        guard authorized() else { throw MacControlErrorCode.stale }
        try await lock()
    }
}

protocol MacBrightnessControlling: Sendable {
    func brightness() async throws -> Double
    func setBrightness(_ value: Double) async throws -> Double
}

protocol MacVolumeControlling: Sendable {
    func state() async throws -> MacControlAudioState
    func setVolume(_ value: Double?, muted: Bool?) async throws -> MacControlAudioState
}

protocol MacMediaVolumeHardware: Sendable {
    func state(for device: MacMediaOutputDevice) async throws -> MacControlAudioState
    func capabilities(for device: MacMediaOutputDevice) async throws -> MacMediaVolumeCapabilities
    func setVolume(_ value: Double?, muted: Bool?, for device: MacMediaOutputDevice) async throws
        -> MacControlAudioState
}

struct MacMediaVolumeCapabilities: Equatable, Sendable {
    let canSetVolume: Bool
    let canSetMute: Bool
}

extension MacMediaVolumeHardware {
    func capabilities(for device: MacMediaOutputDevice) async throws -> MacMediaVolumeCapabilities {
        .init(canSetVolume: true, canSetMute: true)
    }
}

struct SystemMacControlHardware: MacControlHardware {
    func notifications(
        _ input: MacNotificationInput, owner: MacNotificationOwner, authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState {
        .init(
            macNotifications: try await services.notifications.controller.execute(
                input, owner: owner, authorized: authorized))
    }
    func releaseNotifications(route: String) async { await services.notifications.controller.release(route: route) }
    func mediaState(includeSystem: Bool, artwork: MacArtworkRequest? = nil, authorized: @escaping @Sendable () -> Bool)
        async throws -> MacControlState
    { try await services.media.snapshot(includeSystem: includeSystem, artwork: artwork, authorized: authorized) }
    func mediaCommand(
        _ input: MacMediaInput, includeSystem: Bool, artwork: MacArtworkRequest? = nil,
        authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState {
        try await services.media.command(input, includeSystem: includeSystem, artwork: artwork, authorized: authorized)
    }
    func trackpad(
        _ input: MacTrackpadInput, owner: MacTrackpadOwner, expiresAtEpochMilliseconds: Int64 = .max,
        authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState {
        try await services.trackpad.execute(
            input, owner: owner, expiresAtEpochMilliseconds: expiresAtEpochMilliseconds, authorized: authorized)
    }
    func releaseTrackpad(route: String) async { await services.trackpad.release(route: route) }
    private let services: MacControlServices
    private let locker: any MacLockPerforming
    private let brightnessController: any MacBrightnessControlling
    private let volumeController: any MacVolumeControlling
    private let outputs: MacRemoteOutputController
    private let finder: MacFinderController
    private let currentPermissions: @Sendable () async -> (accessibility: Bool?, screenRecording: Bool?)

    init(
        locker: any MacLockPerforming = NativeMacSessionLocker(),
        brightnessController: any MacBrightnessControlling = DisplayServicesMacBrightness(),
        volumeController: any MacVolumeControlling = CoreAudioMacVolume(),
        outputs: MacRemoteOutputController = .shared, finder: MacFinderController = .shared,
        services: MacControlServices = MacControlServices(),
        currentPermissions: @escaping @Sendable () async -> (accessibility: Bool?, screenRecording: Bool?) = {
            await MainActor.run {
                (
                    MacPermissionRequestOSAdapter.currentGrant(.macAccessibility),
                    MacPermissionRequestOSAdapter.currentGrant(.macScreenRecording)
                )
            }
        }
    ) {
        self.locker = locker
        self.brightnessController = brightnessController
        self.volumeController = volumeController
        self.outputs = outputs
        self.finder = finder
        self.services = services
        self.currentPermissions = currentPermissions
    }

    func lockSupported() async -> Bool { await locker.isSupported() }
    func lock() async throws { try await locker.lock() }
    func lock(authorized: @escaping @Sendable () -> Bool) async throws { try await locker.lock(authorized: authorized) }
    func brightness() async throws -> Double { try await brightnessController.brightness() }
    func setBrightness(_ value: Double) async throws -> Double {
        try await brightnessController.setBrightness(value)
    }
    func audioState() async throws -> MacControlAudioState { try await volumeController.state() }
    func selectedOutput() async -> String? { await outputs.selected() }
    func setVolume(_ value: Double?, muted: Bool?) async throws -> MacControlAudioState {
        try await volumeController.setVolume(value, muted: muted)
    }
    func remoteCapabilities() async -> MacControlState {
        let state = await finder.state(principal: "")
        let trackpad = await services.trackpad.capability()
        let permissions = await currentPermissions()
        return .init(
            audioOutputSupported: true, findMacSupported: state.findMacSupported,
            findMacEnabled: state.findMacEnabled, findMacActive: state.findMacActive, findMacToken: state.findMacToken,
            trackpadSupported: trackpad.trackpadSupported, trackpadError: trackpad.trackpadError,
            accessibilityGranted: permissions.accessibility, screenRecordingGranted: permissions.screenRecording)
    }
    func remoteCapabilities(pairedPrincipal: String) async -> MacControlState {
        let state = await finder.state(principal: pairedPrincipal)
        let trackpad = await services.trackpad.capability()
        let permissions = await currentPermissions()
        return .init(
            audioOutputSupported: true, findMacSupported: state.findMacSupported,
            findMacEnabled: state.findMacEnabled, findMacActive: state.findMacActive, findMacToken: state.findMacToken,
            findReport: state.findReport,
            trackpadSupported: trackpad.trackpadSupported, trackpadError: trackpad.trackpadError,
            accessibilityGranted: permissions.accessibility, screenRecordingGranted: permissions.screenRecording)
    }
    func findMac(pairedPrincipal: String, session: String, token: String) async throws -> MacControlState {
        try await finder.start(principal: pairedPrincipal, session: session, token: token)
    }
    func findMac(pairedPrincipal: String, session: String, token: String, authorized: @escaping @Sendable () -> Bool)
        async throws -> MacControlState
    {
        try await finder.start(principal: pairedPrincipal, session: session, token: token, authorized: authorized)
    }
    func findChanges(principal: String) async -> AsyncStream<MacControlState> {
        await finder.changes(principal: principal)
    }
    func findSound(
        _ input: MacFindInput, principal: String, session: String, token: String?,
        authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState {
        guard authorized() else { throw MacControlErrorCode.stale }
        if input.startsFind, let token {
            return try await finder.start(
                principal: principal, session: session, token: token, input: input, authorized: authorized)
        }
        guard MacFindPreferences.enabled() else { throw MacControlHardwareError.permissionDenied }
        return try await finder.sound(input, principal: principal, authorized: authorized)
    }
    func stopFindMac(pairedPrincipal: String, session: String, token: String) async throws -> MacControlState {
        await finder.stop(principal: pairedPrincipal, session: session, token: token)
    }
    func audioOutputs() async throws -> MacControlState { try await outputs.snapshot() }
    func setAudioOutput(id: String, revision: String) async throws -> MacControlState {
        try await outputs.select(id: id, revision: revision)
    }
    func setAudioOutput(id: String, revision: String, authorized: @escaping @Sendable () -> Bool) async throws
        -> MacControlState
    {
        try await outputs.select(id: id, revision: revision, authorized: authorized)
    }
    func findMac(session: String, token: String) async throws -> MacControlState {
        throw MacControlHardwareError.permissionDenied
    }
    func stopFindMac(session: String, token: String) async throws -> MacControlState {
        throw MacControlHardwareError.permissionDenied
    }

}

private typealias SACLockScreenImmediate = @convention(c) () -> Void

private final class LoginLockSymbols: @unchecked Sendable {
    static let shared = LoginLockSymbols()
    let lockScreen: SACLockScreenImmediate
    private init?() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_LAZY | RTLD_LOCAL),
            let symbol = dlsym(handle, "SACLockScreenImmediate")
        else { return nil }
        lockScreen = unsafeBitCast(symbol, to: SACLockScreenImmediate.self)
    }
}

struct NativeMacSessionLocker: MacLockPerforming {
    private let action: (@MainActor @Sendable () throws -> Void)?
    private let isLocked: @Sendable () async -> Bool

    init() {
        if let symbols = LoginLockSymbols.shared {
            action = { symbols.lockScreen() }
        } else {
            action = nil
        }
        isLocked = {
            await MainActor.run {
                guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
                return (session["CGSSessionScreenIsLocked"] as? Bool) == true
            }
        }
    }

    init(action: (@MainActor @Sendable () throws -> Void)?, isLocked: @escaping @Sendable () async -> Bool) {
        self.action = action
        self.isLocked = isLocked
    }

    func isSupported() async -> Bool { action != nil }

    func lock() async throws {
        try await lock(authorized: { true })
    }

    func lock(authorized: @escaping @Sendable () -> Bool) async throws {
        guard let action else { throw MacControlHardwareError.unsupported }
        try Task.checkCancellation()
        try await MainActor.run {
            try Task.checkCancellation()
            guard authorized() else { throw MacControlErrorCode.stale }
            try action()
        }
        for _ in 0..<20 {
            try Task.checkCancellation()
            if await isLocked() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw MacControlHardwareError.executionFailed
    }
}

private typealias DisplayServicesGetBrightness =
    @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
private typealias DisplayServicesSetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32

private final class DisplayServicesSymbols: @unchecked Sendable {
    let getBrightness: DisplayServicesGetBrightness
    let setBrightness: DisplayServicesSetBrightness

    init?() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL),
            let getSymbol = dlsym(handle, "DisplayServicesGetBrightness"),
            let setSymbol = dlsym(handle, "DisplayServicesSetBrightness")
        else { return nil }
        getBrightness = unsafeBitCast(getSymbol, to: DisplayServicesGetBrightness.self)
        setBrightness = unsafeBitCast(setSymbol, to: DisplayServicesSetBrightness.self)
    }
}

struct DisplayServicesMacBrightness: MacBrightnessControlling {
    private let symbols: DisplayServicesSymbols?

    init() {
        symbols = DisplayServicesSymbols()
    }

    fileprivate init(symbols: DisplayServicesSymbols?) {
        self.symbols = symbols
    }

    func brightness() async throws -> Double {
        let display = try Self.internalDisplay()
        guard let symbols else { throw MacControlHardwareError.unsupported }
        var value: Float = 0
        guard symbols.getBrightness(display, &value) == 0, value.isFinite else {
            throw MacControlHardwareError.unsupported
        }
        return Double(value)
    }

    func setBrightness(_ value: Double) async throws -> Double {
        guard let bounded = MacControlContract.clampedUnit(value) else {
            throw MacControlHardwareError.executionFailed
        }
        let display = try Self.internalDisplay()
        guard let symbols else { throw MacControlHardwareError.unsupported }
        guard symbols.setBrightness(display, Float(bounded)) == 0 else {
            throw MacControlHardwareError.permissionDenied
        }
        var actual: Float = 0
        guard symbols.getBrightness(display, &actual) == 0, actual.isFinite else {
            throw MacControlHardwareError.executionFailed
        }
        return Double(actual)
    }

    private static func internalDisplay() throws -> CGDirectDisplayID {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            throw MacControlHardwareError.noInternalDisplay
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success,
            let display = displays.prefix(Int(count)).first(where: { CGDisplayIsBuiltin($0) != 0 })
        else { throw MacControlHardwareError.noInternalDisplay }
        return display
    }
}

struct CoreAudioMacVolume: MacVolumeControlling, MacMediaVolumeHardware {
    func state() async throws -> MacControlAudioState {
        try Self.read(Self.defaultOutputDevice())
    }

    func setVolume(_ value: Double?, muted: Bool?) async throws -> MacControlAudioState {
        let device = try Self.defaultOutputDevice()
        return try Self.write(value, muted: muted, device: device)
    }

    func state(for device: MacMediaOutputDevice) async throws -> MacControlAudioState {
        try Self.validate(device)
        return try Self.read(device.objectID)
    }

    func capabilities(for device: MacMediaOutputDevice) async throws -> MacMediaVolumeCapabilities {
        try Self.validate(device)
        return Self.capabilities(device.objectID)
    }

    func setVolume(_ value: Double?, muted: Bool?, for device: MacMediaOutputDevice) async throws
        -> MacControlAudioState
    {
        try Self.validate(device)
        return try Self.write(value, muted: muted, device: device.objectID)
    }

    private static func validate(_ device: MacMediaOutputDevice) throws {
        guard try defaultOutputDevice() == device.objectID else { throw MacMediaOutputFailure.deviceGone }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var uid: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let result = withUnsafeMutablePointer(to: &uid) {
            AudioObjectGetPropertyData(device.objectID, &address, 0, nil, &size, $0)
        }
        guard result == noErr, let uid, uid as String == device.id else { throw MacMediaOutputFailure.deviceGone }
    }

    private static func read(_ device: AudioDeviceID) throws -> MacControlAudioState {
        let uid = try? CoreAudioMediaOutputHardware.text(device, kAudioDevicePropertyDeviceUID)
        return .init(
            volume: Double(try readVolume(device)), muted: try readMuteIfAvailable(device),
            selectedOutputID: uid.map(MacRemoteOutputController.opaque))
    }

    private static func write(_ value: Double?, muted: Bool?, device: AudioDeviceID) throws -> MacControlAudioState {
        let capabilities = Self.capabilities(device)
        guard (value == nil || capabilities.canSetVolume),
            (muted == nil || capabilities.canSetMute)
        else { throw MacControlHardwareError.unsupported }
        _ = try readVolume(device)
        if let value {
            guard let bounded = MacControlContract.clampedUnit(value) else {
                throw MacControlHardwareError.executionFailed
            }
            var next = Float32(bounded)
            var address = Self.volumeAddress
            guard
                AudioObjectSetPropertyData(
                    device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &next) == noErr
            else { throw MacControlHardwareError.unsupported }
        }
        if let muted {
            var address = Self.muteAddress
            var next: UInt32 = muted ? 1 : 0
            guard
                AudioObjectSetPropertyData(
                    device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &next) == noErr
            else { throw MacControlHardwareError.unsupported }
        }
        return try Self.read(device)
    }

    private static func capabilities(_ device: AudioDeviceID) -> MacMediaVolumeCapabilities {
        .init(
            canSetVolume: isSettable(device, address: volumeAddress),
            canSetMute: isSettable(device, address: muteAddress))
    }

    private static func isSettable(_ device: AudioDeviceID, address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable = DarwinBoolean(false)
        return AudioObjectHasProperty(device, &address)
            && AudioObjectIsPropertySettable(device, &address, &settable) == noErr
            && settable.boolValue
    }

    static var volumeAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
    }

    static var muteAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
    }

    private static func defaultOutputDevice() throws -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
            device != kAudioObjectUnknown
        else { throw MacControlHardwareError.noAudioDevice }
        return device
    }

    static func readVolume(_ device: AudioDeviceID) throws -> Float32 {
        var address = volumeAddress
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectHasProperty(device, &address),
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
            value.isFinite
        else { throw MacControlHardwareError.unsupported }
        return value
    }

    static func readMuteIfAvailable(_ device: AudioDeviceID) throws -> Bool? {
        var address = muteAddress
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else {
            throw MacControlHardwareError.executionFailed
        }
        return value != 0
    }
}
