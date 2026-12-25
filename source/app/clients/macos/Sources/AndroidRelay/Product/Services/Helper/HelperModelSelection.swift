import AndroidRelayCore

struct HelperDefaultModelSelection: Sendable, Equatable {
    let model: String
    let effort: String
    let account: HelperBilling?
}

struct HelperModelAccount: Sendable, Equatable {
    let route: HelperBilling
    let reason: HelperError?
    var usable: Bool { reason == nil }
}
