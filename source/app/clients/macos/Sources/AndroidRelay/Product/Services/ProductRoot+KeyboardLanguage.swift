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
            }, known: { [weak self] in self?.phoneControl.keyboardLanguage(for: $0) },
            failed: { [weak self] in
                guard let self else { return }
                let line = L10n.render("폰 키보드 언어를 확인하지 못했어요")
                if mirror.keyboardLanguageWindow != nil {
                    mirror.showControlFeedback(line)
                } else {
                    activity.update(line)
                }
            })
    }
}
