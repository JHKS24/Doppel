import AndroidRelayCore
import Foundation

enum RecordedUnlockFailure: UInt32, Error, CaseIterable, Sendable {
    case unavailable = 1, geometryUnavailable, geometryChanged, inexactRecording, unsupportedInput
    case invalidRecording, storage, timeout, disconnected, userInput, screenChanged, verificationUnavailable,
        stillLocked, cancelled
    case screenUnknown, screenOff, alreadyUnlocked, serverConflict
}
enum RecordedUnlockActivity: Equatable, Sendable {
    case idle, recording(stepCount: Int), saved, failed(RecordedUnlockFailure), needsRerecord
    case replaying, replayed, skipped
}

@MainActor struct RecordedUnlockWindow {
    let openID: UUID
    let ownerID: UUID
    let deviceID: String
    var foreignServer = false
    let send: (RecordedUnlockPacket) throws -> Void
}

@MainActor final class ScrcpyRecordedUnlock: RecordedUnlockPort {
    @MainActor struct Environment {
        var window: () -> RecordedUnlockWindow?
        var access: (String) -> MirrorLabUnlockAccess
        var phone: (String) async throws -> PhoneControlWireState
        var now: () -> Double = { ProcessInfo.processInfo.systemUptime }
        var sleep: (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
        var changed: () -> Void = { MirrorLabUnlockPreferences.postChange() }
        var protectMemory: () -> Bool = { RecordedUnlockMemory.disableCoreDumps() }
    }
    private let environment: Environment
    private let privateMemoryReady: Bool
    private(set) var activity: RecordedUnlockActivity = .idle
    private var stateDevice: String?
    private var openID: UUID?
    private var observedOwner: UUID?
    private var attempted = false
    private var waitingForInteractive: (openID: UUID, ownerID: UUID, deviceID: String)?
    private var automaticOperation = false
    private var stopRequested = false
    private var saving = false
    private var operation: UUID?
    private var task: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var window: RecordedUnlockWindow?
    private var token: UInt64 = 0
    private var userEpoch: UInt32 = 0
    private var geometry: RecordedUnlockGeometry?
    private var document: MirrorLabUnlockMacroDocument?
    private var recordingPath = MirrorLabUnlockPath.normal
    private var recordingTouch = false
    private var recordingUsedTouch = false
    private var recordingKeys = Set<Int>()
    private var recordingCompleted = false
    private var replayPath = MirrorLabUnlockPath.normal
    private var segmentEnding = false
    private var pending:
        (op: RecordedUnlockPacket.Op, sequence: UInt32, reply: CheckedContinuation<RecordedUnlockPacket, Error>)?
    private var presses = 0
    private var phoneRead: (id: UUID, presses: Int, task: Task<PhoneControlWireState, Error>)?
    private var lastPhone: (at: Double, presses: Int, value: PhoneControlWireState)?
    private var replyDeadline: Task<Void, Never>?
    private var missedUnlocks: [String: Int] = [:]
    init(environment: Environment) {
        self.environment = environment
        privateMemoryReady = environment.protectMemory()
    }

