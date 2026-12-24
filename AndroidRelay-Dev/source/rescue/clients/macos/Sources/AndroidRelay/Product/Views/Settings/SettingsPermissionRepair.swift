import AndroidRelayCore
import SwiftUI

enum PermissionRepairPresentation {
    static func message(_ result: PermissionRepairResult) -> String {
        switch result {
        case .opened: L10n.render("폰에서 권한 설정을 열었어요. 폰에서 허용해 주세요.")
        case .phoneSteps(let permission): steps(permission)
        case .requested(let permission, let noticed):
            PermissionRequestPresentation.allowOnPhone(
                PermissionRequestPresentation.title(permission.requestCategory), noticed: noticed)
        case .changedDevice: L10n.render("폰이 바뀌어 요청을 보내지 않았어요. 다시 시도해 주세요.")
        case .failed: L10n.render("폰에서 설정을 열지 못했어요. 폰 설정에서 직접 허용해 주세요.")
        }
    }

    static func steps(_ permission: PhonePermission) -> String {
        switch permission {
        case .calls: L10n.render("폰 설정 > 애플리케이션 > \(ProductName.app) > 권한에서 전화를 허용해 주세요.")
        case .contacts: L10n.render("폰 설정 > 애플리케이션 > \(ProductName.app) > 권한에서 연락처를 허용해 주세요.")
        case .messages: L10n.render("폰 설정 > 애플리케이션 > \(ProductName.app) > 권한에서 SMS를 허용해 주세요.")
        case .bluetooth: L10n.render("폰 설정 > 애플리케이션 > \(ProductName.app) > 권한에서 주변 기기를 허용해 주세요.")
        case .notifications: L10n.render("폰 설정에서 알림 접근 권한을 찾아 \(ProductName.app)을 허용해 주세요.")
        case .doNotDisturb: L10n.render("폰 설정에서 방해 금지 접근 권한을 찾아 \(ProductName.app)을 허용해 주세요.")
        }
    }

    static func canRequest(connected: Bool, capabilities: Set<String>) -> Bool {
        connected && capabilities.contains(PermissionRequestContract.capability)
    }
}
