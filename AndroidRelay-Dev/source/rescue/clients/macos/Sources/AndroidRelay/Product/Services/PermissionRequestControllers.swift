import AndroidRelayCore
import ApplicationServices
import Combine
import Foundation

@MainActor enum MacPermissionRequestOSAdapter {
    static func currentGrant(_ category: PermissionRequestCategory) -> Bool? {
        switch category {
        case .macAccessibility: AXIsProcessTrusted() && CGPreflightPostEventAccess()
        case .macScreenRecording: MacScreenCapturePermission.permitted
        default: nil
        }
    }
    static func makeInbox() -> PermissionRequestInbox {
        PermissionRequestInbox(
            supported: { !$0.isPhone },
            granted: { category in
                currentGrant(category) == true
            },
            begin: { category, live in
                guard live() else { return }
                request(category)
            })
    }
    static func request(_ category: PermissionRequestCategory) {
        switch category {
        case .macAccessibility: CGReverseScreenInputPlatform.requestFromLocalUserAction()
        case .macScreenRecording: _ = MacScreenCapturePermission.requestFromLocalUserAction()
        default: break
        }
    }
}

@MainActor final class IncomingPermissionNotice {
    static let statusID = "permission.request"
    private var waiting: Set<UUID> = []
    private var observation: AnyCancellable?
    private let notifications: RelayUserNotifications
    private let phoneName: (PermissionRequestOwner) -> String?

    init(
        inbox: PermissionRequestInbox, notifications: RelayUserNotifications,
        phoneName: @escaping (PermissionRequestOwner) -> String?
    ) {
        self.notifications = notifications
        self.phoneName = phoneName
        observation = inbox.$records.sink { [weak self] in self?.update($0) }
    }

    private func update(_ records: [PermissionRequestRecord]) {
        let pending = records.filter { $0.snapshot.status == .pending }
        let now = Set(pending.map(\.id))
        let arrived = !now.isSubset(of: waiting)
        guard now != waiting else { return }
        waiting = now
        guard let newest = pending.last else {
            notifications.removeStatus(Self.statusID)
            return
        }
        guard arrived else { return }
        let phone = phoneName(newest.owner) ?? L10n.render("확인되지 않은 폰")
        let permission = PermissionRequestPresentation.title(newest.request.category)
        Task { [weak self, notifications] in
            await notifications.postStatus(
                title: L10n.render("폰의 권한 요청"),
                body: L10n.render("\(phone)에서 \(permission) 권한을 요청했어요. 눌러서 확인해 주세요."), statusID: Self.statusID)
            if self?.waiting.isEmpty != false { notifications.removeStatus(Self.statusID) }
        }
    }
}

