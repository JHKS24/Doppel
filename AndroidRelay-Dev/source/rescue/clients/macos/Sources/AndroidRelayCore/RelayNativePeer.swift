import Foundation
import RelayRTC

struct RelayNativeEvent: Sendable {
    let session: String
    let kind: Int32
    let lane: Int32
    let first: String
    let second: String
    let bytes: Data
    let value: UInt64
    let arrivedAt: TimeInterval
    var association: Int32 = 0
}

struct RelayNativeReceiveLag {
    private var session: String?
    private var count: UInt64 = 0
    private var maximum = 0.0
    private var controlMaximum = 0.0
    private var videoMaximum = 0.0
    mutating func record(_ event: RelayNativeEvent, now: TimeInterval) {
        guard event.kind == 5, event.arrivedAt.isFinite, now.isFinite, now >= event.arrivedAt else { return }
        if session != event.session {
            self = .init()
            session = event.session
        }
        let lag = (now - event.arrivedAt) * 1_000
        count = count == .max ? count : count + 1
        maximum = max(maximum, lag)
        if event.lane == 0 { controlMaximum = max(controlMaximum, lag) }
        if event.lane == 3 { videoMaximum = max(videoMaximum, lag) }
    }
    mutating func takeFields(session expected: String) -> [String: String] {
        guard session == expected else { return [:] }
        let fields = [
            "nativeReceiveSampleCount": String(count), "nativeCallbackToActorMaxMs": String(maximum),
            "nativeControlCallbackToActorMaxMs": String(controlMaximum),
            "nativeVideoCallbackToActorMaxMs": String(videoMaximum),
        ]
        count = 0
        maximum = 0
        controlMaximum = 0
        videoMaximum = 0
        return fields
    }
}

enum RelayInboundEvent: Sendable {
    case webSocket(Data)
    case relayControl(Data)
    case native(RelayNativeEvent)
    case googleControl(generation: String, bytes: Data)
    case controlSocket(generation: String, bytes: Data)
    var byteCount: Int {
        switch self {
        case .webSocket(let bytes), .relayControl(let bytes): bytes.count
        case .native(let value): value.bytes.count + value.first.utf8.count + value.second.utf8.count + 64
        case .googleControl(let generation, let bytes), .controlSocket(let generation, let bytes):
            generation.utf8.count + bytes.count + 32
        }
    }
}

final class RelayInboundQueue: @unchecked Sendable {
    static let maximumBytes = 64 * 1024 * 1024
    typealias Arrival = (event: RelayInboundEvent, receivedAt: TimeInterval)
    private let queue = RelayDeliveryQueue<Arrival>()
    private let lock = NSLock()
    private var bytes = 0
    func offer(_ event: RelayInboundEvent, receivedAt: TimeInterval? = nil) {
        let arrival: TimeInterval
        if case .native(let packet) = event {
            arrival = packet.arrivedAt
        } else {
            arrival = receivedAt ?? V2MonotonicClock.now()
        }
        let fits = lock.withLock {
            bytes += event.byteCount
            return bytes <= Self.maximumBytes
        }
        if fits { queue.offer((event, arrival)) } else { finish(.notConnected) }
    }
    func next() async throws -> RelayInboundEvent { try await nextArrival().event }
    func nextArrival() async throws -> Arrival {
        let arrival = try await queue.next()
        lock.withLock { bytes -= arrival.event.byteCount }
        return arrival
    }
    func finish(_ error: RelayWebSocketError) { queue.finish(error) }
}

private final class RelayRTCCallbackContext {
    let session: String
    let inbox: RelayInboundQueue
    let writable: RelayCapacitySignal
    let association: Int32
    init(session: String, inbox: RelayInboundQueue, writable: RelayCapacitySignal, association: Int32) {
        self.session = session
        self.inbox = inbox
        self.writable = writable
        self.association = association
    }
}

final class RelayNativePeer: @unchecked Sendable {
    static let format = "native-rtc-e2e-v1"
    static var retirementIdle: Bool { RelayNativeRetirement.shared.isIdle }
    static var retirementAge: TimeInterval { RelayNativeRetirement.shared.age }
    let writable: RelayCapacitySignal
    let split: Bool
    let expiring: Bool
    private var video: RelayNativePeer?
    private var handle: OpaquePointer?
    private var context: UnsafeMutableRawPointer?

