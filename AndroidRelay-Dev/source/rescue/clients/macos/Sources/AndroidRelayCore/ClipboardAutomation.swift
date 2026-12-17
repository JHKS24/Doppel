import Foundation

public struct ClipboardDirectionGate: Sendable {
    public let featureEnabled: Bool
    public let automaticEnabled: Bool
    public let macToPhoneEnabled: Bool
    public let phoneToMacEnabled: Bool

    public init(policy: ProductPolicy) {
        featureEnabled = policy.permits(.clipboard)
        automaticEnabled = policy.automaticClipboard
        macToPhoneEnabled = policy.clipboardMacToPhone
        phoneToMacEnabled = policy.clipboardPhoneToMac
    }

    public func permits(_ direction: ClipboardDirection) -> Bool {
        guard featureEnabled, automaticEnabled else { return false }
        return switch direction {
        case .macToPhone: macToPhoneEnabled
        case .phoneToMac: phoneToMacEnabled
        }
    }
}

public struct ClipboardAutomationGate: Sendable {
    private var observedChangeCount: Int?

    public init() {}

    public mutating func recordExternalChange(changeCount: Int) {
        observedChangeCount = changeCount
    }

    public mutating func observe(
        changeCount: Int,
        text: String?,
        enabled: Bool,
        connected: Bool
    ) -> String? {
        guard let previous = observedChangeCount else {
            observedChangeCount = changeCount
            return nil
        }
        guard changeCount != previous else { return nil }
        observedChangeCount = changeCount
        guard enabled, let text, !text.isEmpty else { return nil }
        return text
    }
}
