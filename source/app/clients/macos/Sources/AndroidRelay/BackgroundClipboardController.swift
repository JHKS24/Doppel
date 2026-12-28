import AndroidRelayCore
import Foundation

enum ClipboardDetection: Equatable {
    case startFromMac, preparing, pairingRequired, approvalRequired, unchecked
    case failed(ProductClipboardCaptureState)

    static func pending(_ status: ProductStatus?, hasADB: Bool) -> Self? {
        guard let status, status.connected, status.isPrimaryMac == true, status.policy["clipboard"] == true,
            let paired = status.phoneAdbPaired, let background = status.clipboardBackground,
            let saved = background.standalonePaired, background.phoneOwnedStartSupported == true,
            let native = background.native
        else { return nil }
        let missing = !native && !background.active && !background.server
        if missing {
            if background.binding { return .preparing }
            if !saved && !paired { return hasADB ? .startFromMac : .pairingRequired }
            if saved && !paired { return .approvalRequired }
        }
        if let state = background.captureState, [.captureFailed, .imageFailed, .publishFailed].contains(state) {
            return .failed(state)
        }
        return missing ? .unchecked : nil
    }
}

extension ProductService {
    var clipboardStartRoute: ADBConnectionSnapshot? {
        guard sessionRole == .owner, isConnected, let device = status?.deviceID, device == mainDeviceID else {
            return nil
        }
        return connection.clipboardADB(for: device)
    }
}

@MainActor
final class BackgroundClipboardController: ObservableObject {
    @Published private(set) var message = L10n.render("복사 감지 연결 확인 중")
    private var task: Task<Void, Never>?
    private var nextAttempt = Date.distantPast
    private var identity: String?
    private var approvedSerial: String?
    private var startingUnpaired = false
    private var generation = UUID()
    private var nativeSession: NativeClipboardSession?
    private var nativeConnectedAt: Date?
    private var nativeFailures = 0
    private var lostAt: Date?
    private let runner: any CommandRunning
    init(runner: any CommandRunning = LiveCommandRunner(timeout: 15)) { self.runner = runner }

    func reconcile(service: ProductService) {
        let connection = service.connection
        let route = service.clipboardStartRoute
        let epoch = service.identityEpoch
        reconcile(
            enabled: service.preferences.policy.permitsAutomaticClipboard(.phoneToMac), status: service.status,
            serial: connection.selectedDevice.flatMap { $0.isReady ? $0.serial : nil },
            adbURL: connection.tool(.adb).executableURL,
            approvedUSB: connection.adbSnapshot.map {
                $0.device.transport == .usb && connection.isMainLocalDevice($0.device)
            } == true,
            approvedWireless: route?.device.transport == .network
        ) { [weak service] in
            guard let service, let route, service.identityEpoch == epoch, service.allows(.clipboard),
                service.preferences.policy.permitsAutomaticClipboard(.phoneToMac),
                let current = service.clipboardStartRoute, current.device.serial == route.device.serial,
                current.executableURL == route.executableURL
            else { return false }
            return ClipboardDetection.pending(service.status, hasADB: true) == .startFromMac
        }
    }