    init(
        session: String, inbox: RelayInboundQueue, profile: Int32 = 0, split: Bool = false, expiring: Bool = false,
        sharedWritable: RelayCapacitySignal? = nil
    ) throws {
        self.split = split
        self.expiring = expiring
        guard !expiring || split else { throw V2Error.invalid }
        writable = sharedWritable ?? RelayCapacitySignal()
        let selectedProfile: Int32 = split ? 1 : profile
        let opaque = Unmanaged.passRetained(
            RelayRTCCallbackContext(
                session: session, inbox: inbox, writable: writable,
                association: selectedProfile == 3 ? 2 : selectedProfile)
        ).toOpaque()
        context = opaque
        handle = "stun:stun.cloudflare.com:3478".withCString { address in
            var server: UnsafePointer<CChar>? = address
            return ar_rtc_create_profile_v1(
                1, &server, 1, selectedProfile,
                { context, event, lane, first, second, bytes, count, value in
                    guard let context else { return }
                    let owner = Unmanaged<RelayRTCCallbackContext>.fromOpaque(context).takeUnretainedValue()
                    if event == 8 {
                        owner.writable.signal(lane)
                        return
                    }
                    let arrivedAt = event == 5 ? V2MonotonicClock.now() : 0
                    owner.inbox.offer(
                        .native(
                            RelayNativeEvent(
                                session: owner.session, kind: event, lane: lane,
                                first: first.map(String.init(cString:)) ?? "",
                                second: second.map(String.init(cString:)) ?? "",
                                bytes: bytes.map { Data(bytes: $0, count: count) } ?? Data(), value: value,
                                arrivedAt: arrivedAt, association: owner.association)))
                }, opaque)
        }
        if handle == nil {
            close()
            throw RelayWebSocketError.peerUnavailable
        }
        if split {
            do {
                video = try RelayNativePeer(
                    session: session, inbox: inbox, profile: expiring ? 3 : 2, sharedWritable: writable)
            } catch {
                close()
                throw error
            }
        }
    }

