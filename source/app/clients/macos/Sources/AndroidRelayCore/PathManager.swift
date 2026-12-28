import Foundation

extension V2ProductRequest {
    var isMaintenance: Bool {
        switch action {
        case "status", "watch": parameters["refreshStatus"] != .string("true")
        case "callState": parameters["audioEvidenceRequestID"] == nil
        case "relayPing", "relaySync", "smsReceipt", "mmsReceipt": true
        default: parameters["automaticContentRead"] == .string("true")
        }
    }
}

public final class PathManager: @unchecked Sendable {
    public static let directPayloadLimit = 65_536 - 56
    public enum Kind: Int, CaseIterable, Sendable {
        case usb, lan, wirelessADB, relayDirect, relayWSS
        var direct: Bool { self == .usb || self == .lan }
        public var heartbeatInterval: TimeInterval { self == .relayDirect || self == .relayWSS ? 5 : 1 }
        func heartbeatInterval(active: Bool) -> TimeInterval {
            active ? heartbeatInterval : (self == .relayDirect || self == .relayWSS ? 15 : 5)
        }
        public var diagnosticName: String {
            switch self {
            case .usb: "usb"
            case .lan: "native-lan-c2"
            case .wirelessADB: "wireless-adb"
            case .relayDirect: "native-direct"
            case .relayWSS: "wss-relay"
            }
        }
    }
    public struct Carrier: Equatable, Sendable {
        public let id: UUID
        public let kind: Kind
        public let serial: String?
        public init(id: UUID, kind: Kind, serial: String? = nil) {
            self.id = id
            self.kind = kind
            self.serial = serial
        }
    }
    private struct Provider {
        let generation = UUID()
        let carrier: Carrier
        let send: @Sendable (Data, V2RecordKind, @escaping @Sendable () -> Bool) async throws -> Void
        let heartbeat: @Sendable () async throws -> Void
        let lost: @Sendable () -> Void
        let maximumPayloadBytes: Int?
        var liveSince: TimeInterval?
        var lastReceived: TimeInterval
        var lastHeartbeat: TimeInterval
        var unansweredSince: TimeInterval?
        var restEndedAt: TimeInterval?
        var missedReply = false
        mutating func answered() {
            unansweredSince = nil
            restEndedAt = nil
            missedReply = false
        }
    }
    private let lock = NSLock()
    private let now: @Sendable () -> TimeInterval
    private let activity: @Sendable () -> RelayResourceActivity
    private var workUntil = -Double.infinity
    private var wasActive = true
    private var activatedAt = -Double.infinity
    private var revalidationStartedAt = -Double.infinity
    private var lastTickAt: TimeInterval?
    private var preferred: UUID?
    private var providers: [UUID: Provider] = [:]
    private var allowedKinds = Set(Kind.allCases)
    private var failedAt: [Kind: TimeInterval] = [:]
    private var selected: Carrier?
    private var selectedAt: TimeInterval = 0
    private static let restingStandbyInterval: TimeInterval = 60
    private static let standbyReply: TimeInterval = 0.5
    private var standbysRest = false
    private var peerMediaSelection: (id: UUID, at: TimeInterval)?
    private var handshakeRequired: Set<Kind> = []
    private var observers: [UUID: @Sendable (Carrier?) -> Void] = [:]
    private var timer: Task<Void, Never>?
    public init(now: @escaping @Sendable () -> TimeInterval = V2MonotonicClock.now) {
        self.now = now
        self.activity = { RelayResourceContext.shared.activity }
    }
    public init(
        now: @escaping @Sendable () -> TimeInterval,
        activity: @escaping @Sendable () -> RelayResourceActivity
    ) {
        self.now = now
        self.activity = activity
    }
    public func prefer(_ kind: Kind?) throws {
        try lock.withLock {
            if let kind {
                guard
                    let provider = providers.values.filter({ $0.carrier.kind == kind && $0.liveSince != nil }).min(
                        by: Self.ranksBefore)
                else { throw V2Error.closed }
                preferred = provider.carrier.id
            } else {
                preferred = nil
            }
        }
        select()
    }
    private func active(at time: TimeInterval, _ value: RelayResourceActivity) -> Bool {
        return value.mirrorOpen || (!value.lowPower && value.macActive) || time < workUntil
    }
    private func interval(_ kind: Kind, active: Bool) -> TimeInterval {
        kind.heartbeatInterval(active: active)
    }
    deinit { timer?.cancel() }
    public var current: Carrier? { lock.withLock { selected } }
    public var available: [Carrier] { lock.withLock { providers.values.filter { $0.liveSince != nil }.map(\.carrier) } }
    @discardableResult public func observe(_ observer: @escaping @Sendable (Carrier?) -> Void) -> UUID {
        let id = UUID()
        let value = lock.withLock {
            observers[id] = observer
            return selected
        }
        observer(value)
        return id
    }
    public func removeObserver(_ id: UUID) { _ = lock.withLock { observers.removeValue(forKey: id) } }
    public func setAllowedKinds(_ kinds: Set<Kind>) {
        let retired = lock.withLock { () -> [Provider] in
            allowedKinds = kinds
            let retired = providers.values.filter { !kinds.contains($0.carrier.kind) }
            for provider in retired { providers.removeValue(forKey: provider.carrier.id) }
            if let media = peerMediaSelection, providers[media.id] == nil { peerMediaSelection = nil }
            if providers.isEmpty {
                timer?.cancel()
                timer = nil
            }
            return retired
        }
        select()
        retired.forEach { $0.lost() }
    }
    public func connect(
        _ carrier: Carrier, live: Bool = false,
        send: @escaping @Sendable (Data, V2RecordKind) async throws -> Void,
        heartbeat: @escaping @Sendable () async throws -> Void,
        lost: @escaping @Sendable () -> Void
    ) {
        connectValidated(
            carrier, live: live,
            send: { bytes, kind, _ in try await send(bytes, kind) }, heartbeat: heartbeat, lost: lost)
    }
    public func connectValidated(
        _ carrier: Carrier, live: Bool = false,
        maximumPayloadBytes: Int? = nil,
        send: @escaping @Sendable (Data, V2RecordKind, @escaping @Sendable () -> Bool) async throws -> Void,
        heartbeat: @escaping @Sendable () async throws -> Void,
        lost: @escaping @Sendable () -> Void
    ) {
        let admitted = lock.withLock { () -> Bool in
            guard allowedKinds.contains(carrier.kind) else { return false }
            let at = now()
            providers[carrier.id] = Provider(
                carrier: carrier, send: send, heartbeat: heartbeat, lost: lost,
                maximumPayloadBytes: maximumPayloadBytes,
                liveSince: live ? at : nil, lastReceived: at, lastHeartbeat: -.infinity)
            if timer == nil {
                lastTickAt = at
                timer = Task { [weak self] in
                    while !Task.isCancelled {
                        self?.tick()
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                        if self == nil { return }
                    }
                }
            }
            return true
        }
        if !admitted {
            lost()
            return
        }
        select()
    }
    public func received(on id: UUID) {
        lock.withLock {
            guard providers[id] != nil else { return }
            let at = now()
            providers[id]?.lastReceived = at
            providers[id]?.answered()
            if providers[id]?.liveSince == nil { providers[id]?.liveSince = at }
        }
        select()
    }
    func receivedMedia(on id: UUID) {
        let changed = lock.withLock {
            guard providers[id]?.liveSince != nil else { return false }
            providers[id]?.answered()
            workUntil = now() + 5
            let changed = peerMediaSelection?.id != id
            if changed { peerMediaSelection = (id, now()) }
            return changed
        }
        if changed { select() }
    }
    func mediaEnded() {
        lock.withLock { peerMediaSelection = nil }
        select()
    }
    public func requireHandshake(on kind: Kind) { lock.withLock { _ = handshakeRequired.insert(kind) } }
    public func takeRequiredHandshake(on kind: Kind) -> Bool {
        lock.withLock {
            guard handshakeRequired.contains(kind), selected == nil || kind.rawValue <= selected!.kind.rawValue else {
                return false
            }
            handshakeRequired.remove(kind)
            return true
        }
    }
    public func contains(_ id: UUID) -> Bool { lock.withLock { providers[id] != nil } }
    public func down(_ id: UUID) { down(id, generation: nil) }
    private func down(_ id: UUID, generation: UUID?) {
        let old = lock.withLock { () -> Provider? in
            if let generation, providers[id]?.generation != generation { return nil }
            let old = providers.removeValue(forKey: id)
            if let old { failedAt[old.carrier.kind] = now() }
            if peerMediaSelection?.id == id { peerMediaSelection = nil }
            if providers.isEmpty {
                timer?.cancel()
                timer = nil
            }
            return old
        }
        select()
        old?.lost()
    }
    public func probeNow() {
        lock.withLock {
            for id in providers.keys { providers[id]?.lastHeartbeat = -.infinity }
        }
        tick()
    }
    private func promotionAllowed(_ provider: Provider, at: TimeInterval) -> Bool {
        guard let failed = failedAt[provider.carrier.kind], at - failed < 10,
            let since = provider.liveSince
        else { return true }
        return at - since >= (provider.carrier.kind == .usb ? 1 : 2)
    }
    private func updateStandbyRest(at time: TimeInterval) {
        let rest = selected.flatMap { providers[$0.id] }.map { $0.carrier.kind.direct && !$0.missedReply } ?? false
        guard rest != standbysRest else { return }
        standbysRest = rest
        guard !rest else { return }
        for (id, provider) in providers where !provider.carrier.kind.direct && provider.liveSince != nil {
            providers[id]?.lastHeartbeat = -.infinity
            if provider.unansweredSince == nil {
                providers[id]?.unansweredSince = time
                providers[id]?.restEndedAt = time
            }
        }
    }
    public func tick() {
        let work = lock.withLock {
            () -> (dead: [(UUID, UUID)], beats: [(UUID, UUID, @Sendable () async throws -> Void)]) in
            let at = now()
            if let lastTickAt, at - lastTickAt > 2 { revalidationStartedAt = at }
            lastTickAt = at
            var dead: [(UUID, UUID)] = []
            var beats: [(UUID, UUID, @Sendable () async throws -> Void)] = []
            let screen = activity()
            let active = active(at: at, screen)
            if active && !wasActive { activatedAt = at }
            wasActive = active
            if let current = selected.flatMap({ providers[$0.id] }), current.unansweredSince != nil,
                at - current.lastHeartbeat >= interval(current.carrier.kind, active: active)
            {
                providers[current.carrier.id]?.missedReply = true
                updateStandbyRest(at: at)
            }
            for (id, provider) in providers {
                let selectedActive = active && selected?.id == id
                let resting =
                    standbysRest && !provider.carrier.kind.direct && provider.liveSince != nil && selected?.id != id
                    && provider.unansweredSince == nil
                let interval =
                    resting ? Self.restingStandbyInterval : interval(provider.carrier.kind, active: selectedActive)
                let evidence = max(provider.lastReceived, (provider.restEndedAt ?? -.infinity) - interval)
                let since = max(
                    revalidationStartedAt,
                    selectedActive ? max(provider.lastReceived, activatedAt, selectedAt) : evidence)
                if !resting && at - since >= interval * 3 {
                    dead.append((id, provider.generation))
                } else if at - provider.lastHeartbeat >= interval
                    || (selectedActive && screen.mirrorVisible && !screen.lowPower
                        && at - max(provider.lastReceived, provider.lastHeartbeat) >= 1)
                {
                    providers[id]?.lastHeartbeat = at
                    providers[id]?.unansweredSince = provider.unansweredSince ?? at
                    if resting { providers[id]?.restEndedAt = at }
                    beats.append((id, provider.generation, provider.heartbeat))
                }
            }
            return (dead, beats)
        }
        work.dead.forEach { down($0.0, generation: $0.1) }
        select()
        for (id, generation, heartbeat) in work.beats {
            Task { [weak self] in do { try await heartbeat() } catch { self?.down(id, generation: generation) } }
        }
    }
    private static func ranksBefore(_ lhs: Provider, _ rhs: Provider) -> Bool {
        if lhs.carrier.kind != rhs.carrier.kind { return lhs.carrier.kind.rawValue < rhs.carrier.kind.rawValue }
        if lhs.liveSince != rhs.liveSince { return (lhs.liveSince ?? -.infinity) > (rhs.liveSince ?? -.infinity) }
        if lhs.lastReceived != rhs.lastReceived { return lhs.lastReceived > rhs.lastReceived }
        return lhs.carrier.id.uuidString < rhs.carrier.id.uuidString
    }
    private func select() {
        let publication = lock.withLock { () -> (Carrier?, [@Sendable (Carrier?) -> Void])? in
            let at = now()
            defer { updateStandbyRest(at: at) }
            let currentIsLive = selected.flatMap { providers[$0.id]?.liveSince } != nil
            var eligible = providers.values.filter {
                $0.liveSince != nil && (!currentIsLive || $0.carrier.id == selected?.id || promotionAllowed($0, at: at))
            }
            let answering = eligible.filter { provider in
                (provider.carrier.id == selected?.id && provider.restEndedAt == nil)
                    || provider.unansweredSince.map { at - $0 < Self.standbyReply } ?? true
            }
            if !answering.isEmpty { eligible = answering }
            let best = eligible.min(by: Self.ranksBefore)
            var next = best?.carrier
            if best?.carrier.kind != .usb, let media = peerMediaSelection, let peer = providers[media.id],
                eligible.contains(where: { $0.carrier.id == media.id })
            {
                if let better = eligible.filter({
                    ($0.carrier.kind.rawValue < peer.carrier.kind.rawValue
                        || ($0.carrier.kind == peer.carrier.kind
                            && ($0.liveSince ?? -.infinity) > (peer.liveSince ?? -.infinity)))
                        && (($0.liveSince ?? -.infinity) > media.at || $0.lastReceived >= media.at + 1)
                }).min(by: Self.ranksBefore) {
                    next = better.carrier
                } else {
                    next = peer.carrier
                }
            }
            if let preferred, let chosen = eligible.first(where: { $0.carrier.id == preferred }) {
                next = chosen.carrier
            }
            guard next != selected else { return nil }
            selected = next
            selectedAt = at
            if let next { providers[next.id]?.lastHeartbeat = at - next.kind.heartbeatInterval }
            return (next, Array(observers.values))
        }
        if let (value, callbacks) = publication { callbacks.forEach { $0(value) } }
    }
    public func send(
        _ bytes: Data, kind: V2RecordKind, maintenance: Bool = false,
        while valid: @escaping @Sendable () -> Bool = { true },
        progress: (@Sendable (Carrier, Bool) -> Void)? = nil
    ) async throws {
        if kind != .ping && kind != .pong && !maintenance { lock.withLock { workUntil = now() + 5 } }
        while valid(),
            let provider = try lock.withLock({ () throws -> Provider? in
                func fits(_ value: Provider) -> Bool { value.maximumPayloadBytes.map { bytes.count <= $0 } ?? true }
                if let chosen = selected.flatMap({ providers[$0.id] }), fits(chosen) { return chosen }
                let live = providers.values.filter { $0.liveSince != nil }
                if let other = live.filter(fits).min(by: Self.ranksBefore) { return other }
                if !live.isEmpty { throw V2Error.size }
                return nil
            })
        {
            do {
                progress?(provider.carrier, false)
                try await provider.send(bytes, kind, valid)
                progress?(provider.carrier, true)
                return
            } catch is CancellationError { throw CancellationError() } catch let error as RelayControlSocketWriteError {
                if kind == .screenControl { throw error }
                throw ProductError.notConnected
            } catch { down(provider.carrier.id, generation: provider.generation) }
        }
        if !valid() { throw CancellationError() }
        throw ProductError.notConnected
    }
    public func observeGatewayPath(_ observer: @escaping @Sendable (GatewayPhysicalPath?) -> Void)
        -> @Sendable () -> Void
    {
        let id = observe { [weak self] _ in observer(self?.gatewayPhysicalPath) }
        return { [weak self] in self?.removeObserver(id) }
    }
    public var gatewayPhysicalPath: GatewayPhysicalPath? {
        switch current?.kind {
        case .usb: .localC2
        case .lan, .wirelessADB: .localNetworkC2
        case .relayDirect: .directUDP
        case .relayWSS: .publicRelay
        case nil: nil
        }
    }
    public var diagnostics: [String: String] {
        let route = current?.kind.diagnosticName ?? "disconnected"
        return ["route": route, "controlRoute": route, "bulkRoute": route]
    }
}
