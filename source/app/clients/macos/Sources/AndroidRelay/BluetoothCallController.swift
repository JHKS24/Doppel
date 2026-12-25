import AndroidRelayCore
import AppKit
import Combine
import CoreAudio
import Foundation
@preconcurrency import IOBluetooth

struct BluetoothPhone: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let isConnected: Bool
}

struct BluetoothPhoneCall: Identifiable, Equatable, Sendable {
    enum Direction: String, Sendable {
        case incoming = "수신"
        case outgoing = "발신"

        var label: String { L10n.render(self == .incoming ? "수신" : "발신") }
    }

    let id: Int
    let direction: Direction
    let state: String
    let number: String
    let name: String?
}

struct MacAudioRoute: Equatable, Sendable {
    let inputName: String
    let outputName: String
    let outputIsBluetooth: Bool
}

struct BluetoothScanResult: @unchecked Sendable {
    let phones: [BluetoothPhone]
    let audioAddresses: Set<String>
    var audioInventoryAvailable = true
}

@MainActor
final class BluetoothCallController: NSObject, ObservableObject {
    enum ChannelState: Equatable {
        case idle, connecting, ready, failed(String)
        var label: String {
            switch self {
            case .idle: L10n.render("연결 안 됨")
            case .connecting: L10n.render("Mac 통화 소리 준비 중")
            case .ready: L10n.render("Mac 통화 준비됨")
            case .failed(let message): message
            }
        }
    }
    enum AudioState: Equatable {
        case phoneControlled, requestingMac, macConfirmed, returningToPhone, returnUnconfirmed
    }
    enum Failure: Equatable {
        case quarantined(HandsFreeCrashGuard.Reason), ownerUnavailable, phoneNotSelected, staleEvidence, externalHeadset
        case disabled, noCall, setup(Int), timeout, instability, audio(Int), returnUnconfirmed
    }
    @Published private(set) var phones: [BluetoothPhone] = []
    @Published var selectedPhoneID: String? {
        didSet {
            guard oldValue != selectedPhoneID else { return }
            release()
            if restrictToMain {
                if !applyingMain { onMainBluetoothSelected?(selectedPhoneID) }
            } else {
                UserDefaults.standard.set(selectedPhoneID, forKey: "phone.bluetooth")
            }
        }
    }
    @Published private(set) var state: ChannelState = .idle
    @Published private(set) var currentCalls: [BluetoothPhoneCall] = []
    @Published private(set) var incomingNumber: String?
    @Published private(set) var scoConnected = false
    @Published private(set) var scoStatus = L10n.render("Mac 통화 소리 꺼짐")
    @Published private(set) var automaticConnectionEnabled = false
    @Published private(set) var automaticConnectionPaused = false
    @Published private(set) var audioRoute = MacAudioRoute(
        inputName: L10n.render("확인 중"), outputName: L10n.render("확인 중"), outputIsBluetooth: false)
    @Published private(set) var audioRouteMessage: String?
    @Published private(set) var audioState: AudioState = .phoneControlled
    @Published private(set) var failure: Failure?
    @Published private(set) var quarantineReason: HandsFreeCrashGuard.Reason?
    @Published private(set) var phoneAudioDiagnosis: BluetoothProfileEvidence.Diagnosis = .unknown
    var callObservation: (() -> (HandsFreeConnectionPolicy.CallState, Date?))?
    var isActionAllowed: (() -> Bool)?
    var onMainBluetoothSelected: ((String?) -> Void)?
    var requestPhoneAnswer: (() -> Void)?
    var requestPhoneEnd: (() -> Void)?
    private let ownsMainRole: Bool
    private let prepareOwnership: () async -> Void
    private let ownerAvailable: () -> Bool
    private let acquireOwnership: () -> Bool
    private let releaseOwnership: () -> Void
    private var canOwnHandsFree: Bool { ownsMainRole && ownerAvailable() }
    private let factory: (String) -> (any HandsFreeChannel)?
    private let scan: () -> BluetoothScanResult
    private let now: () -> TimeInterval
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var isTerminating = false
    private var restrictToMain = false
    private var applyingMain = false
    private var macAudioAddresses: Set<String> = []
    private var macAudioInventoryAvailable = false
    private var handsFree: (any HandsFreeChannel)?
    private var retiring: [UUID: any HandsFreeChannel] = [:]
    private var retirementTasks: [UUID: Task<Void, Never>] = [:]
    var retirementSleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    private var connectionID = UUID()
    private var audioRequestGeneration = UUID()
    private var pendingAudioRequest: UUID?
    private var intent: CallIdentity?
    private var closedAudioCall: CallIdentity?
    private var evidenceAt: TimeInterval?
    private var evidenceAddresses: Set<String>?
    private var diagnosticEvidence: BluetoothProfileEvidence?
    private var lastHeadsetEvidence: Set<String>?
    private var diagnosticStartedAt: TimeInterval?
    var onDiagnostic: ((V2BluetoothTransition) -> Void)?
    private var connectedAt: TimeInterval?
    private var timeoutTask: Task<Void, Never>?
    private var reconnectPolicy = BluetoothReconnectPolicy()
    private var connectedPhoneIdentity: String?
    var localAdapterAddress: String?

