import AndroidRelayCore

extension ProductStatus {
    var dialAccessGranted: Bool? { callCapabilities?.dial }
    var nearbyAccessGranted: Bool? { callCapabilities?.headset ?? (bluetoothAudio?.available == true ? true : nil) }
    var callHistoryAccessGranted: Bool { callsReady && callCapabilities?.history != false }
}

extension ProductService {
    var needsCallHistoryPermission: Bool { isConnected && status?.callHistoryAccessGranted == false }
}

enum SettingsPhonePermissionState: Equatable {
    case allowed, needsReview, unknown, disconnected
    init(connected: Bool, available: Bool?) {
        guard connected else {
            self = .disconnected
            return
        }
        switch available {
        case true: self = .allowed
        case false: self = .needsReview
        case nil: self = .unknown
        }
    }
    var featureState: RelayFeatureState {
        switch self {
        case .allowed: .allowed
        case .needsReview: .needed
        case .unknown: .unchecked
        case .disconnected: .afterConnection
        }
    }

    func dialAvailability(mac: Bool, phone: V4FeatureLine.Phone) -> RelayFeatureState {
        if self == .disconnected { return featureState }
        if !mac || phone == .off { return .off }
        if phone == .unknown { return .unchecked }
        return self == .allowed ? .ready : featureState
    }

    func asksForPermission(phone: V4FeatureLine.Phone) -> Bool {
        self == .needsReview || (self == .unknown && phone != .off)
    }
}
