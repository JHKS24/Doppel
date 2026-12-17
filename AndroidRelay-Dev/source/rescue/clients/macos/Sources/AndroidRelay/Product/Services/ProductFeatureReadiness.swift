import AndroidRelayCore

enum ProductFeatureSetupState: Equatable {
    case ready, macDisabled, phoneDisabled, phonePermissionRequired, macPermissionRequired, pending, disconnected
}

enum ProductFeatureReadiness {
    static func setupState(
        _ feature: ProductFeature, macEnabled: Bool, connected: Bool, status: ProductStatus?,
        macNotificationsReady: Bool? = nil
    ) -> ProductFeatureSetupState {
        let readiness = state(
            feature, macEnabled: macEnabled, connected: connected, status: status,
            macNotificationsReady: macNotificationsReady)
        if (feature == .screen || feature == .clipboard), readiness == .pending { return .ready }
        return readiness
    }

    static func state(
        _ feature: ProductFeature, macEnabled: Bool, connected: Bool, status: ProductStatus?,
        macNotificationsReady: Bool? = nil
    ) -> ProductFeatureSetupState {
        guard macEnabled else { return .macDisabled }
        guard connected, let status, status.connected else { return .disconnected }
        guard status.policy[feature.rawValue] == true else { return .phoneDisabled }
        switch feature {
        case .notifications:
            guard status.notificationsReady else { return .phonePermissionRequired }
            guard let macNotificationsReady else { return .pending }
            return macNotificationsReady ? .ready : .macPermissionRequired
        case .messages: return status.messagesReady && status.sendReady ? .ready : .phonePermissionRequired
        case .calls:
            guard status.callsReady, status.contactsReady else { return .phonePermissionRequired }
            guard let capabilities = status.callCapabilities else { return .pending }
            return capabilities.history && capabilities.observe && capabilities.dial && capabilities.control
                ? .ready : .phonePermissionRequired
        case .photos:
            guard let ready = status.photosReady else { return .pending }
            return ready ? .ready : .phonePermissionRequired
        case .screen: return status.phoneAdbReady == true ? .ready : .pending
        case .clipboard: return status.clipboardBackground?.active == true ? .ready : .pending
        case .files: return .ready
        }
    }
}
