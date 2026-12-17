import AndroidRelayCore

extension ProductRoot {
    func makeKeyboardLanguageSync() -> KeyboardLanguageSync {
        KeyboardLanguageSync(
            window: { [weak self] in self?.mirror.keyboardLanguageWindow ?? self?.appWindows.keyboardLanguageWindow },
            phone: { [weak self] device in
                guard let self, service.mainDeviceID == device, service.allows(.screen) else {
                    throw ProductError.notConnected
                }
                let epoch = service.identityEpoch
                let result: PhoneControlWireState = try await service.request(
                    PhoneControlContract.stateAction, feature: .screen, target: device)
                guard service.mainDeviceID == device, service.identityEpoch == epoch, service.allows(.screen) else {
                    throw ProductError.changedDevice
                }
                return result
            })
    }
}
