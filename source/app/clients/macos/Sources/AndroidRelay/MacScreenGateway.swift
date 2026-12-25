import AndroidRelayCore
import AppKit
import Combine
import Foundation
import SwiftUI

public enum MacScreenViewing { public static let offered = false }

@MainActor public final class MacScreenSharingFeature {
    let grant: MacScreenSharingGrant
    private let gateway: MacScreenGateway
    private let inputPlatform: any ReverseScreenInputPlatform
    private var restorationSubscriptions = Set<AnyCancellable>()
    private var restorationEnabled = false
    public convenience init(inputPlatform: any ReverseScreenInputPlatform = UnavailableReverseScreenInputPlatform()) {
        self.init(inputPlatform: inputPlatform, consentStore: MacApplicationConsentStore())
    }
    init(inputPlatform: any ReverseScreenInputPlatform, consentStore: MacApplicationConsentStore) {
        self.inputPlatform = inputPlatform
        let grant = MacScreenSharingGrant(consentStore: consentStore, inputPermitted: { inputPlatform.available() })
        self.grant = grant
        gateway = MacScreenGateway(
            approval: { [weak grant] in grant?.approval },
            permission: { [weak grant] in grant?.permits(peer: $0, epoch: $1) == true }, inputPlatform: inputPlatform)
    }
    public func install() { gateway.install(grant: grant) }
    public func stop() {
        restorationEnabled = false
        restorationSubscriptions.removeAll()
        grant.suspend()
    }
    var inputAvailable: Bool { inputPlatform.available() }
    func restoreWhenAvailable(pairings: PairedDeviceStore) {
        restorationEnabled = true
        let restore = { [weak self, weak pairings] in
            Task { @MainActor in
                guard let self, let pairings else { return }
                self.restore(pairings: pairings)
            }
        }
        pairings.$value.sink { _ in _ = restore() }.store(in: &restorationSubscriptions)
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.publisher(for: name)
                .sink { _ in _ = restore() }.store(in: &restorationSubscriptions)
        }
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.publisher(for: name)
                .sink { _ in _ = restore() }.store(in: &restorationSubscriptions)
        }
    }
    private func restore(pairings: PairedDeviceStore) {
        guard restorationEnabled else { return }
        guard let device = pairings.main, device.cleanupPending != true,
            let peer = try? RelayPairingCredentials(device: device, commitFloor: { _ in }).pairingID
        else {
            grant.suspend()
            return
        }
        if let approval = grant.approval, grant.permits(peer: peer, epoch: approval.epoch) { return }
        let displays = NSScreen.screens.compactMap {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        }
        _ = try? grant.restoreSaved(
            peer: peer, displays: displays,
            stillPaired: { [weak pairings] in
                guard let current = pairings?.main, current.id == device.id, current.deviceID == device.deviceID,
                    current.cleanupPending != true
                else { return false }
                return (try? RelayPairingCredentials(device: current, commitFloor: { _ in }).pairingID) == peer
            })
    }
}
extension ProductRoot {
    public func makeMacScreenSharingFeature(inputPlatform: any ReverseScreenInputPlatform) -> MacScreenSharingFeature {
        let feature = MacScreenSharingFeature(inputPlatform: inputPlatform, consentStore: applicationConsent)
        if MacScreenViewing.offered { feature.restoreWhenAvailable(pairings: pairings) }
        return feature
    }
}
private struct MacScreenSharingEnvironmentKey: EnvironmentKey {
    static let defaultValue: MacScreenSharingFeature? = nil
}
extension EnvironmentValues {
    public var macScreenSharingFeature: MacScreenSharingFeature? {
        get { self[MacScreenSharingEnvironmentKey.self] }
        set { self[MacScreenSharingEnvironmentKey.self] = newValue }
    }
}

