import AndroidRelayCore
import SwiftUI

enum DndPermissionRequest {
    @MainActor static func open(_ service: ProductService) async -> String? {
        let identity = service.identityEpoch
        let result = await service.openPhonePermissionSettings(.doNotDisturb)
        guard service.identityEpoch == identity else { return nil }
        return PermissionRepairPresentation.message(result)
    }
}
