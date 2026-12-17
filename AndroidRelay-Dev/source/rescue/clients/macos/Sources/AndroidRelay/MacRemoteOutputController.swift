import AndroidRelayCore
import CryptoKit
import Foundation

actor MacRemoteOutputController {
    static let shared = MacRemoteOutputController()
    private let hardware: any MacMediaOutputHardware
    private let volumeHardware: any MacMediaVolumeHardware
    init(
        hardware: any MacMediaOutputHardware = CoreAudioMediaOutputHardware(),
        volumeHardware: any MacMediaVolumeHardware = CoreAudioMacVolume()
    ) {
        self.hardware = hardware
        self.volumeHardware = volumeHardware
    }
    func snapshot() async throws -> MacControlState { try Self.wire(try await hardware.snapshot()) }
    func select(id: String, revision: String, authorized: @escaping @Sendable () -> Bool = { true }) async throws
        -> MacControlState
    {
        guard authorized() else { throw MacControlErrorCode.stale }
        let current = try await hardware.snapshot()
        guard authorized() else { throw MacControlErrorCode.stale }
        guard try Self.revision(current) == revision else { throw MacControlErrorCode.stale }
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
            return try Self.wire(actual, audio: audio, audioError: audioError)
        } catch MacMediaOutputFailure.deviceGone {
            throw MacControlHardwareError.noAudioDevice
        } catch MacMediaOutputFailure.notApplied { throw MacControlHardwareError.executionFailed }
    }
    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    private static func opaque(_ uid: String) -> String { String(digest(Data(uid.utf8)).prefix(32)) }
    private static func revision(_ snapshot: MacMediaOutputSnapshot) throws -> String {
        let entries = snapshot.devices.sorted { $0.id < $1.id }.map { [$0.id, String($0.objectID), $0.name] }
        return digest(
            try JSONSerialization.data(
                withJSONObject: ["devices": entries, "selected": snapshot.selectedID ?? ""], options: [.sortedKeys]))
    }
    private static func boundedName(_ value: String) -> String {
        var result = ""
        for scalar in value.unicodeScalars {
            if result.utf8.count + String(scalar).utf8.count > 96 { break }
            result.unicodeScalars.append(scalar)
        }
        return result.isEmpty ? "Mac" : result
    }
    private static func wire(
        _ snapshot: MacMediaOutputSnapshot, audio: MacControlAudioState? = nil,
        audioError: MacControlErrorCode? = nil
    ) throws -> MacControlState {
        guard Set(snapshot.devices.map(\.id)).count == snapshot.devices.count else {
            throw MacControlHardwareError.executionFailed
        }
        let selected = snapshot.devices.first { $0.id == snapshot.selectedID }
        var rows = Array(snapshot.devices.filter { $0.id != selected?.id }.prefix(selected == nil ? 16 : 15))
        if let selected { rows.insert(selected, at: 0) }
        let revision = try revision(snapshot)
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
