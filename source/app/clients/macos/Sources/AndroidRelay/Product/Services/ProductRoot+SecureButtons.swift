import AndroidRelayCore

extension ProductRoot {
    func makeSecureButtonGuide() -> SecureButtonGuide {
        SecureButtonGuide(
            window: { [weak self] in self?.mirror.secureButtonWindow },
            supports: { [weak self] device in
                guard let self else { throw ProductError.notConnected }
                let state: PhoneControlWireState = try await readPhoneControl([:], of: device)
                return state.unlockReadbackCapabilities?.contains(SecureButtonReading.capability) == true
            },
            read: { [weak self] device in
                guard let self else { throw ProductError.notConnected }
                return try await readPhoneControl(SecureButtonReading.parameters, of: device)
            })
    }
    private func readPhoneControl<T: Decodable & Sendable>(_ parameters: [String: String], of device: String)
        async throws -> T
    {
        guard service.mainDeviceID == device, service.allows(.screen) else { throw ProductError.notConnected }
        let epoch = service.identityEpoch
        let result: T = try await service.request(
            PhoneControlContract.stateAction, parameters: parameters, feature: .screen, target: device)
        guard service.mainDeviceID == device, service.identityEpoch == epoch, service.allows(.screen) else {
            throw ProductError.changedDevice
        }
        return result
    }
}
