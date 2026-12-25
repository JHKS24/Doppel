import SwiftUI

@MainActor enum ScreenCoverSwitch {
    static func turnOn(_ mirror: MirroringController) { mirror.setScreenProtectionEnabled(true) }

    static func binding(_ mirror: MirroringController) -> Binding<Bool> {
        Binding(get: { mirror.protection.enabled }, set: { mirror.setScreenProtectionEnabled($0) })
    }
}
