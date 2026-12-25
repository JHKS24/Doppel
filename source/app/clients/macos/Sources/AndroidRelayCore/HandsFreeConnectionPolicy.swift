import Foundation

public struct HandsFreeConnectionPolicy: Equatable, Sendable {
    public enum CallState: CaseIterable, Sendable { case idle, ringing, active, unknown }
    public enum Reason: String, Sendable {
        case allowed, disabled, sharedHeadset = "shared_headset"
        case callInProgress = "call_in_progress", unknownCallState = "unknown_call_state"
        case failuresExhausted = "failures_exhausted"
        case unknownHeadsetState = "unknown_headset_state", noCall = "no_call"
    }
    public let allowConnect: Bool
    public let reason: Reason
    public let dropIdleConnection: Bool

    public static func normalizedAddress(_ address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().replacingOccurrences(of: "-", with: ":")
    }

    public static func evaluate(
        automaticEnabled: Bool, explicitRequest: Bool,
        callState: CallState, observationAge: TimeInterval, macAudioDevices: Set<String>,
        phoneAudioDevices: Set<String>?, automaticFailures: Int, ownsCallAudio: Bool,
        localAdapterAddress: String? = nil
    ) -> Self {
        let local = localAdapterAddress.map(normalizedAddress)
        let external = phoneAudioDevices.map { Set($0.map(normalizedAddress)).filter { $0 != local } }
        let shared = external.map { !$0.intersection(Set(macAudioDevices.map(normalizedAddress))).isEmpty } == true
        let drop = !ownsCallAudio || shared || !automaticEnabled
        let reason: Reason
        if !automaticEnabled || !explicitRequest {
            reason = .disabled
        } else if shared {
            reason = .sharedHeadset
        } else if external == nil {
            reason = .unknownHeadsetState
        } else if callState == .unknown {
            reason = .unknownCallState
        } else if callState == .idle {
            reason = .noCall
        } else {
            reason = .allowed
        }
        return Self(allowConnect: reason == .allowed, reason: reason, dropIdleConnection: drop)
    }
}