@MainActor final class PhonePermissionRequestController: ObservableObject {
    @Published private(set) var current: PermissionRequestRecord?
    private(set) var intent = UUID()
    private var transport: PermissionRequestTransport?
    private var selected: () -> Bool = { false }
    private var poll: Task<Void, Never>?
    private var deadline: Int64 = 0
    private var clockReady = false
    private let wallNow: () -> Int64
    private let monotonicNow: () -> Int64
    init(
        wallNow: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        monotonicNow: @escaping () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1000) }
    ) {
        self.wallNow = wallNow
        self.monotonicNow = monotonicNow
    }
    deinit { poll?.cancel() }

    func request(
        _ category: PermissionRequestCategory, transport: PermissionRequestTransport,
        selected: @escaping () -> Bool
    ) async -> PermissionRequestSnapshot {
        cancel()
        var input = PermissionRequestInput(
            requestID: UUID().uuidString.lowercased(), category: category,
            expiresAtEpochMilliseconds: wallNow() + PermissionRequestContract.maximumLifetimeMilliseconds)
        let record = PermissionRequestRecord(owner: transport.owner, request: input, status: .pending)
        self.transport = transport
        self.selected = selected
        current = record
        let started = monotonicNow()
        do {
            guard selected(), await transport.isLive(), current?.id == record.id, current?.snapshot.status == .pending
            else {
                throw MacControlErrorCode.stale
            }
            let probe = input.clockProbe
            let sample = try await transport.exchange(probe)
            let clock = try PermissionRequestClock(
                probe: probe, reply: sample, startedAt: started, receivedAt: monotonicNow())
            guard selected(), await transport.isLive(), current?.id == record.id, current?.snapshot.status == .pending
            else {
                throw MacControlErrorCode.stale
            }
            input = .init(
                requestID: input.requestID, category: category, expiresAtEpochMilliseconds: clock.requestDeadline)
            current = .init(id: record.id, owner: transport.owner, request: input, status: .pending)
            deadline = clock.localDeadline
            clockReady = true
        } catch {
            if current?.id == record.id, current?.snapshot.status == .pending {
                current?.snapshot = .init(
                    input, status: (error as? MacControlErrorCode) == .unsupported ? .unsupported : .cancelled)
            }
            return current?.id == record.id ? current!.snapshot : .init(input, status: .cancelled)
        }
        await exchange(ticket: record.id, operation: .request)
        if current?.id == record.id,
            current?.snapshot.status.isPending == true || current?.snapshot.permissionGranted == true
        {
            poll = Task { [weak self] in
                var delay = Duration.milliseconds(750)
                while !Task.isCancelled {
                    do { try await Task.sleep(for: delay) } catch { return }
                    guard let self, let current = self.current, current.id == record.id else { return }
                    let elapsed = self.monotonicNow() - self.deadline
                    guard current.snapshot.status.isPending || (current.snapshot.permissionGranted && elapsed < 0)
                    else { return }
                    if elapsed >= PermissionRequestContract.maximumLifetimeMilliseconds { delay = .seconds(5) }
                    await self.exchange(ticket: record.id, operation: .status)
                }
            }
        }
        return current?.id == record.id ? current!.snapshot : .init(input, status: .cancelled)
    }
    func waitForCompletion(of requestID: String, timeout: Duration = .seconds(90)) async {
        let waiter = PhonePermissionCompletionWaiter()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiter.start(
                    $current.eraseToAnyPublisher(), requestID: requestID, timeout: timeout, continuation: continuation)
                if Task.isCancelled { waiter.finish() }
            }
        } onCancel: {
            Task { @MainActor in waiter.finish() }
        }
    }

    func unavailable(_ category: PermissionRequestCategory, deviceID: String, status: PermissionRequestStatus) {
        cancel()
        let input = PermissionRequestInput(
            requestID: UUID().uuidString.lowercased(), category: category,
            expiresAtEpochMilliseconds: wallNow() + 60_000)
        current = .init(
            owner: .init(pairingID: "", session: "", route: "", deviceID: deviceID), request: input, status: status)
    }
    func cancel() {
        intent = UUID()
        poll?.cancel()
        poll = nil
        let old = clockReady ? transport : nil
        clockReady = false
        guard let record = current, record.snapshot.status.isPending else {
            transport = nil
            return
        }
        current?.snapshot = .init(record.request, status: .cancelled)
        transport = nil
        Task {
            guard let old, await old.isLive() else { return }
            _ = try? await old.exchange(record.request.withOperation(.cancel))
        }
    }
    private func exchange(ticket: UUID, operation: PermissionRequestOperation) async {
        guard let record = current, record.id == ticket,
            record.snapshot.status.isPending || record.snapshot.permissionGranted, let transport
        else { return }
        guard selected(), await transport.isLive(), current?.id == ticket, selected(),
            current?.snapshot.status.isPending == true || current?.snapshot.permissionGranted == true
        else {
            if current?.id == ticket,
                current?.snapshot.status.isPending == true || current?.snapshot.permissionGranted == true
            {
                current?.snapshot = .init(record.request, status: .cancelled)
            }
            return
        }
        guard operation == .status || record.snapshot.status != .pending || monotonicNow() < deadline else {
            current?.snapshot = .init(record.request, status: .expired)
            return
        }
        do {
            let result = try await transport.exchange(record.request.withOperation(operation))
            try result.validate()
            guard current?.id == ticket,
                current?.snapshot.status.isPending == true || current?.snapshot.permissionGranted == true
            else { return }
            guard selected(), await transport.isLive(), current?.id == ticket, selected(),
                current?.snapshot.status.isPending == true || current?.snapshot.permissionGranted == true
            else {
                if current?.id == ticket,
                    current?.snapshot.status.isPending == true || current?.snapshot.permissionGranted == true
                {
                    current?.snapshot = .init(record.request, status: .cancelled)
                }
                return
            }
            guard result.matches(record.request), result.status != .pending || monotonicNow() < deadline else {
                current?.snapshot = .init(record.request, status: .expired)
                return
            }
            current?.snapshot = result
        } catch {
            guard current?.id == ticket,
                current?.snapshot.status.isPending == true || current?.snapshot.permissionGranted == true
            else { return }
            if operation == .status, Self.isTransientStatusError(error),
                (record.snapshot.status != .pending || monotonicNow() < deadline), selected(), await transport.isLive(),
                current?.id == ticket, selected()
            {
                return
            }
            current?.snapshot = .init(
                record.request,
                status: record.snapshot.status == .pending && monotonicNow() >= deadline ? .expired : .cancelled)
        }
    }
    private static func isTransientStatusError(_ error: Error) -> Bool {
        if case ProductError.remote(let code) = error { return ["timeout", "busy", "unavailable"].contains(code) }
        if case ProductError.notConnected = error { return true }
        if case CommandRunnerError.timeout = error { return true }
        if let error = error as? V2Error { return [.busy, .closed, .handshakeTimeout].contains(error) }
        if let error = error as? URLError {
            return [.timedOut, .networkConnectionLost, .notConnectedToInternet].contains(error.code)
        }
        return false
    }
}

@MainActor private final class PhonePermissionCompletionWaiter {
    private var continuation: CheckedContinuation<Void, Never>?
    private var observation: AnyCancellable?
    private var expiry: Task<Void, Never>?

    func start(
        _ states: AnyPublisher<PermissionRequestRecord?, Never>, requestID: String,
        timeout: Duration, continuation: CheckedContinuation<Void, Never>
    ) {
        self.continuation = continuation
        observation = states.sink { [weak self] record in
            if record?.request.requestID != requestID || record?.snapshot.status.isPending != true { self?.finish() }
        }
        guard self.continuation != nil else {
            observation = nil
            return
        }
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.finish()
        }
    }
    func finish() {
        observation = nil
        expiry?.cancel()
        expiry = nil
        let pending = continuation
        continuation = nil
        pending?.resume()
    }
}