    static func forInstallation(
        canOwnHandsFree: Bool, identity: RelayIdentity = .current,
        factory: ((String) -> (any HandsFreeChannel)?)? = nil, scan: (() -> BluetoothScanResult)? = nil,
        ownerAvailable: (() -> Bool)? = nil, ownershipURL: URL? = nil,
        openOwnershipFile: @escaping @Sendable (URL) throws -> Int32 = CallAudioResourceOwnership.openLockFile
    ) -> BluetoothCallController {
        let ownership = CallAudioResourceOwnership(
            url: ownershipURL ?? CallAudioResourceOwnership.applicationURL,
            openFile: openOwnershipFile)
        let available = { (ownerAvailable?() ?? true) && ownership.available }
        let controller = BluetoothCallController(
            canOwnHandsFree: canOwnHandsFree, factory: factory,
            scan: {
                canOwnHandsFree && available()
                    ? (scan ?? Self.scanPhones)() : BluetoothScanResult(phones: [], audioAddresses: [])
            },
            prepareOwnership: ownership.prepare, ownerAvailable: available,
            acquireOwnership: ownership.acquire, releaseOwnership: ownership.release)
        Task { [weak controller] in
            await ownership.prepare()
            controller?.refresh()
            controller?.objectWillChange.send()
        }
        return controller
    }