    func reconcile(
        enabled: Bool, status: ProductStatus?, serial: String?, adbURL: URL?, approvedUSB: Bool = false,
        approvedWireless: Bool = false, now: Date = Date(), stillSelected: @escaping @MainActor () -> Bool = { true }
    ) {
        let hasADB = (approvedUSB || approvedWireless) && serial?.isEmpty == false && adbURL != nil
        let pending = ClipboardDetection.pending(status, hasADB: hasADB)
        let startFromMac = pending == .startFromMac && stillSelected()
        if startingUnpaired && !startFromMac { task?.cancel() }
        if enabled, status == nil || status?.connected == false {
            if lostAt == nil { lostAt = now }
            if now.timeIntervalSince(lostAt!) < 30 { return }
        } else {
            lostAt = nil
        }
        guard enabled, let status, status.connected, status.isPrimaryMac != false else {
            message = L10n.render("자동 복사 대기")
            nativeSession?.stop()
            nativeSession = nil
            nativeConnectedAt = nil
            nativeFailures = 0
            generation = UUID()
            task?.cancel()
            task = nil
            identity = nil
            return
        }
        if identity != status.deviceID {
            nativeSession?.stop()
            nativeSession = nil
            nativeConnectedAt = nil
            nativeFailures = 0
            generation = UUID()
            task?.cancel()
            task = nil
            identity = status.deviceID
            nextAttempt = .distantPast
        }
        let unpairedWireless =
            approvedWireless && status.phoneAdbPaired == false
            && status.clipboardBackground?.standalonePaired == false
        let currentSerial = approvedUSB || unpairedWireless ? serial : nil
        if approvedSerial != currentSerial {
            approvedSerial = currentSerial
            if nativeSession == nil {
                generation = UUID()
                task?.cancel()
                task = nil
                nextAttempt = .distantPast
            }
        }
        if nativeSession?.isRunning == true { return }
        if status.clipboardBackground?.native == true {
            message = L10n.render("Relay 전용 복사 감지 연결됨")
            return
        }
        let usbRecovery =
            approvedUSB && serial != nil && status.phoneAdbPaired == true
            && status.clipboardBackground?.authorized == true
            && status.clipboardBackground?.phoneOwnedStartSupported == true
        if status.phoneAdbPaired != nil && !usbRecovery && !startFromMac {
            message = L10n.render(
                status.phoneAdbPaired == true || pending == .preparing ? "폰 복사 감지 재연결 중" : "폰 ADB 페어링 필요")
            return
        }
        if serial == nil, status.clipboardBackground?.active != true {
            message = L10n.render("자동 감지 불가, 폰에서 수동 전송")
            return
        }
        guard status.clipboardBackground != nil, task == nil, !startingUnpaired, now >= nextAttempt,
            let serial, let adbURL
        else { return }
        startingUnpaired = startFromMac
        if startFromMac { message = L10n.render("폰 복사 감지 재연결 중") }
        nextAttempt = now.addingTimeInterval(15)
        let runner = runner
        let ticket = generation
        task = Task { [weak self] in
            defer {
                if startFromMac { self?.startingUnpaired = false }
                if self?.generation == ticket { self?.task = nil }
            }
            do {
                guard !Task.isCancelled, !startFromMac || stillSelected() else { return }
                let fresh: ProductStatus = try await ADBClient(executableURL: adbURL, runner: runner)
                    .product(ProductRequest(action: "status", target: status.deviceID), serial: serial)
                guard !Task.isCancelled, self?.generation == ticket else { return }
                guard fresh.deviceID == status.deviceID, fresh.connected, let current = fresh.clipboardBackground else {
                    if startFromMac { throw ProductError.changedDevice }
                    return
                }
                if startFromMac {
                    if current.native == true {
                        self?.message = L10n.render("Relay 전용 복사 감지 연결됨")
                        return
                    }
                    guard self?.approvedSerial == serial, stillSelected(),
                        ClipboardDetection.pending(fresh, hasADB: true) == .startFromMac
                    else { throw ProductError.changedDevice }
                } else if fresh.phoneAdbPaired != nil {
                    guard approvedUSB, self?.approvedSerial == serial, fresh.phoneAdbPaired == true,
                        current.authorized, current.phoneOwnedStartSupported == true
                    else { return }
                }
                if current.nativeSupported == true || startFromMac {
                    if current.native == true {
                        self?.message = L10n.render("Relay 전용 복사 감지 연결됨")
                        return
                    }
                    if current.phoneOwnedStartSupported == true {
                        try await NativeClipboardSession.startPhoneOwned(adbURL: adbURL, serial: serial, runner: runner)
                        {
                            !startFromMac || stillSelected()
                        }
                        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
                        repeat {
                            try Task.checkCancellation()
                            let ready: ProductStatus = try await ADBClient(executableURL: adbURL, runner: runner)
                                .product(ProductRequest(action: "status", target: status.deviceID), serial: serial)
                            guard !Task.isCancelled, self?.generation == ticket else { return }
                            guard ready.deviceID == status.deviceID, ready.connected else {
                                throw ProductError.notConnected
                            }
                            if ready.clipboardBackground?.native == true && ready.clipboardBackground?.owner == "phone"
                            {
                                self?.message = L10n.render("Relay 전용 복사 감지 연결됨")
                                await ProductDiagnostics.shared.record("clipboard.phoneOwnedConnected")
                                return
                            }
                            try await Task.sleep(for: .milliseconds(400))
                        } while ContinuousClock.now < deadline
                        throw ProductError.notConnected
                    }
                    self?.nativeSession?.stop()
                    let session = NativeClipboardSession { [weak self] in
                        guard let self, self.generation == ticket else { return }
                        if let connectedAt = self.nativeConnectedAt, Date().timeIntervalSince(connectedAt) >= 30 {
                            self.nativeFailures = 0
                        }
                        self.nativeConnectedAt = nil
                        self.nativeSession = nil
                        self.nativeFailures = min(self.nativeFailures + 1, 5)
                        let delay: [TimeInterval] = [1, 2, 5, 15, 30]
                        self.nextAttempt = Date().addingTimeInterval(delay[self.nativeFailures - 1])
                        self.message = L10n.render("Relay 전용 복사 감지 재연결 중")
                    }
                    self?.nativeSession = session
                    try await session.start(adbURL: adbURL, serial: serial, runner: runner)
                    guard !Task.isCancelled, self?.generation == ticket else {
                        session.stop()
                        return
                    }
                    self?.nativeConnectedAt = Date()
                    self?.message = L10n.render("Relay 전용 복사 감지 연결됨")
                    await ProductDiagnostics.shared.record("clipboard.nativeConnected")
                    return
                }
                self?.message =
                    current.active
                    ? L10n.render("폰 백그라운드 복사 감지 연결됨")
                    : L10n.render("폰 자체 감지 설정 필요")
            } catch {
                guard !Task.isCancelled, let self, self.generation == ticket else { return }
                self.nativeSession = nil
                self.message = L10n.render("폰 복사 감지 확인 대기")
            }
        }
    }
}
