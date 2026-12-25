import AndroidRelayCore
import Foundation

extension ProductRoot {
    func setAutomaticContentSync(_ value: Bool) { setContentSync(.automaticContentSync, value: value) }
    func setAllowCellularContentSync(_ value: Bool) { setContentSync(.allowCellularContentSync, value: value) }
    func setAllowMeteredContentSync(_ value: Bool) { setContentSync(.allowMeteredContentSync, value: value) }
    private func setContentSync(_ field: ContentSyncField, value: Bool) {
        guard preferences.isAuthority, preferences.loadState != .invalid else { return }
        switch field {
        case .automaticContentSync: preferences.setAutomaticContentSync(value)
        case .allowCellularContentSync: preferences.setAllowCellularContentSync(value)
        case .allowMeteredContentSync: preferences.setAllowMeteredContentSync(value)
        }
        if let paired = pairings.main, paired.cleanupPending != true, let device = paired.deviceID {
            contentSyncSettings.edit(field, value: value, device: device)
        }
        reconcileOfflineContent()
    }
    static func contentSyncStatusText(_ state: ContentSyncSettingsCoordinator.State) -> String {
        switch state {
        case .synchronized: ""
        case .waitingForConnection: L10n.render("연결되면 폰 설정 적용")
        case .unsupported: L10n.render("폰 앱을 업데이트하면 설정 적용")
        case .synchronizing: L10n.render("폰 설정 적용 중")
        case .retrying: L10n.render("설정 변경 확인 후 다시 적용")
        case .failed: L10n.render("폰 설정을 적용하지 못했어요.")
        }
    }
    func reconcileContentSyncSettings() {
        guard !isPhone, let paired = pairings.main, paired.cleanupPending != true, let device = paired.deviceID else {
            contentSyncSettings.observe(device: nil, context: nil, policy: nil, observationKey: "")
            return
        }
        guard service.isConnected, let status = service.status, status.connected, status.deviceID == device else {
            contentSyncSettings.observe(device: device, context: nil, policy: nil, observationKey: "")
            return
        }
        guard let policy = status.contentSyncPolicy else {
            contentSyncSettings.observe(
                device: device, context: nil, policy: nil, observationKey: "", unavailable: .unsupported)
            return
        }
        contentSyncSettings.observe(
            device: device,
            context: "\(offlineContentEpoch)|\(service.activeTransport)|\(status.subscriptionsSourceEpoch ?? "")",
            policy: policy, observationKey: String(status.revision),
            migrationValues: preferences.savedContentSyncMigrationValues)
    }
}