    init(
        canOwnHandsFree: Bool = true,
        factory: ((String) -> (any HandsFreeChannel)?)? = nil,
        scan: (() -> BluetoothScanResult)? = nil,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        prepareOwnership: @escaping () async -> Void = {},
        ownerAvailable: @escaping () -> Bool = { true },
        acquireOwnership: @escaping () -> Bool = { true }, releaseOwnership: @escaping () -> Void = {}
    ) {
        self.ownsMainRole = canOwnHandsFree
        self.ownerAvailable = ownerAvailable
        self.prepareOwnership = prepareOwnership
        self.acquireOwnership = acquireOwnership
        self.releaseOwnership = releaseOwnership
        self.factory = factory ?? { SystemHandsFreeChannel(address: $0) }
        self.scan = scan ?? Self.scanPhones
        self.now = now
        let testing = ProductDiagnostics.isTestExecutable(CommandLine.arguments.first ?? "")
        super.init()
        selectedPhoneID = UserDefaults.standard.string(forKey: "phone.bluetooth")
        if !testing && canOwnHandsFree {
            localAdapterAddress = IOBluetoothHostController.default()?.addressAsString()
            lifecycleObservers.append(
                NotificationCenter.default.addObserver(
                    forName: NSApplication.willTerminateNotification,
                    object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.prepareForTermination() }
                })
            lifecycleObservers.append(
                NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.willSleepNotification,
                    object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.invalidateEvidence() }
                })
        }
    }
    func observePhoneIdentity(_ identity: String?) {
        guard let identity else { return }
        if let connectedPhoneIdentity, identity != connectedPhoneIdentity { invalidateEvidence() }
        connectedPhoneIdentity = identity
    }
    func setMainDeviceBluetooth(_ id: String?) {
        restrictToMain = true
        applyingMain = true
        selectedPhoneID = id
        applyingMain = false
    }
    private func permitsAction() -> Bool { isActionAllowed?() ?? true }
    func refresh() {
        reconcileRetiredChannels()
        refreshAudioRoute()
        apply(scan())
    }
    private static func scanPhones() -> BluetoothScanResult {
        guard let paired = IOBluetoothDevice.pairedDevices() else {
            return BluetoothScanResult(phones: [], audioAddresses: [], audioInventoryAvailable: false)
        }
        let devices = paired.compactMap { $0 as? IOBluetoothDevice }
        var seen = Set<String>()
        let phones = devices.filter { $0.deviceClassMajor == 2 }.compactMap { device -> BluetoothPhone? in
            guard let address = device.addressString, seen.insert(address).inserted else { return nil }
            return BluetoothPhone(
                id: address, name: device.name?.nonEmpty ?? L10n.render("연결한 폰"), isConnected: device.isConnected())
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return BluetoothScanResult(
            phones: phones,
            audioAddresses: Set(
                devices.filter { $0.deviceClassMajor == 4 && $0.isConnected() }
                    .compactMap { $0.addressString }.map(HandsFreeConnectionPolicy.normalizedAddress)))
    }
    private func apply(_ result: BluetoothScanResult) {
        macAudioInventoryAvailable = result.audioInventoryAvailable
        macAudioAddresses = Set(result.audioAddresses.map(HandsFreeConnectionPolicy.normalizedAddress))
        if phones != result.phones { phones = result.phones }
        if !restrictToMain, selectedPhoneID == nil { selectedPhoneID = phones.first?.id }
    }
    func setAutomaticConnectionEnabled(_ enabled: Bool) {
        let allowed = enabled && !isTerminating
        if automaticConnectionEnabled != allowed { automaticConnectionEnabled = allowed }
        if !allowed { invalidateEvidence() }
    }
    func prepareForTermination() {
        isTerminating = true
        setAutomaticConnectionEnabled(false)
    }
    func enableMacAudioByUser() throws {
        failure = nil
        reconnectPolicy.resumeByUser()
        automaticConnectionPaused = false
        setAutomaticConnectionEnabled(true)
    }
    func resumeAfterInstabilityByUser() {
        reconnectPolicy.resumeByUser()
        automaticConnectionPaused = false
        failure = nil
    }
    func beginAudioRequest() -> UUID? {
        guard pendingAudioRequest == nil, !isTerminating else { return nil }
        pendingAudioRequest = audioRequestGeneration
        return audioRequestGeneration
    }
    func audioRequestIsCurrent(_ request: UUID) -> Bool {
        !isTerminating && audioRequestGeneration == request && pendingAudioRequest == request
    }
    func finishAudioRequest(_ request: UUID) {
        if pendingAudioRequest == request { pendingAudioRequest = nil }
    }
    func prepareAudioRequest() async -> Bool {
        let generation = audioRequestGeneration
        await prepareOwnership()
        return !Task.isCancelled && !isTerminating && audioRequestGeneration == generation
    }
    func authorizeAudio(for identity: CallIdentity, evidence: BluetoothProfileEvidence, requestID: String) -> Bool {
        closedAudioCall = nil
        failure = nil
        diagnosticEvidence = evidence
        refresh()
        let noSharedHeadset = macAudioInventoryAvailable && macAudioAddresses.isEmpty
        guard
            evidence.profiles.allSatisfy({
                $0.readiness == .ready || $0.readiness == .unsupported || (noSharedHeadset && $0.profile != "hfp")
            })
        else {
            failure = .staleEvidence
            trace(.policy, reason: .stale)
            return false
        }
        reconnectPolicy.resumeByUser()
        automaticConnectionPaused = false
        intent = identity
        evidenceAt = now()
        evidenceAddresses = Set(evidence.externalAddresses.map(HandsFreeConnectionPolicy.normalizedAddress))
        if let localAdapterAddress {
            evidenceAddresses?.remove(HandsFreeConnectionPolicy.normalizedAddress(localAdapterAddress))
        }
        lastHeadsetEvidence = evidenceAddresses
        phoneAudioDiagnosis = evidence.diagnosis
        trace(.intent)
        observeExternalHeadsets(evidenceAddresses)
        return permitsMacAudio()
    }
    func invalidateEvidence() {
        if intent != nil || handsFree != nil { trace(.policy, reason: .cancelled) }
        evidenceAt = nil
        evidenceAddresses = nil
        intent = nil
        release()
    }
    func observeCall(_ identity: CallIdentity?, state: ProductCallState.State) {
        if let closedAudioCall {
            self.closedAudioCall = nil
            if identity == closedAudioCall && state == .active { recordFailure(.instability, code: 0) }
        }
        if state == .idle || (intent != nil && identity != nil && identity != intent) { invalidateEvidence() }
        if state == .idle, audioState == .returningToPhone { finishRelease(code: 0) }
        if state == .idle, audioState == .returnUnconfirmed {
            audioState = .phoneControlled
            if failure == .returnUnconfirmed { failure = nil }
        }
    }
    func observeExternalHeadsets(_ addresses: Set<String>?) {
        let external = addresses.map {
            Set($0.map(HandsFreeConnectionPolicy.normalizedAddress)).subtracting(
                Set(localAdapterAddress.map { [HandsFreeConnectionPolicy.normalizedAddress($0)] } ?? []))
        }
        guard let external else { return }
        if lastHeadsetEvidence != external || (handsFree != nil && !external.isEmpty) { apply(scan()) }
        if !external.intersection(macAudioAddresses).isEmpty {
            let attempted = intent != nil || handsFree != nil
            if attempted {
                trace(.policy, reason: .external)
            }
            evidenceAddresses = nil
            evidenceAt = nil
            intent = nil
            if attempted { failure = .externalHeadset }
            release(preservingPhoneAudioSelection: true)
        } else if failure == .externalHeadset || failure == .staleEvidence {
            failure = nil
        }
        lastHeadsetEvidence = external
    }
    private var decision: HandsFreeConnectionPolicy {
        let (call, _) = callObservation?() ?? (.unknown, nil)
        return .evaluate(
            automaticEnabled: automaticConnectionEnabled, explicitRequest: intent != nil,
            callState: call, observationAge: 0,
            macAudioDevices: macAudioAddresses, phoneAudioDevices: evidenceAddresses,
            automaticFailures: max(reconnectPolicy.failures, reconnectPolicy.attempts >= 3 ? 3 : 0),
            ownsCallAudio: audioState == .macConfirmed, localAdapterAddress: localAdapterAddress)
    }
    @discardableResult func permitsMacAudio() -> Bool {
        guard canOwnHandsFree, permitsAction(), !isTerminating else {
            failure = canOwnHandsFree ? .disabled : .ownerUnavailable
            return false
        }
        return decision.allowConnect && !reconnectPolicy.isSuspendedByUser
    }
    var panelConnectionDecision: HandsFreeConnectionPolicy { decision }
    var panelMacAudioAvailable: Bool { canOwnHandsFree && selectedPhoneID != nil && permitsAction() }
    var panelUsesMacAudio: Bool { audioState == .macConfirmed && scoConnected }
    @discardableResult func connect() -> Bool {
        guard !isTerminating, audioState != .returningToPhone else { return false }
        if state == .connecting || state == .ready { return intent != nil && permitsAction() }
        guard permitsMacAudio(), let address = selectedPhoneID else {
            let reason: V2BluetoothReason =
                if failure == .externalHeadset { .external } else {
                    switch decision.reason {
                    case .allowed: .owner
                    case .disabled: .disabled
                    case .noCall: .noCall
                    case .sharedHeadset: .external
                    case .failuresExhausted: .instability
                    default: .stale
                    }
                }
            if failure == nil { failure = selectedPhoneID == nil ? .setup(-1) : .staleEvidence }
            trace(.policy, reason: reason)
            return false
        }
        guard acquireOwnership() else {
            failure = .ownerUnavailable
            return false
        }
        reconnectPolicy.recordAttempt()
        guard let channel = factory(address) else {
            recordFailure(.setup(-1), code: -1)
            releaseOwnershipIfIdle()
            return false
        }
        let id = UUID()
        connectionID = id
        connectedAt = nil
        handsFree = channel
        state = .connecting
        audioState = .requestingMac
        failure = nil
        diagnostic(.counter, code: 0)
        trace(.hfp)
        channel.onEvent = { [weak self] event in self?.receive(event, id: id) }
        channel.connect()
        timeoutTask?.cancel()
        timeoutTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard let self, connectionID == id, audioState == .requestingMac else { return }
            recordFailure(.timeout, code: -4)
            release()
        }
        return true
    }
    func receive(_ event: HandsFreeChannelEvent, id: UUID) {
        if case .disconnected = event, retiring.removeValue(forKey: id) != nil {
            retirementTasks.removeValue(forKey: id)?.cancel()
            releaseOwnershipIfIdle()
            return
        }
        guard id == connectionID, handsFree != nil else { return }
        switch event {
        case .connected(let code):
            guard code == 0 else {
                recordFailure(.setup(code), code: code)
                release()
                return
            }
            guard intent != nil, permitsAction() else {
                release()
                return
            }
            state = .ready
            connectedAt = now()
            diagnostic(.recovered, code: 0)
            trace(.hfp, code: code)
            routeAudioToMac()
        case .disconnected(let code):
            recordDisconnect(code)
            scoStatus = L10n.render("Mac 통화 소리 꺼짐")
            handsFree = nil
            scoConnected = false
            state = .idle
            audioState = .phoneControlled
            intent = nil
            trace(.teardown, code: code)
            timeoutTask?.cancel()
            timeoutTask = nil
            releaseOwnershipIfIdle()
        case .audioOpened(let code):
            guard code == 0 else {
                recordFailure(.audio(code), code: code)
                release()
                return
            }
            guard intent != nil, permitsAction(), audioState == .requestingMac else {
                release()
                return
            }
            scoConnected = true
            audioState = .macConfirmed
            scoStatus = L10n.render("Mac으로 통화 중")
            timeoutTask?.cancel()
            timeoutTask = nil
            diagnostic(.recovered, code: 0)
            trace(.sco, code: code)
        case .audioClosed(let code):
            scoConnected = false
            if audioState != .returningToPhone {
                recordDisconnect(code)
                intent = nil
                evidenceAt = nil
                evidenceAddresses = nil
            }
            finishRelease(code: code)
        }
    }
    func disconnect() {
        reconnectPolicy.suspendByUser()
        automaticConnectionPaused = true
        release()
    }
    private func release(preservingPhoneAudioSelection: Bool = false) {
        audioRequestGeneration = UUID()
        pendingAudioRequest = nil
        intent = nil
        evidenceAt = nil
        evidenceAddresses = nil
        guard audioState != .returningToPhone else { return }
        timeoutTask?.cancel()
        timeoutTask = nil
        guard let channel = handsFree else { return }
        if scoConnected || audioState == .macConfirmed {
            audioState = .returningToPhone
            if preservingPhoneAudioSelection { channel.disconnectAudio() } else { channel.audioToPhone() }
            let id = connectionID
            timeoutTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let self, connectionID == id, audioState == .returningToPhone else { return }
                finishRelease(code: -4)
            }
        } else {
            finishRelease(code: 0)
        }
    }
    private func finishRelease(code: Int) {
        let unconfirmed = audioState == .returningToPhone && code != 0 && callObservation?().0 != .idle
        timeoutTask?.cancel()
        timeoutTask = nil
        _ = recordStableConnectionIfEligible()
        connectedAt = nil
        let old = handsFree
        let retiredID = connectionID
        handsFree = nil
        if let old { retiring[connectionID] = old }
        connectionID = UUID()
        scoConnected = false
        state = .idle
        audioState = unconfirmed ? .returnUnconfirmed : .phoneControlled
        if unconfirmed { failure = .returnUnconfirmed }
        scoStatus = L10n.render("Mac 통화 소리 꺼짐")
        old?.disconnect()
        if old != nil { observeRetirement(retiredID) }
        releaseOwnershipIfIdle()
        diagnostic(.closed, code: code)
        trace(.teardown, reason: unconfirmed ? .timeout : code == 0 ? .none : .instability, code: code)
    }
    private func recordDisconnect(_ code: Int) {
        let stable = recordStableConnectionIfEligible()
        connectedAt = nil
        if code == 0 && (stable || audioState == .returningToPhone || normalCallEnded()) { return }
        if code == 0, audioState == .macConfirmed {
            closedAudioCall = intent
            return
        }
        recordFailure(.instability, code: code)
    }
    private func normalCallEnded() -> Bool {
        guard let (state, observedAt) = callObservation?(), state == .idle,
            let observedAt, Date().timeIntervalSince(observedAt) >= 0,
            Date().timeIntervalSince(observedAt) <= 5
        else { return false }
        return true
    }
    private func observeRetirement(_ id: UUID) {
        let sleep = retirementSleep
        retirementTasks[id] = Task { [weak self] in
            defer { self?.retirementTasks[id] = nil }
            for _ in 0..<20 {
                do { try await sleep(.milliseconds(250)) } catch { return }
                guard let self, !Task.isCancelled, retiring[id] != nil else { return }
                reconcileRetiredChannels()
            }
        }
    }
    private func reconcileRetiredChannels() {
        let completed = retiring.filter { $0.value.retirementIsComplete }.map(\.key)
        guard !completed.isEmpty else { return }
        for id in completed {
            retiring.removeValue(forKey: id)
            retirementTasks.removeValue(forKey: id)?.cancel()
        }
        releaseOwnershipIfIdle()
    }
    private func releaseOwnershipIfIdle() {
        if handsFree == nil && retiring.isEmpty { releaseOwnership() }
    }
    private func recordStableConnectionIfEligible() -> Bool {
        guard let connectedAt, now() - connectedAt >= 30 else { return false }
        reconnectPolicy.recordSuccess(stableFor: now() - connectedAt)
        automaticConnectionPaused = reconnectPolicy.isSuspendedByUser
        return true
    }
    private func recordFailure(_ reason: Failure, code: Int) {
        failure = reason
        reconnectPolicy.recordFailure()
        automaticConnectionPaused = reconnectPolicy.isSuspendedByUser
        diagnostic(.failure, code: code)
        trace(
            .policy, reason: reason == .instability ? .instability : reason == .timeout ? .timeout : .unavailable,
            code: code)
    }
    private func trace(_ phase: V2BluetoothPhase, reason: V2BluetoothReason = .none, code: Int = 0) {
        let time = now()
        if diagnosticStartedAt == nil { diagnosticStartedAt = time }
        let evidence = diagnosticEvidence
        func count(_ profile: String) -> Int64 {
            Int64(min(64, max(0, evidence?.profiles.first { $0.profile == profile }?.connectedCount ?? 0)))
        }
        let own = localAdapterAddress.map(HandsFreeConnectionPolicy.normalizedAddress)
        let addresses = Set((evidence?.externalAddresses ?? []).map(HandsFreeConnectionPolicy.normalizedAddress))
        let external = addresses.subtracting(Set(own.map { [$0] } ?? []))
        let age = evidenceAt.map { Int64(max(0, min(604_800_000, (time - $0) * 1000))) } ?? -1
        let initialAge = evidence?.profiles.map(\.ageMs).max() ?? 0
        guard
            let value = try? V2BluetoothTransition(
                phase: phase, reason: reason,
                elapsedMs: Int64(max(0, min(604_800_000, (time - (diagnosticStartedAt ?? time)) * 1000))),
                callAgeMs: age, profileAgeMs: age < 0 ? -1 : min(604_800_000, age + initialAge),
                readiness: evidence?.isFresh == true ? .ready : .unknown,
                hfpCount: count("hfp"), a2dpCount: count("a2dp"), leCount: count("le_audio"),
                selfPresent: evidence?.selfPresent ?? (own.map(addresses.contains) ?? false),
                externalPresent: !external.isEmpty,
                sharedPresent: !external.intersection(macAudioAddresses).isEmpty,
                hfpConnected: state == .ready, scoConnected: scoConnected,
                owner: canOwnHandsFree ? .main : .forwardedHelper, attempts: Int64(min(3, reconnectPolicy.attempts)),
                nativeCode: Int64(code))
        else { return }
        if let onDiagnostic { onDiagnostic(value) } else { Task { await ProductDiagnostics.shared.record(value) } }
    }
    private func diagnostic(_ event: V2DiagnosticEvent, code: Int) {
        guard
            let value = try? V2Diagnostic(
                category: .bluetooth, event: event,
                code: Int64(code),
                count: 1, lane: -1, byteCount: 0, lastFailureAgeSeconds: 0)
        else { return }
        Task { await ProductDiagnostics.shared.record(value) }
    }
    func accept() { requestPhoneAnswer?() }
    func hangUp() { requestPhoneEnd?() }
    func routeAudioToMac() {
        guard intent != nil, state == .ready, permitsAction() else { return }
        audioState = .requestingMac
        scoStatus = L10n.render("Mac 통화 소리 준비 중")
        handsFree?.audioToMac()
    }
    func finishCurrentCallAudio() { release() }
    func routeAudioToPhone() { release() }
    func refreshCalls() {}
    func openSoundSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
    func refreshAudioRoute() {
        let input = Self.defaultAudioDevice(selector: kAudioHardwarePropertyDefaultInputDevice)
        let output = Self.defaultAudioDevice(selector: kAudioHardwarePropertyDefaultOutputDevice)
        let next = MacAudioRoute(
            inputName: Self.audioDeviceName(input), outputName: Self.audioDeviceName(output),
            outputIsBluetooth: Self.isBluetoothAudioDevice(output))
        if audioRoute != next { audioRoute = next }
    }

    private static func defaultAudioDevice(selector: AudioObjectPropertySelector) -> AudioDeviceID {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        return status == noErr ? deviceID : 0
    }

    private static func audioDeviceName(_ deviceID: AudioDeviceID) -> String {
        guard deviceID != 0 else { return L10n.render("확인 불가") }
        var value: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, $0)
        }
        return status == noErr ? (value as String? ?? L10n.render("이름 없는 오디오 장치")) : L10n.render("확인 불가")
    }

    private static func isBluetoothAudioDevice(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceID != 0 else { return false }
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &transport) == noErr else {
            return false
        }
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
}

extension String {
    fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}
