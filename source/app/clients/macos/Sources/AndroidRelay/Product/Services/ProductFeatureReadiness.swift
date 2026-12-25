import AndroidRelayCore

extension ProductStatus {
    var notificationAccessGranted: Bool? {
        switch notificationListenerHealth {
        case .accessDenied: false
        case .connected, .recovering: true
        case .disconnected, .disabled, .readFailed, nil:
            notificationsReady ? true : featureAccess?[ProductFeature.notifications.rawValue]
        }
    }

    func screenAccess(viewOnly: Bool, standalone: Bool, localADB: Bool, gateway: Bool, projectionSupported: Bool)
        -> Bool?
    {
        if viewOnly {
            guard !standalone, gateway, projectionSupported else { return false }
            if let projection = featureAccess?["screenProjection"] { return projection }
            return phoneAdbReady == false || featureAccess?["screen"] == false ? featureAccess?["screen"] : nil
        }
        if localADB { return true }
        guard !standalone, gateway else { return false }
        return phoneAdbReady
    }

    func accessGranted(_ feature: ProductFeature) -> Bool? {
        if feature == .notifications { return notificationAccessGranted }
        if feature == .clipboard && isPrimaryMac == false { return false }
        if let reported = featureAccess?[feature.rawValue] { return reported }
        switch feature {
        case .messages: return messagesReady && sendReady ? callCapabilities?.observe : false
        case .calls:
            guard callsReady else { return false }
            return callCapabilities.map { $0.history && $0.observe && $0.dial && $0.control && $0.headset }
        case .photos: return photosReady
        case .screen: return featureAccess == nil ? phoneAdbReady : nil
        case .clipboard: return clipboardBackground?.captureState.map { $0 != .captureFailed }
        case .files, .notifications: return nil
        }
    }
}

struct ProductReadPermissions: Equatable {
    var subscriptions: Bool?
    var files: Bool?

    mutating func observeFiles(_ access: String) {
        switch access {
        case "folder", "all_files": files = true
        case "permission_required": files = false
        default: files = nil
        }
    }

    func access(for status: ProductStatus) -> [String: Bool] {
        var access = status.featureAccess ?? [:]
        if status.accessGranted(.messages) == nil { access["messages"] = subscriptions }
        if access["files"] == nil { access["files"] = files }
        return access
    }
}

extension ProductService {
    var readinessStatus: ProductStatus? {
        guard var value = status else { return nil }
        let standalone = preferences.effectiveDeveloperScreenMode == .wirelessADB
        let localADB =
            standalone
            ? connection.localRecoverySnapshot?.device.transport == .network : mirrorADBAvailability == .available
        let capabilities = session?.channel.negotiatedCapabilities
        var access = readPermissions.access(for: value)
        access["screen"] = value.screenAccess(
            viewOnly: viewOnlyProjection, standalone: standalone, localADB: localADB,
            gateway: screenRoute != nil && capabilities?.contains("helperGatewayV2") == true,
            projectionSupported: capabilities?.contains("compositedCaptureV1") == true
                && capabilities?.contains(RealtimeScreenSignal.capability) == true)
        value.featureAccess = access
        return value
    }
}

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
        if feature == .clipboard && status?.isPrimaryMac == false { return readiness }
        guard [.screen, .clipboard, .files].contains(feature), status?.policy[feature.rawValue] == true,
            readiness == .pending || readiness == .phonePermissionRequired
        else { return readiness }
        return .ready
    }

    static func state(
        _ feature: ProductFeature, macEnabled: Bool, connected: Bool, status: ProductStatus?,
        macNotificationsReady: Bool? = nil
    ) -> ProductFeatureSetupState {
        guard macEnabled else { return .macDisabled }
        guard connected, let status, status.connected else { return .disconnected }
        guard let phoneEnabled = status.policy[feature.rawValue] else { return .pending }
        guard phoneEnabled else { return .phoneDisabled }
        let access = status.accessGranted(feature)
        if access == false { return .phonePermissionRequired }
        if feature == .notifications {
            if macNotificationsReady == false { return .macPermissionRequired }
            return status.notificationsReady && macNotificationsReady == true ? .ready : .pending
        }
        return access == true ? .ready : .pending
    }
}