    var changedNotification: Notification.Name? { MirrorLabUnlockPreferences.changedNotification }
    var canRecord: Bool { privateMemoryReady && environment.window() != nil && operation == nil }
    func state(deviceID: String) async -> RecordedUnlockState {
        guard privateMemoryReady else { return .init(automatic: nil, failure: nil, activity: .failed(.unavailable)) }
        do {
            let metadata = try await environment.access(deviceID).metadata()
            return .init(
                automatic: metadata.automatic,
                failure: metadata.notice.flatMap(MirrorLabUnlockMacroError.init(rawValue:))?.localizedDescription,
                activity: stateDevice == deviceID ? activity : .idle,
                saved: metadata.paths, previous: metadata.previousPaths ?? [])
        } catch {
            return .init(
                automatic: nil, failure: ((error as? MirrorLabUnlockMacroError) ?? .storage).localizedDescription,
                activity: stateDevice == deviceID ? activity : .idle)
        }
    }
    func manage(_ action: RecordingAction, deviceID: String, path: MirrorLabUnlockPath) async throws {
        guard privateMemoryReady, operation == nil else { throw MirrorLabUnlockMacroError.busy }
        try await environment.access(deviceID).manage(action, path: path)
    }
    func setAutomatic(_ value: Bool, deviceID: String) async -> RecordedUnlockState {
        guard privateMemoryReady else { return await state(deviceID: deviceID) }
        if !value, stateDevice == deviceID, automaticOperation || waitingForInteractive != nil { cancel(.cancelled) }
        do {
            _ = try await environment.access(deviceID).setAutomatic(value)
            missedUnlocks[deviceID] = nil
        } catch {
            var current = await state(deviceID: deviceID)
            current.failure = ((error as? MirrorLabUnlockMacroError) ?? .storage).localizedDescription
            return current
        }
        return await state(deviceID: deviceID)
    }
    func screenOpenRequested(deviceID: String) { windowChanged() }
    func windowChanged() {
        guard privateMemoryReady else {
            publish(.failed(.unavailable))
            return
        }
        let next = environment.window()
        if let waiting = waitingForInteractive,
            next?.openID != waiting.openID || next?.ownerID != waiting.ownerID || next?.deviceID != waiting.deviceID
        {
            waitingForInteractive = nil
        }
        if let active = window, next?.ownerID != active.ownerID { cancel(.disconnected) }
        guard let next else {
            observedOwner = nil
            return
        }
        if next.openID != openID {
            openID = next.openID
            attempted = false
            observedOwner = nil
        }
        guard next.ownerID != observedOwner else { return }
        observedOwner = next.ownerID
        guard !attempted, operation == nil else {
            publish(activity)
            return
        }
        startAutomatic(next)
    }
    func phoneBecameInteractive(deviceID: String) {
        guard let waiting = waitingForInteractive else { return }
        guard let current = environment.window(), current.openID == waiting.openID,
            current.ownerID == waiting.ownerID, current.deviceID == waiting.deviceID
        else {
            waitingForInteractive = nil
            return
        }
        guard deviceID == waiting.deviceID, !attempted, operation == nil else { return }
        waitingForInteractive = nil
        lastPhone = nil
        startAutomatic(current)
    }
    private func startAutomatic(_ next: RecordedUnlockWindow) {
        stateDevice = next.deviceID
        guard missedUnlocks[next.deviceID, default: 0] < 2 else {
            publish(.needsRerecord)
            return
        }
        let id = UUID()
        operation = id
        automaticOperation = true
        window = next
        token = UInt64.random(in: 1...UInt64.max)
        publish(.idle)
        task = Task { [weak self] in await self?.automatic(id) }
    }
    private func check(_ id: UUID) throws {
        try Task.checkCancellation()
        guard operation == id, let window, environment.window()?.ownerID == window.ownerID,
            environment.window()?.openID == window.openID, environment.window()?.deviceID == window.deviceID
        else {
            throw RecordedUnlockFailure.disconnected
        }
    }
    private func publish(_ state: RecordedUnlockActivity) {
        activity = state
        if let current = environment.window(), current.deviceID == stateDevice {
            let code: UInt32
            let count: UInt32
            switch state {
            case .idle: (code, count) = (0, 0)
            case .recording(let steps): (code, count) = (1, UInt32(steps))
            case .saved: (code, count) = (2, 0)
            case .failed(let cause): (code, count) = (3, cause.rawValue)
            case .needsRerecord: (code, count) = (4, 0)
            case .replaying: (code, count) = (5, 0)
            case .replayed: (code, count) = (6, 0)
            case .skipped: (code, count) = (7, 0)
            }
            try? current.send(.init(op: .status, token: 1, sequence: count, width: canRecord ? 1 : 0, elapsed: code))
        }
        environment.changed()
    }
    private func request(_ packet: RecordedUnlockPacket, reply: RecordedUnlockPacket.Op, id: UUID) async throws
        -> RecordedUnlockPacket
    {
        try check(id)
        guard pending == nil else { throw RecordedUnlockFailure.unavailable }
        return try await withCheckedThrowingContinuation { continuation in
            pending = (reply, packet.sequence, continuation)
            replyDeadline = Task { [weak self] in
                do {
                    try await self?.environment.sleep(2)
                    self?.failPending(.timeout)
                } catch {}
            }
            do { try window?.send(packet) } catch { failPending(.disconnected) }
        }
    }
    private func failPending(_ failure: RecordedUnlockFailure) {
        let previous = pending
        pending = nil
        replyDeadline?.cancel()
        replyDeadline = nil
        previous?.reply.resume(throwing: failure)
    }
    func transportLost(ownerID: UUID) {
        if ownerID == window?.ownerID || ownerID == waitingForInteractive?.ownerID { cancel(.disconnected) }
    }
    func receive(_ packet: RecordedUnlockPacket, ownerID: UUID) {
        if packet.op == .recordRequested {
            guard packet.token == 1, packet.action <= 1, packet.sequence == 0, packet.x == 0, packet.y == 0,
                packet.reason == .ok, packet.width == 0, packet.height == 0, packet.elapsed == 0,
                let current = environment.window(), current.ownerID == ownerID, canRecord
            else { return }
            Task { [weak self] in
                await self?.record(
                    deviceID: current.deviceID,
                    path: packet.action == 0 ? .normal : .accidentalTouchProtection)
            }
            return
        }
        guard ownerID == window?.ownerID, packet.token == token, let id = operation else { return }
        if packet.op == .event {
            guard !saving, let document, let geometry, packet.sequence == document.steps.count + 1,
                document.steps.count < 4096, packet.elapsed <= 60_000_000
            else {
                cancel(.invalidRecording)
                return
            }
            do {
                var step = try packet.step(on: geometry)
                defer { step.clear() }
                guard step.offset >= (document.steps.last?.offset ?? 0), !document.steps.isEmpty || step.offset == 0,
                    follows(step)
                else {
                    throw RecordedUnlockFailure.invalidRecording
                }
                document.steps.append(step)
                publish(.recording(stepCount: document.steps.count))
                if recordingCompleted && !recordingTouch { stopRecording() }
            } catch { cancel((error as? RecordedUnlockFailure) ?? .invalidRecording) }
            return
        }
        if packet.op == .recorded {
            monitor?.cancel()
            monitor = nil
            deadline?.cancel()
            deadline = nil
            guard !saving else { return }
            saving = true
            guard packet.reason == .ok || packet.reason == .timeout, let document,
                packet.sequence == document.steps.count
            else {
                cancel(failure(packet.reason))
                return
            }
            for usage in recordingKeys.sorted() {
                document.steps.append(.init(offset: document.steps.last?.offset ?? 0, phase: .keyUp, usage: usage))
            }
            task = Task { [weak self] in await self?.save(id, document: document) }
            return
        }
        if packet.op == .ended && packet.reason != .ok {
            cancel(failure(packet.reason))
            return
        }
        if let pending, pending.op == packet.op, pending.sequence == packet.sequence {
            self.pending = nil
            replyDeadline?.cancel()
            replyDeadline = nil
            pending.reply.resume(returning: packet)
        }
    }
    private func follows(_ step: MirrorLabUnlockMacroStep) -> Bool {
        switch step.phase {
        case .down:
            guard !recordingTouch else { return false }
            recordingTouch = true
            recordingUsedTouch = true
        case .move: return recordingTouch
        case .up, .cancel:
            guard recordingTouch else { return false }
            recordingTouch = false
        case .keyDown:
            guard let usage = step.usage else { return false }
            return recordingKeys.insert(usage).inserted == (step.repeatCount == 0)
        case .keyUp: return step.usage.flatMap { recordingKeys.remove($0) } != nil
        default: break
        }
        return true
    }
    private func failure(_ reason: RecordedUnlockPacket.Reason) -> RecordedUnlockFailure {
        switch reason {
        case .user: .userInput
        case .geometry: .geometryChanged
        case .unsupported: .unsupportedInput
        case .timeout: .timeout
        case .cancelled: .cancelled
        case .io: .disconnected
        default: .invalidRecording
        }
    }
    private func matching(_ phone: PhoneControlWireState, path: MirrorLabUnlockPath) -> Bool {
        phone.observedKeyguardLocked == true && phone.interactive == true
            && phone.observedAccidentalTouchProtection == (path == .accidentalTouchProtection)
    }
    private func prepare(_ id: UUID) async throws -> RecordedUnlockPacket {
        let frame = try await request(.init(op: .probe, token: token), reply: .ready, id: id)
        try check(id)
        userEpoch = frame.elapsed
        if automaticOperation && userEpoch != 0 { throw RecordedUnlockFailure.userInput }
        return frame
    }
    func record(deviceID: String) async { await record(deviceID: deviceID, path: .normal) }
    func record(deviceID: String, path: MirrorLabUnlockPath) async {
        guard privateMemoryReady, operation == nil, let current = environment.window(), current.deviceID == deviceID
        else { return }
        waitingForInteractive = nil
        stateDevice = deviceID
        window = current
        openID = current.openID
        attempted = true
        let id = UUID()
        operation = id
        automaticOperation = false
        token = UInt64.random(in: 1...UInt64.max)
        recordingPath = path
        do {
            let phone = try await readPhone(id)
            try check(id)
            if phone.interactive == false { throw RecordedUnlockFailure.screenOff }
            if phone.observedKeyguardLocked == false { throw RecordedUnlockFailure.alreadyUnlocked }
            guard phone.interactive != nil, phone.observedKeyguardLocked != nil,
                phone.observedAccidentalTouchProtection != nil
            else { throw RecordedUnlockFailure.screenUnknown }
            guard matching(phone, path: path) else { throw RecordedUnlockFailure.screenChanged }
            let map = try await RecordedUnlockGeometry(phone: phone, frame: prepare(id))
            geometry = map
            let recording = MirrorLabUnlockMacroDocument()
            recording.orientation = map.rotation
            recording.captureGeometry = map
            document = recording
            recordingTouch = false
            recordingUsedTouch = false
            recordingKeys.removeAll()
            _ = try await request(
                .init(
                    op: .record, token: token, width: UInt16(map.frameWidth), height: UInt16(map.frameHeight),
                    elapsed: userEpoch), reply: .recording, id: id)
            try check(id)
            publish(.recording(stepCount: recording.steps.count))
            monitor = Task { [weak self] in await self?.watchRecording(id) }
            deadline = Task { [weak self] in
                do {
                    try await self?.environment.sleep(60)
                    guard self?.operation == id else { return }
                    self?.stopRecording()
                } catch {}
            }
        } catch { finishError(error, id: id) }
    }
    func stopRecording() {
        guard document != nil, operation != nil, !stopRequested else { return }
        stopRequested = true
        deadline?.cancel()
        let id = operation
        deadline = Task { [weak self] in
            do {
                try await self?.environment.sleep(2)
                if self?.operation == id { self?.cancel(.timeout) }
            } catch {}
        }
        do { try window?.send(.init(op: .stopRecord, token: token)) } catch { cancel(.disconnected) }
    }
    func cancelRecording() { cancel(.cancelled) }
    private func watchRecording(_ id: UUID) async {
        do {
            while operation == id {
                try await environment.sleep(0.2)
                try check(id)
                guard let window else { throw RecordedUnlockFailure.disconnected }
                let phone = try await readPhone(id)
                try check(id)
                if phone.observedKeyguardLocked != false, recordingUsedTouch {
                    guard geometry?.matches(phone) == true else { throw RecordedUnlockFailure.geometryChanged }
                }
                if phone.observedKeyguardLocked == false
                    || (recordingPath == .accidentalTouchProtection && matching(phone, path: .normal))
                {
                    recordingCompleted = true
                    if !recordingTouch {
                        stopRecording()
                        return
                    }
                    continue
                }
                if phone.interactive == false { throw RecordedUnlockFailure.screenOff }
                if phone.observedKeyguardLocked == nil || phone.observedAccidentalTouchProtection == nil {
                    throw RecordedUnlockFailure.screenUnknown
                }
                guard matching(phone, path: recordingPath) else { throw RecordedUnlockFailure.screenChanged }
                recordingCompleted = false
            }
        } catch { if !Task.isCancelled { finishError(error, id: id) } }
    }
    private func save(_ id: UUID, document: MirrorLabUnlockMacroDocument) async {
        do {
            try check(id)
            try document.validate()
            guard let device = window?.deviceID else { throw RecordedUnlockFailure.disconnected }
            _ = try await environment.access(device).save(document, path: recordingPath)
            try check(id)
            missedUnlocks[device] = nil
            clearOperation()
            publish(.saved)
        } catch { finishError(error, id: id) }
    }
    private func readPhone(_ id: UUID) async throws -> PhoneControlWireState {
        try check(id)
        guard let device = window?.deviceID else { throw RecordedUnlockFailure.disconnected }
        let current: (id: UUID, presses: Int, task: Task<PhoneControlWireState, Error>)
        if let phoneRead {
            current = phoneRead
        } else {
            current = (UUID(), presses, Task { try await environment.phone(device) })
            phoneRead = current
        }
        do {
            let value = try await current.task.value
            try check(id)
            if phoneRead?.id == current.id {
                phoneRead = nil
                lastPhone = (environment.now(), current.presses, value)
            }
            return value
        } catch {
            if phoneRead?.id == current.id {
                phoneRead = nil
                lastPhone = nil
            }
            if error is CancellationError || error is RecordedUnlockFailure { throw error }
            throw RecordedUnlockFailure.verificationUnavailable
        }
    }
    private var phoneAfterLastPress: PhoneControlWireState? {
        guard let lastPhone, lastPhone.presses == presses, environment.now() - lastPhone.at <= 0.25 else { return nil }
        return lastPhone.value
    }
    private func readPhoneAfterLastPress(_ id: UUID) async throws -> PhoneControlWireState {
        if let phoneAfterLastPress { return phoneAfterLastPress }
        if let phoneRead, phoneRead.presses != presses { _ = try await readPhone(id) }
        return try await readPhone(id)
    }
    private struct Unlocked: Error {}
    private func skip(waiting: RecordedUnlockWindow? = nil) {
        attempted = waiting == nil
        clearOperation()
        if let waiting { waitingForInteractive = (waiting.openID, waiting.ownerID, waiting.deviceID) }
        publish(.skipped)
    }
    private func automatic(_ id: UUID) async {
        do {
            guard let device = window?.deviceID else { throw RecordedUnlockFailure.disconnected }
            let metadata = try await environment.access(device).metadata()
            try check(id)
            guard metadata.automatic, !metadata.paths.isEmpty else {
                skip()
                return
            }
            let phone = try await readPhone(id)
            try check(id)
            guard phone.interactive != false else {
                skip(waiting: window)
                return
            }
            guard phone.observedKeyguardLocked == true,
                let protection = phone.observedAccidentalTouchProtection
            else {
                skip()
                return
            }
            let path: MirrorLabUnlockPath = protection ? .accidentalTouchProtection : .normal
            guard metadata.paths.contains(path.rawValue) else {
                skip()
                return
            }
            guard phone.interactive == true else {
                skip()
                return
            }
            attempted = true
            if window?.foreignServer == true { throw RecordedUnlockFailure.serverConflict }
            let frame = try await prepare(id)
            let archive = try await environment.access(device).recordingForRun(automatic: true)
            defer { archive.clear() }
            try check(id)
            guard let first = archive.paths[path.rawValue] else { throw RecordedUnlockFailure.invalidRecording }
            let next = protection ? archive.paths[MirrorLabUnlockPath.normal.rawValue] : nil
            let map =
                try first.usesTouch || next?.usesTouch == true
                ? RecordedUnlockGeometry(phone: phone, frame: frame) : nil
            geometry = map
            var packets = try first.packets(token: token, on: map)
            var normal: [RecordedUnlockPacket] = []
            defer {
                for i in packets.indices { packets[i].clear() }
                for i in normal.indices { normal[i].clear() }
            }
            if let next { normal = try next.packets(token: token, on: map) }
            guard packets.count + normal.count <= 4096,
                UInt64(packets.last?.elapsed ?? 0) + UInt64(normal.last?.elapsed ?? 0) <= 60_000_000
            else {
                throw RecordedUnlockFailure.inexactRecording
            }
            _ = try await request(
                .init(
                    op: .replay, token: token, width: UInt16(map?.frameWidth ?? 0),
                    height: UInt16(map?.frameHeight ?? 0), elapsed: userEpoch), reply: .replaying, id: id)
            try check(id)
            publish(.replaying)
            replayPath = path
            monitor = Task { [weak self] in await self?.watchReplay(id) }
            var sentCount = try await play(packets, id: id, path: path, startingAt: 0)
            if protection {
                let after = try await verifiedAfter(id, device: device, pocket: true)
                if after.observedKeyguardLocked == true {
                    guard !normal.isEmpty else { throw RecordedUnlockFailure.stillLocked }
                    sentCount += try await play(normal, id: id, path: .normal, startingAt: sentCount)
                    _ = try await verifiedAfter(id, device: device, pocket: false)
                }
            } else {
                _ = try await verifiedAfter(id, device: device, pocket: false)
            }
            try check(id)
            _ = try await request(.init(op: .end, token: token, sequence: sentCount), reply: .ended, id: id)
            missedUnlocks[device] = nil
            clearOperation()
            publish(.replayed)
        } catch is Unlocked { completeUnlocked(id) } catch { finishError(error, id: id) }
    }
    private func completeUnlocked(_ id: UUID) {
        guard operation == id else { return }
        let retiring = window
        let oldToken = token
        if let device = window?.deviceID { missedUnlocks[device] = nil }
        clearOperation()
        try? retiring?.send(.init(op: .end, reason: .cancelled, token: oldToken))
        publish(.replayed)
    }
    private func play(_ packets: [RecordedUnlockPacket], id: UUID, path: MirrorLabUnlockPath, startingAt: UInt32)
        async throws -> UInt32
    {
        replayPath = path
        segmentEnding = false
        var previous: UInt32 = 0
        var sent: UInt32 = 0
        var dismissed = false
        var touching = false
        var keys = Set<UInt32>()
        for var packet in packets {
            defer { packet.clear() }
            let action = RecordedUnlockPacket.Action(rawValue: packet.action)
            segmentEnding =
                dismissed
                || (packet.sequence == packets.count && action != .down && action != .move && action != .keyDown)
            let delay = Double(packet.elapsed - previous) / 1_000_000
            previous = packet.elapsed
            if delay > 0 { try await environment.sleep(delay) }
            try check(id)
            guard let window else { throw RecordedUnlockFailure.disconnected }
            if action == .keyUp {
                guard keys.remove(packet.x) != nil else { continue }
                sent += 1
                packet.sequence = startingAt + sent
                _ = try await request(packet, reply: .sent, id: id)
                continue
            }
            let continues = action == .move || (action == .keyDown && keys.contains(packet.x))
            let phone: PhoneControlWireState
            if continues, phoneRead == nil || path == .normal, let lastPhone,
                environment.now() - lastPhone.at <= (phoneRead == nil ? 0.25 : 1)
            {
                phone = lastPhone.value
            } else {
                let types = action == .keyDown || action == .text || action == .key
                if !types || phoneAfterLastPress == nil {
                    for usage in keys.filter({ !(224...231).contains($0) }).sorted() {
                        keys.remove(usage)
                        sent += 1
                        _ = try await request(
                            .init(
                                op: .step, action: RecordedUnlockPacket.Action.keyUp.rawValue, token: packet.token,
                                sequence: startingAt + sent, x: usage, elapsed: packet.elapsed), reply: .sent, id: id)
                    }
                }
                if action == .down, phoneRead?.presses != presses { phoneRead = nil }
                phone = types ? try await readPhoneAfterLastPress(id) : try await readPhone(id)
            }
            try check(id)
            if phone.interactive == true, phone.observedKeyguardLocked == false { throw Unlocked() }
            guard geometry?.matches(phone) != false else { throw RecordedUnlockFailure.geometryChanged }
            if path == .accidentalTouchProtection, matching(phone, path: .normal) {
                dismissed = true
                segmentEnding = true
            }
            guard replayMatches(phone, path: path) else { throw RecordedUnlockFailure.screenChanged }
            if dismissed, !touching, keys.isEmpty { break }
            if dismissed, action != .up, action != .cancel { continue }
            switch action {
            case .down, .move: touching = true
            case .up, .cancel: touching = false
            case .keyDown: keys.insert(packet.x)
            default: break
            }
            sent += 1
            packet.sequence = startingAt + sent
            _ = try await request(packet, reply: .sent, id: id)
            if !continues { presses += 1 }
        }
        return sent
    }
    private func watchReplay(_ id: UUID) async {
        do {
            while operation == id {
                try await environment.sleep(0.2)
                try check(id)
                guard let window else { throw RecordedUnlockFailure.disconnected }
                let phone = try await readPhone(id)
                try check(id)
                if phone.interactive == true, phone.observedKeyguardLocked == false {
                    completeUnlocked(id)
                    return
                }
                guard geometry?.matches(phone) != false else { throw RecordedUnlockFailure.geometryChanged }
                if phone.interactive == false { throw RecordedUnlockFailure.screenOff }
                guard phone.interactive == true, phone.observedKeyguardLocked != nil else {
                    throw RecordedUnlockFailure.screenUnknown
                }
                if replayPath == .accidentalTouchProtection, matching(phone, path: .normal) { segmentEnding = true }
                if !replayMatches(phone, path: replayPath) {
                    throw RecordedUnlockFailure.screenChanged
                }
            }
        } catch { if !Task.isCancelled { finishError(error, id: id) } }
    }
    private func replayMatches(_ phone: PhoneControlWireState, path: MirrorLabUnlockPath) -> Bool {
        matching(phone, path: path)
            || (segmentEnding && path == .accidentalTouchProtection && matching(phone, path: .normal))
    }
    private func verifiedAfter(_ id: UUID, device: String, pocket: Bool) async throws -> PhoneControlWireState {
        for _ in 0..<8 {
            try check(id)
            let phone = try await readPhone(id)
            try check(id)
            if phone.interactive == true, phone.observedKeyguardLocked == false { return phone }
            guard geometry?.matches(phone) != false, phone.interactive == true,
                phone.observedKeyguardLocked != nil
            else {
                throw RecordedUnlockFailure.verificationUnavailable
            }
            guard let protection = phone.observedAccidentalTouchProtection else {
                throw RecordedUnlockFailure.verificationUnavailable
            }
            if pocket && !protection { return phone }
            try await environment.sleep(0.2)
        }
        throw RecordedUnlockFailure.stillLocked
    }
    private func finishError(_ error: Error, id: UUID) {
        guard operation == id else { return }
        if error as? MirrorLabUnlockMacroError == .invalidRecording {
            cancel(.invalidRecording)
            return
        }
        cancel((error as? RecordedUnlockFailure) ?? (error is CancellationError ? .cancelled : .storage))
    }
    private func cancel(_ reason: RecordedUnlockFailure) {
        waitingForInteractive = nil
        guard operation != nil else { return }
        let retiring = window
        let oldToken = token
        if reason == .stillLocked, automaticOperation, let device = window?.deviceID {
            missedUnlocks[device, default: 0] += 1
        }
        clearOperation()
        try? retiring?.send(.init(op: .end, reason: .cancelled, token: oldToken))
        publish(reason == .inexactRecording ? .needsRerecord : .failed(reason))
    }
    private func clearOperation() {
        waitingForInteractive = nil
        operation = nil
        automaticOperation = false
        stopRequested = false
        saving = false
        task?.cancel()
        task = nil
        monitor?.cancel()
        monitor = nil
        deadline?.cancel()
        deadline = nil
        failPending(.cancelled)
        phoneRead?.task.cancel()
        phoneRead = nil
        lastPhone = nil
        document?.clear()
        document = nil
        geometry = nil
        window = nil
        token = 0
        recordingTouch = false
        recordingUsedTouch = false
        recordingKeys.removeAll()
        recordingCompleted = false
    }
}
