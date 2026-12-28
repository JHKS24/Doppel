import AndroidRelayCore
import CryptoKit
import Foundation

actor MacRemoteOutputController {
    static let shared = MacRemoteOutputController()
    private let hardware: any MacMediaOutputHardware
    private let volumeHardware: any MacMediaVolumeHardware
    static let everyOutputPhoneVersion: Int64 = 305
    private var takesEveryOutput: @Sendable () async -> Bool
    init(
        hardware: any MacMediaOutputHardware = CoreAudioMediaOutputHardware(),
        volumeHardware: any MacMediaVolumeHardware = CoreAudioMacVolume(),
        takesEveryOutput: @escaping @Sendable () async -> Bool = { false }
    ) {
        self.hardware = hardware
        self.volumeHardware = volumeHardware
        self.takesEveryOutput = takesEveryOutput
    }
    func setTakesEveryOutput(_ value: @escaping @Sendable () async -> Bool) { takesEveryOutput = value }
    func selected() async -> String? { try? await hardware.snapshot().selectedID.map(Self.opaque) }
    func snapshot() async throws -> MacControlState {
        let current = try await hardware.snapshot()
        return try Self.wire(current, every: await takesEveryOutput())
    }
    func select(id: String, revision _: String, authorized: @escaping @Sendable () -> Bool = { true }) async throws
        -> MacControlState
    {
        guard authorized() else { throw MacControlErrorCode.stale }
        let current = try await hardware.snapshot()
        guard authorized() else { throw MacControlErrorCode.stale }
        guard let target = current.devices.first(where: { Self.opaque($0.id) == id }) else {
            throw MacControlHardwareError.noAudioDevice
        }
        do {
            let actual = try await hardware.select(target, authorized: authorized)
            guard actual.selectedID == target.id else { throw MacControlHardwareError.executionFailed }
            let audio: MacControlAudioState?
            let audioError: MacControlErrorCode?
            do {
                audio = try await volumeHardware.state(for: target)
                audioError = nil
            } catch {
                audio = nil
                audioError =
                    error as? MacControlErrorCode
                    ?? (error as? MacControlHardwareError == .unsupported ? .unsupported : .executionFailed)
            }
            return try Self.wire(actual, every: await takesEveryOutput(), audio: audio, audioError: audioError)
        } catch MacMediaOutputFailure.deviceGone {
            throw MacControlHardwareError.noAudioDevice
        } catch MacMediaOutputFailure.notApplied { throw MacControlHardwareError.executionFailed }
    }
    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    static func opaque(_ uid: String) -> String { String(digest(Data(uid.utf8)).prefix(32)) }
    private static func boundedName(_ value: String) -> String {
        var result = ""
        for scalar in value.unicodeScalars {
            if result.utf8.count + String(scalar).utf8.count > 96 { break }
            result.unicodeScalars.append(scalar)
        }
        return result.isEmpty ? "Mac" : result
    }
    private static func wire(
        _ snapshot: MacMediaOutputSnapshot, every: Bool, audio: MacControlAudioState? = nil,
        audioError: MacControlErrorCode? = nil
    ) throws -> MacControlState {
        guard Set(snapshot.devices.map(\.id)).count == snapshot.devices.count else {
            throw MacControlHardwareError.executionFailed
        }
        let selected = snapshot.devices.first { $0.id == snapshot.selectedID }
        var rows = snapshot.devices.filter { $0.id != selected?.id }
        if let selected { rows.insert(selected, at: 0) }
        if !every { rows = Array(rows.prefix(16)) }
        let revision = digest(Data(UUID().uuidString.utf8))
        func state() -> MacControlState {
            MacControlState(
                volume: audio?.volume, muted: audio?.muted, volumeError: audioError,
                audioOutputSupported: true,
                audioOutputs: rows.map { .init(id: opaque($0.id), name: boundedName($0.name)) },
                selectedOutputID: selected.map { opaque($0.id) }, outputRevision: revision)
        }
        while rows.count > (selected == nil ? 0 : 1), try JSONEncoder().encode(state()).count > 2_600 {
            rows.removeLast()
        }
        let value = state()
        try value.validate()
        return value
    }
}