private final class MacScreenFrameDestination: @unchecked Sendable {
    private let lock = NSLock()
    private weak var encoder: (any MacScreenEncodingProducer)?
    private var admitted = false, invalidating = false, generation: UInt32 = 0
    func configured(_ value: UInt32) {
        lock.withLock {
            if value == 0 { invalidating = false }
            if !invalidating { generation = value }
        }
    }
    var inputAvailable: Bool { lock.withLock { generation > 0 } }
    func permitsInput(_ value: UInt32) -> Bool { lock.withLock { value > 0 && value == generation } }
    var mayEncode: Bool { lock.withLock { admitted } }
    func bind(_ value: (any MacScreenEncodingProducer)?) {
        lock.withLock {
            encoder = value
            admitted = false
            generation = 0
        }
    }
    func admit() { lock.withLock { admitted = encoder != nil } }
    func offer(_ frame: MacScreenCaptureFrame) { lock.withLock { encoder }?.offer(frame) }
    func invalidate() {
        let target = lock.withLock {
            invalidating = true
            generation = 0
            return encoder
        }
        target?.invalidateCapture()
        lock.withLock { invalidating = false }
    }
}

@MainActor final class MacScreenGateway {
    typealias CaptureFactory = (
        @escaping @Sendable (MacScreenCaptureFrame) -> Void, @escaping @Sendable () -> Void,
        @escaping @Sendable () -> Void
    ) -> any MacScreenCaptureProducer
    typealias EncoderFactory = (
        String, MacScreenCaptureGeometry, @escaping @Sendable () -> Bool, @escaping @Sendable ([Data]) -> Bool,
        @escaping @Sendable () -> Void
    ) -> any MacScreenEncodingProducer
    private let approval: () -> MacScreenSharingGrant.Approval?
    private let permission: (String, UUID) -> Bool
    private let captureFactory: CaptureFactory, encoderFactory: EncoderFactory
    private let inputPlatform: any ReverseScreenInputPlatform
    init(
        approval: @escaping () -> MacScreenSharingGrant.Approval?,
        permission: @escaping (String, UUID) -> Bool,
        inputPlatform: any ReverseScreenInputPlatform = UnavailableReverseScreenInputPlatform(),
        captureFactory: @escaping CaptureFactory = { MacScreenCaptureSource(frame: $0, invalidated: $1, failed: $2) },
        encoderFactory: @escaping EncoderFactory = {
            MacH264Encoder(resource: $0, geometry: $1, mayEncode: $2, emit: $3, failed: $4)
        }
    ) {
        self.approval = approval
        self.permission = permission
        self.captureFactory = captureFactory
        self.encoderFactory = encoderFactory
        self.inputPlatform = inputPlatform
    }
    @MainActor private final class Resource {
        enum StartACK { case notAttempted, pending, accepted, rejected }
        let id: String, route: ReverseScreenRoute, grant: MacScreenSharingGrant.Approval
        let viewOnly: Bool
        var input: MacScreenInputController?
        var source: (any MacScreenCaptureProducer)?, encoder: (any MacScreenEncodingProducer)?,
            lane: MacScreenMediaLane?
        let destination = MacScreenFrameDestination()
        var pending: Task<Void, Never>?, closed = false
        var startACK = StartACK.notAttempted
        init(id: String, route: ReverseScreenRoute, grant: MacScreenSharingGrant.Approval, viewOnly: Bool) {
            self.id = id
            self.route = route
            self.grant = grant
            self.viewOnly = viewOnly
        }
        func close() {
            guard !closed else { return }
            closed = true
            pending?.cancel()
            pending = nil
            input?.close()
            input = nil
            destination.bind(nil)
            source?.close()
            source = nil
            encoder?.close()
            encoder = nil
            if startACK != .pending { closeLane() }
        }
        func finishStartACK(accepted: Bool) {
            startACK = accepted ? .accepted : .rejected
            if closed { closeLane() }
        }
        private func closeLane() {
            lane?.close(sendEnd: startACK == .accepted && route.live())
            lane = nil
        }
    }
    private var resources: [String: Resource] = [:]
    private var requests: [String: Set<String>] = [:]
    private var retired: [String: String] = [:]
    func install(grant: MacScreenSharingGrant) {
        ReverseScreenHost.install(
            handler: { [weak self] command, route in await self?.receive(command, route: route) },
            retired: { [weak self] route in Task { @MainActor in self?.retire(route: route) } })
        grant.revoked = { [weak self] epoch in
            guard let self else { return }
            for resource in resources.values.filter({ $0.grant.epoch == epoch }) { close(resource) }
        }
    }
    func receive(_ command: ReverseScreenCommand, route: ReverseScreenRoute) {
        if command.operation == .input {
            guard let id = command.resourceID, let resource = resources[id], owns(resource, route: route),
                !resource.viewOnly, let input = resource.input
            else {
                sendFailure(command, route: route, code: .permission)
                return
            }
            let disposition: ReverseScreenInputDisposition
            do { disposition = try input.execute(command.inputValue()) } catch MacScreenInputError.busy {
                disposition = .busy
            } catch GatewayError.closed {
                input.cancelForRecovery()
                disposition = .busy
            } catch {
                input.close()
                resource.input = nil
                disposition = .closed
            }
            Task {
                try? await route.send(
                    JSONEncoder().encode(
                        ReverseScreenInputResult(requestID: command.requestID, resourceID: id, disposition: disposition)
                    ), .screenControl)
            }
            return
        }
        let scope = route.sessionID + ":" + route.routeID
        var seen = requests[scope, default: []]
        guard seen.count < 65536 else {
            for resource in resources.values.filter({ owns($0, route: route) }) { close(resource) }
            sendFailure(command, route: route, code: .replay)
            return
        }
        guard seen.insert(command.requestID).inserted else {
            sendFailure(command, route: route, code: .replay)
            return
        }
        requests[scope] = seen
        switch command.operation {
        case .start:
            guard route.live(), let grant = approval(),
                permission(route.peerID, grant.epoch)
            else {
                sendFailure(command, route: route, code: .permission)
                return
            }
            let viewOnly = command.parameters["viewOnly"] == .bool(true)
            guard viewOnly || grant.inputAllowed && inputPlatform.available() else {
                sendFailure(command, route: route, code: .permission)
                return
            }
            for previous in resources.values.filter({ $0.route.peerID == route.peerID }) { close(previous) }
            let resource = Resource(
                id: UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(), route: route, grant: grant,
                viewOnly: viewOnly)
            resources[resource.id] = resource
            resource.pending = Task { [weak self, weak resource] in
                guard let self, let resource else { return }
                do { try await prepare(resource, command: command) } catch {
                    let code: V2ErrorCode
                    switch error {
                    case MacScreenCaptureError.permissionRequired: code = .permission
                    default: code = .unavailable
                    }
                    let needsFailureReply = resource.startACK == .notAttempted
                    resource.pending = nil
                    close(resource)
                    if needsFailureReply { try? await reply(command, route: route, code: code) }
                }
            }
        case .stop:
            if let id = command.resourceID, let resource = resources[id], owns(resource, route: route) {
                close(resource)
                Task { try? await reply(command, route: route, resource: id) }
            } else if let id = command.resourceID, retired[id] == scope {
                Task { try? await reply(command, route: route, resource: id) }
            } else {
                sendFailure(command, route: route, code: .not_found)
            }
        case .quality:
            guard let id = command.resourceID, let resource = resources[id], owns(resource, route: route),
                permitted(resource)
            else {
                sendFailure(command, route: route, code: .permission)
                return
            }
            resource.encoder?.requestKeyframe()
            Task { try? await reply(command, route: route, resource: id) }
        case .input: break
        }
    }
    private func prepare(_ resource: Resource, command: ReverseScreenCommand) async throws {
        func number(_ key: String) -> Int {
            if case .integer(let value) = command.parameters[key] { return Int(value) }
            return 0
        }
        let destination = resource.destination
        let source = captureFactory(
            { destination.offer($0) },
            { [weak resource] in
                destination.invalidate()
                Task { @MainActor in
                    if let resource, !resource.closed, !destination.inputAvailable {
                        resource.input?.cancelForRecovery()
                    }
                }
            },
            { [weak self, weak resource] in Task { @MainActor in if let self, let resource { self.close(resource) } } })
        resource.source = source
        let geometry = try await source.prepare(
            displayID: resource.grant.display, maxSize: number("maxSize"), fps: number("maxFps"))
        guard resources[resource.id] === resource, permitted(resource), !Task.isCancelled else {
            throw CancellationError()
        }
        if !resource.viewOnly {
            resource.input = try MacScreenInputController(
                owner: .init(
                    peer: resource.route.peerID, session: resource.route.sessionID,
                    route: resource.route.routeID, resource: resource.id), display: geometry.displayID,
                platform: inputPlatform, expectedBounds: geometry.inputBounds,
                authorized: { [weak self, weak resource] in
                    guard let self, let resource else { return false }
                    return self.permitted(resource) && resource.grant.inputAllowed
                },
                generationAuthorized: { destination.permitsInput($0) })
        }
        let lane = MacScreenMediaLane(
            resource: resource.id, send: resource.route.send, live: resource.route.live,
            permitted: { [weak self, weak resource] in
                await MainActor.run {
                    guard let self, let resource else { return false }
                    return self.permitted(resource)
                }
            },
            ready: { [weak resource] in
                Task { @MainActor in
                    if let resource, !resource.closed { resource.encoder?.resumeAfterTransportAdmission() }
                }
            },
            failed: { [weak self, weak resource] in
                Task { @MainActor in if let self, let resource { self.close(resource) } }
            })
        resource.lane = lane
        let encoder = encoderFactory(
            resource.id, geometry, { destination.mayEncode && lane.mayEncode },
            { lane.offer($0) },
            { [weak self, weak resource] in Task { @MainActor in if let self, let resource { self.close(resource) } } })
        resource.encoder = encoder
        encoder.configurationListener { [weak resource] generation in
            destination.configured(generation)
            Task { @MainActor in if let resource, !resource.closed { resource.input?.configure(generation: generation) }
            }
        }
        try await encoder.prepare(bitRate: number("bitRate"), fps: number("maxFps"))
        guard resources[resource.id] === resource, permitted(resource), !Task.isCancelled else {
            throw CancellationError()
        }
        destination.bind(encoder)
        try await source.beginCapture()
        guard resources[resource.id] === resource, permitted(resource), !Task.isCancelled else {
            throw CancellationError()
        }
        resource.startACK = .pending
        do {
            try await reply(command, route: resource.route, resource: resource.id)
            resource.finishStartACK(accepted: true)
        } catch {
            resource.finishStartACK(accepted: false)
            throw error
        }
        guard resources[resource.id] === resource, permitted(resource), !Task.isCancelled else {
            throw CancellationError()
        }
        destination.admit()
        encoder.resumeAfterTransportAdmission()
        resource.pending = nil
    }
    private func permitted(_ resource: Resource) -> Bool {
        !resource.closed && resource.route.live() && permission(resource.route.peerID, resource.grant.epoch)
    }
    private func owns(_ resource: Resource, route: ReverseScreenRoute) -> Bool {
        resource.route.peerID == route.peerID && resource.route.sessionID == route.sessionID
            && resource.route.routeID == route.routeID
    }
    private func close(_ resource: Resource) {
        guard resources[resource.id] === resource else { return }
        resources[resource.id] = nil
        retired[resource.id] = resource.route.sessionID + ":" + resource.route.routeID
        resource.close()
    }
    func retire(route: String) {
        for resource in resources.values.filter({ $0.route.routeID == route }) { close(resource) }
        requests = requests.filter { !$0.key.hasSuffix(":" + route) }
        retired = retired.filter { !$0.value.hasSuffix(":" + route) }
    }
    private func reply(
        _ command: ReverseScreenCommand, route: ReverseScreenRoute, resource: String? = nil, code: V2ErrorCode? = nil
    ) async throws {
        guard route.live() else { throw GatewayError.closed }
        try await route.send(
            V2JSON.encode(
                V2GatewayResult(requestID: command.requestID, ok: code == nil, resourceID: resource, code: code)),
            .screenControl)
    }
    private func sendFailure(_ command: ReverseScreenCommand, route: ReverseScreenRoute, code: V2ErrorCode) {
        Task { try? await reply(command, route: route, code: code) }
    }
}
