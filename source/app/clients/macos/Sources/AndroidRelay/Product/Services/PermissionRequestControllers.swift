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
    @Published private(set) var records: [PermissionRequestRecord] = []
    var current: PermissionRequestRecord? { records.last }
    private(set) var intent = UUID()
    private var operations:
        [PermissionRequestCategory: (operation: PhonePermissionRequestOperation, observation: AnyCancellable)] = [:]
    private let wallNow: () -> Int64
    private let monotonicNow: () -> Int64

    init(
        wallNow: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        monotonicNow: @escaping () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1000) }
    ) {
        self.wallNow = wallNow
        self.monotonicNow = monotonicNow
    }

    func current(for category: PermissionRequestCategory) -> PermissionRequestRecord? {
        records.first { $0.request.category == category }
    }

    func request(
        _ category: PermissionRequestCategory, transport: PermissionRequestTransport,
        selected: @escaping () -> Bool
    ) async -> PermissionRequestSnapshot {
        await operation(for: category).request(category, transport: transport, selected: selected)
    }

    func waitForCompletion(of requestID: String, timeout: Duration = .seconds(90)) async {
        let operation = operations.values.first { $0.operation.current?.request.requestID == requestID }?.operation
        await operation?.waitForCompletion(of: requestID, timeout: timeout)
    }

    func unavailable(_ category: PermissionRequestCategory, deviceID: String, status: PermissionRequestStatus) {
        operation(for: category).unavailable(category, deviceID: deviceID, status: status)
    }

    func refresh() {
        for entry in operations.values { entry.operation.refresh() }
    }

    func cancel(category: PermissionRequestCategory) {
        operations[category]?.operation.cancel()
    }

    func cancel() {
        intent = UUID()
        for entry in operations.values { entry.operation.cancel() }
    }

    private func operation(for category: PermissionRequestCategory) -> PhonePermissionRequestOperation {
        if let entry = operations[category] { return entry.operation }
        let operation = PhonePermissionRequestOperation(wallNow: wallNow, monotonicNow: monotonicNow)
        let observation = operation.$current.sink { [weak self] record in
            guard let self, let record else { return }
            if let index = records.firstIndex(where: { $0.request.category == category }) {
                if records[index].id == record.id {
                    records[index] = record
                    return
                }
                records.remove(at: index)
            }
            records.append(record)
        }
        operations[category] = (operation, observation)
        return operation
    }
}

@MainActor private final class PhonePermissionRequestOperation {
    @Published private(set) var current: PermissionRequestRecord?
    private var transport: PermissionRequestTransport?
    private var selected: () -> Bool = { false }
    private var task: Task<Void, Never>?
    private var deadline: Int64 = 0
    private var clockReady = false
    private let wallNow: () -> Int64
    private let monotonicNow: () -> Int64
    init(wallNow: @escaping () -> Int64, monotonicNow: @escaping () -> Int64) {
        self.wallNow = wallNow
        self.monotonicNow = monotonicNow
    }
    deinit { task?.cancel() }

    func request(
        _ category: PermissionRequestCategory, transport: PermissionRequestTransport,
        selected: @escaping () -> Bool
    ) async -> PermissionRequestSnapshot {
        cancel()
        let cancellation = current?.owner == transport.owner ? task : nil
        var input = PermissionRequestInput(
            requestID: UUID().uuidString.lowercased(), category: category,
            expiresAtEpochMilliseconds: wallNow() + PermissionRequestContract.maximumLifetimeMilliseconds)
        let record = PermissionRequestRecord(owner: transport.owner, request: input, status: .pending)
        self.transport = transport
        self.selected = selected
        current = record
        await cancellation?.value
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
            task = Task { [weak self] in
                var delay = Duration.milliseconds(750)
                while !Task.isCancelled {
                    do { try await Task.sleep(for: delay) } catch { return }
                    guard let self, let current = self.current, current.id == record.id else { return }
                    let elapsed = self.monotonicNow() - self.deadline
                    guard current.snapshot.status.isPending || (current.snapshot.permissionGranted && elapsed < 0)
                    else { return }
                    delay = .milliseconds(
                        max(
                            750, min(300_000, 5_000 * (elapsed / PermissionRequestContract.maximumLifetimeMilliseconds))
                        ))
                    await self.exchange(ticket: record.id, operation: .status)
                }
            }
        }
        return current?.id == record.id ? current!.snapshot : .init(input, status: .cancelled)
    }
    func refresh() {
        guard let record = current, record.snapshot.status == .awaitingOS else { return }
        Task { await exchange(ticket: record.id, operation: .status) }
    }
    func waitForCompletion(of requestID: String, timeout: Duration) async {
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
        if clockReady {
            task?.cancel()
            task = nil
        }
        let old = clockReady ? transport : nil
        clockReady = false
        guard let record = current, record.snapshot.status.isPending else {
            transport = nil
            return
        }
        current?.snapshot = .init(record.request, status: .cancelled)
        transport = nil
        guard let old else { return }
        task = Task {
            guard await old.isLive() else { return }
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
            end(ticket, .cancelled)
            return
        }
        guard operation == .status || record.snapshot.status != .pending || monotonicNow() < deadline else {
            end(ticket, .expired)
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
                end(ticket, .cancelled)
                return
            }
            guard result.matches(record.request), result.status != .pending || monotonicNow() < deadline else {
                end(ticket, .expired)
                return
            }
            current?.snapshot = result
        } catch {
            guard current?.id == ticket, current?.snapshot.status.isPending == true else { return }
            if operation == .status, Self.isTransientStatusError(error),
                (record.snapshot.status != .pending || monotonicNow() < deadline), selected(), await transport.isLive(),
                current?.id == ticket, selected()
            {
                return
            }
            end(ticket, record.snapshot.status == .pending && monotonicNow() >= deadline ? .expired : .cancelled)
        }
    }
    private func end(_ ticket: UUID, _ status: PermissionRequestStatus) {
        guard let record = current, record.id == ticket, record.snapshot.status.isPending else { return }
        current?.snapshot = .init(record.request, status: status)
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
