import AndroidRelayCore
import Foundation

struct IndependentVideoBudget: Equatable, Sendable {
    let maxSize: Int, framesPerSecond: Int, bitRate: Int
    let frameTTLMilliseconds: UInt64, recoveryIntervalMilliseconds: UInt64
    let maximumInFlight: UInt32, decoderWindow: Int
    var adaptationFixed = false
    var adaptationBitrateOnly = false
    var adaptationResolution = false
    static let local = Self(
        maxSize: 1920, framesPerSecond: 60, bitRate: 12_000_000,
        frameTTLMilliseconds: 250, recoveryIntervalMilliseconds: 250, maximumInFlight: 4,
        decoderWindow: 12, adaptationBitrateOnly: true, adaptationResolution: true)
    static let constrained = Self(
        maxSize: 1920, framesPerSecond: 60, bitRate: 8_000_000,
        frameTTLMilliseconds: 1500, recoveryIntervalMilliseconds: 250, maximumInFlight: 4,
        decoderWindow: 32, adaptationBitrateOnly: true, adaptationResolution: true)
    static let internetUDP = Self(
        maxSize: 1920, framesPerSecond: 60, bitRate: 8_000_000,
        frameTTLMilliseconds: 1500, recoveryIntervalMilliseconds: 250, maximumInFlight: 4,
        decoderWindow: 32, adaptationBitrateOnly: true, adaptationResolution: true)
    var initialBitrate: Int {
        adaptationBitrateOnly && !adaptationFixed ? min(bitRate, 4_500_000) : bitRate
    }
    var adaptsToNetwork: Bool { true }
    var minimumAdaptiveBitrate: Int? {
        return adaptationBitrateOnly && !adaptationFixed ? 250_000 : nil
    }
    static func initial(path: GatewayPhysicalPath?) -> Self {
        switch path {
        case .localC2, .localNetworkC2: .local
        case .directUDP, .relayedUDP, .publicRelay, .localRelay: .internetUDP
        default: .constrained
        }
    }
}
