import AndroidRelayCore
import Foundation

@MainActor final class NativeLANSharingAdapter {
    private weak var service: ProductService?
    private let worker: DirectFileTransferWorker
    init(service: ProductService, journal: FileTransferJournal = .application) {
        self.service = service
        worker = DirectFileTransferWorker(journal: journal)
    }
    var isSelected: Bool {
        if case .nativeLAN = service?.screenRoute { return true }
        return false
    }
    var clipboardRouteID: UUID? { service?.session?.owner }
    private func validate(_ peer: DirectFileTransferPeer, feature: ProductFeature) throws {
        try validateSharePeer(peer, feature: feature)
    }
    var hasFileSession: Bool { service?.session?.permitsApplicationTraffic == true }
    private func captureFile(_ feature: ProductFeature) throws -> (RelaySessionContext, DirectFileTransferPeer) {
        guard let service, let context = service.session, context.permitsApplicationTraffic,
            let device = context.credentials.device.deviceID, device == service.mainDeviceID,
            service.allows(feature)
        else { throw ProductError.notConnected }
        return (
            context,
            DirectFileTransferPeer(
                generation: context.owner, profileID: context.credentials.device.id,
                deviceID: device, pairingID: context.credentials.pairingID)
        )
    }
    func validateSharePeer(_ peer: DirectFileTransferPeer, feature: ProductFeature = .files) throws {
        try Task.checkCancellation()
        let (_, current) = try captureFile(feature)
        guard current == peer else { throw ProductError.changedDevice }
    }
    func session(feature: ProductFeature = .files) throws -> QueuedFileTransferSession {
        let (context, peer) = try captureFile(feature)
        let epoch = service?.identityEpoch
        let endpoint = DirectFileTransferEndpoint(
            bulkConnect: { [weak self] id, peer in
                guard let self else { throw ProductError.notConnected }
                try await self.validateSharePeer(peer, feature: feature)
                let result = try context.bulkConnection(id)
                do { try await self.validateSharePeer(peer, feature: feature) } catch {
                    result?.close()
                    throw error
                }
                return result
            },
            request: { [weak self] request, peer in
                guard let self else { throw ProductError.notConnected }
                try await self.validateSharePeer(peer, feature: feature)
                guard request.target == peer.deviceID else { throw ProductError.changedDevice }
                let reply = try await context.request(request)
                try await self.validateSharePeer(peer, feature: feature)
                return reply
            },
            validatePeer: { [weak self] peer in
                guard let self else { throw ProductError.notConnected }
                try await self.validateSharePeer(peer, feature: feature)
            },
            publishReceivedFile: { [weak self] staged, directory, name, peer in
                guard let self else { throw ProductError.notConnected }
                try await self.validateSharePeer(peer, feature: feature)
                return try await BackgroundWork.run {
                    try ReceivedFileCommit.publish(staged: staged, directory: directory, name: name)
                }
            },
            validatePublishedOwner: { @MainActor [weak self] peer in
                try Task.checkCancellation()
                guard let service = self?.service, service.mainDeviceID == peer.deviceID, service.identityEpoch == epoch
                else { throw ProductError.changedDevice }
                let policy = service.preferences.policy
                guard policy.connectionPermitted, policy.permits(feature) else { throw SharingError.disabled }
            })
        return QueuedFileTransferSession(peer: peer, endpoint: endpoint, worker: worker)
    }
    func clipboard() async throws -> (ProductClipboard, DirectFileTransferPeer) {
        let (_, peer) = try captureFile(.clipboard)
        guard let service else { throw ProductError.notConnected }
        let value: ProductClipboard = try await service.request(
            "clipboardGet", feature: .clipboard, target: peer.deviceID)
        try validate(peer, feature: .clipboard)
        return (value, peer)
    }
    func validateClipboard(_ peer: DirectFileTransferPeer) throws { try validate(peer, feature: .clipboard) }
    func acknowledge(_ value: ProductClipboard, peer: DirectFileTransferPeer, outcome: V2ClipboardOutcome = .applied)
        async
    {
        guard (try? validate(peer, feature: .clipboard)) != nil, let service else { return }
        var parameters = ["revision": String(value.revision)]
        if value.oneTimeSensitive == true {
            parameters["oneTimeSensitive"] = "true"
            parameters["outcome"] = outcome.rawValue
        }
        let _: ProductReceipt? = try? await service.request(
            "clipboardAck", parameters: parameters, feature: .clipboard, target: peer.deviceID)
    }
}