    func start() -> Int32 {
        let result = ar_rtc_start(handle)
        return result == 0 ? (video?.start() ?? 0) : result
    }
    func description(_ sdp: String, type: String, association: Int32 = 0) -> Int32 {
        if association == 2 { return video?.description(sdp, type: type) ?? -2 }
        guard association == (split ? 1 : 0) else { return -2 }
        return ar_rtc_set_description(handle, sdp, type)
    }
    func candidate(_ candidate: String, mid: String, association: Int32 = 0) -> Int32 {
        if association == 2 { return video?.candidate(candidate, mid: mid) ?? -2 }
        guard association == (split ? 1 : 0) else { return -2 }
        return ar_rtc_add_candidate(handle, candidate, mid)
    }
    func send(_ bytes: Data, lane: Int32) -> Int32 {
        if split && lane == 3 { return video?.send(bytes, lane: lane) ?? -1 }
        return bytes.withUnsafeBytes { ar_rtc_send(handle, lane, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
    }
    func bufferedAmount(lane: Int32) -> Int32 {
        split && lane == 3 ? (video?.bufferedAmount(lane: lane) ?? -1) : ar_rtc_buffered_amount(handle, lane)
    }
    func statistics() -> ar_rtc_statistics? {
        var value = ar_rtc_statistics()
        return ar_rtc_get_statistics(handle, &value) == 0 ? value : nil
    }
    func trafficTotals() -> ApplicationTrafficTotals? {
        guard let control = statistics() else { return nil }
        if !split { return .init(sentBytes: control.bytes_sent, receivedBytes: control.bytes_received) }
        guard let video = video?.statistics() else { return nil }
        let sent = control.bytes_sent.addingReportingOverflow(video.bytes_sent)
        let received = control.bytes_received.addingReportingOverflow(video.bytes_received)
        guard !sent.overflow, !received.overflow else { return nil }
        return .init(sentBytes: sent.partialValue, receivedBytes: received.partialValue)
    }
    func laneMetricsFields(lane: Int32, prefix: String) -> [String: String] {
        if split && lane == 3 { return video?.laneMetricsFields(lane: lane, prefix: prefix) ?? [:] }
        var send = ar_rtc_send_metrics_v1()
        var receive = ar_rtc_receive_metrics_v1()
        guard ar_rtc_get_send_metrics_v1(handle, lane, &send) == 0,
            ar_rtc_get_receive_metrics_v1(handle, lane, &receive) == 0
        else { return [:] }
        return [
            "\(prefix)SendAccepted": String(send.accepted_count),
            "\(prefix)SendImmediate": String(send.immediate_count),
            "\(prefix)SendBuffered": String(send.buffered_count),
            "\(prefix)SendQueueFull": String(send.queue_full_count),
            "\(prefix)SendUnavailable": String(send.unavailable_count),
            "\(prefix)SendStartedNativeNs": String(send.last_started_ns),
            "\(prefix)SendCompletedNativeNs": String(send.last_completed_ns),
            "\(prefix)SendLastSize": String(send.last_size),
            "\(prefix)SendMutexWaitUs": String(send.last_mutex_wait_ns / 1_000),
            "\(prefix)SendMutexWaitLifetimeMaxUs": String(send.max_mutex_wait_ns / 1_000),
            "\(prefix)LibrarySendUs": String(send.last_library_send_ns / 1_000),
            "\(prefix)LibrarySendLifetimeMaxUs": String(send.max_library_send_ns / 1_000),
            "\(prefix)SendBufferedBefore": String(send.last_buffered_before),
            "\(prefix)SendBufferedAfter": String(send.last_buffered_after),
            "\(prefix)SendLastResult": String(send.last_result),
            "\(prefix)ReceiveCallbacks": String(receive.callback_count),
            "\(prefix)ReceiveBytes": String(receive.bytes_received),
            "\(prefix)ReceiveLastNativeNs": String(receive.last_callback_ns),
        ]
    }
    func sctpProcessMetricsFields() -> [String: String] {
        var value = ar_rtc_sctp_process_metrics_v1()
        guard ar_rtc_get_sctp_process_metrics_v1(handle, &value) == 0 else { return [:] }
        return [
            "sctpProcessT3DataTimeoutsTotal": String(value.t3_data_timeouts_total),
            "sctpProcessRetransmittedDataChunksTotal": String(value.retransmitted_data_chunks_total),
            "sctpProcessFastRetransmittedDataChunksTotal": String(value.fast_retransmitted_data_chunks_total),
            "sctpProcessDefaultMinRtoMs": String(value.default_min_rto_ms),
            "sctpProcessDefaultInitialRtoMs": String(value.default_initial_rto_ms),
            "sctpProcessSampledNativeNs": String(value.sampled_at_ns),
            "sctpProcessCounterBits": "32",
        ]
    }
    func connectivityFields() -> [String: String]? {
        guard let value = statistics() else { return nil }
        let local = (1...4).contains(value.local_candidate_type) ? value.local_candidate_type : 0
        let remote = (1...4).contains(value.remote_candidate_type) ? value.remote_candidate_type : 0
        let pair = local != 0 && remote != 0
        var fields = [
            "candidatePairObserved": String(pair),
            "selectedLocalCandidateType": String(local), "selectedRemoteCandidateType": String(remote),
            "selectedPairUDP": String(pair && value.udp != 0),
            "sctpBytesSent": String(value.bytes_sent), "sctpBytesReceived": String(value.bytes_received),
        ]
        if (0...5).contains(value.state) { fields["nativeSnapshotStateCode"] = String(value.state) }
        if value.rtt_milliseconds > 0 { fields["sctpRTTMilliseconds"] = String(value.rtt_milliseconds) }
        return fields
    }
    func videoConnectivityFields() -> [String: String] {
        guard split, let fields = video?.connectivityFields() else { return [:] }
        return Dictionary(
            uniqueKeysWithValues: fields.map {
                ("videoAssociation" + $0.key.prefix(1).uppercased() + $0.key.dropFirst(), $0.value)
            })
    }
    func close() {
        video?.close()
        video = nil
        writable.close()
        guard handle != nil || context != nil else { return }
        let resources = RelayNativeResources(handle: handle, context: context)
        handle = nil
        context = nil
        RelayNativeRetirement.shared.submit { resources.destroy() }
    }
    deinit { close() }
}

private final class RelayNativeResources: @unchecked Sendable {
    let handle: OpaquePointer?
    let context: UnsafeMutableRawPointer?
    init(handle: OpaquePointer?, context: UnsafeMutableRawPointer?) {
        self.handle = handle
        self.context = context
    }
    func destroy() {
        if let handle { ar_rtc_destroy(handle) }
        if let context { Unmanaged<RelayRTCCallbackContext>.fromOpaque(context).release() }
    }
}

final class RelayNativeRetirement: @unchecked Sendable {
    static let shared = RelayNativeRetirement()
    private let lock = NSLock()
    private let worker = DispatchQueue(label: "local.androidrelay.native-retirement")
    private var pending = 0
    private var oldest: TimeInterval?
    var age: TimeInterval { lock.withLock { oldest.map { max(0, V2MonotonicClock.now() - $0) } ?? 0 } }
    var isIdle: Bool { lock.withLock { pending == 0 } }
    func submit(_ operation: @escaping @Sendable () -> Void) {
        lock.withLock {
            if pending == 0 { oldest = V2MonotonicClock.now() }
            pending += 1
        }
        worker.async { [self] in
            operation()
            lock.withLock {
                pending -= 1
                if pending == 0 { oldest = nil }
            }
        }
    }
}

actor RelayPeerCooldown {
    static let shared = RelayPeerCooldown()
    private var failedUntil: [String: TimeInterval] = [:]
    func permits(_ channel: String) -> Bool { (failedUntil[channel] ?? 0) < ProcessInfo.processInfo.systemUptime }
    func failed(_ channel: String) {
        let now = ProcessInfo.processInfo.systemUptime
        failedUntil = failedUntil.filter { $0.value > now }
        failedUntil[channel] = now + 5
    }
}
