import AndroidRelayCore
import Foundation
@preconcurrency import UserNotifications

enum MacFindPreferences {
    static let enabledKey = "macFindEnabled"
    static let soundEnabledKey = "macFindSoundEnabled"
    static func enabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) as? Bool ?? true
    }
    static func soundEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: soundEnabledKey) as? Bool ?? true
    }
}

protocol MacFindNotificationAdapter: Sendable {
    func post(identifier: String, session: String, token: String, sound: Bool) async
    func remove(identifier: String) async
    func removeStale() async
}

extension MacFindNotificationAdapter { func removeStale() async {} }

struct SystemMacFindNotifications: MacFindNotificationAdapter {
    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return nil }
        return UNUserNotificationCenter.current()
    }

    func post(identifier: String, session: String, token: String, sound: Bool) async {
        guard let center else { return }
        let settings = await center.notificationSettings()
        let status = settings.authorizationStatus
        guard status == .authorized || status == .provisional, !Task.isCancelled else { return }
        let content = UNMutableNotificationContent()
        content.title = L10n.render("여기 있어요")
        content.body = L10n.render("폰에서 찾고 있어요")
        content.categoryIdentifier = MacFinderController.category
        if sound && settings.soundSetting == .enabled { content.sound = .default }
        content.userInfo = ["macFindSession": session, "macFindToken": token]
        try? await center.add(.init(identifier: identifier, content: content, trigger: nil))
    }

    func removeStale() async {
        guard let center else { return }
        let delivered = await center.deliveredNotifications().filter {
            $0.request.content.categoryIdentifier == MacFinderController.category
        }.map { $0.request.identifier }
        let pending = await center.pendingNotificationRequests().filter {
            $0.content.categoryIdentifier == MacFinderController.category
        }.map(\.identifier)
        center.removeDeliveredNotifications(withIdentifiers: delivered)
        center.removePendingNotificationRequests(withIdentifiers: pending)
    }

    func remove(identifier: String) async {
        guard let center else { return }
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }
}

actor MacFinderController {
    static let shared = MacFinderController(
        notifications: SystemMacFindNotifications(),
        store: .application, player: { MacFindPlayer() }, window: { MacFindPanel() }, readLid: MacFindLidMonitor.read)
    static let category = "ANDROID_RELAY_FIND_MAC"
    static let stopAction = "ANDROID_RELAY_STOP_FIND_MAC"

    private struct Owner: Hashable, Codable, Sendable {
        let principal: String
        let token: String
        var identifier: String { "android-relay-find-mac." + principal + "." + token }
    }
    private struct Active {
        let owner: Owner
        let session: String
        var player: (any MacFindPlaying)?
        var window: (any MacFindPresenting)?
        var deadline: TimeInterval?
        var started: Int64?
        var reason: MacFindSilence?
        var closed: Bool
    }

    private let notifications: any MacFindNotificationAdapter
    private let store: MacFindSoundStore
    private let makePlayer: @MainActor @Sendable () -> any MacFindPlaying
    private let makeWindow: @MainActor @Sendable () -> any MacFindPresenting
    private let readLid: @Sendable () -> MacFindLid
    private let enabled: @Sendable () -> Bool
    private let soundEnabled: @Sendable () -> Bool
    private let now: @Sendable () -> TimeInterval
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var active: Active?
    private var timer: Task<Void, Never>?
    private var notice: Task<Void, Never>?
    private let startupCleanup: Task<Void, Never>
    private static let retryWindow: TimeInterval =
        30 * 60 + Double(MacControlContract.maximumRequestLifetimeMilliseconds) / 1000
    private var seen: [Owner: Date]
    private var observers: [UUID: (String?, AsyncStream<MacControlState>.Continuation)] = [:]
    private var revision: Int64 = 0
    private var library: MacFindLibrary
    private var lid: MacFindLid?
    private var call = false

    init(
        notifications: any MacFindNotificationAdapter, store: MacFindSoundStore,
        player: @escaping @MainActor @Sendable () -> any MacFindPlaying,
        window: @escaping @MainActor @Sendable () -> any MacFindPresenting,
        readLid: @escaping @Sendable () -> MacFindLid = { .unknown },
        enabled: @escaping @Sendable () -> Bool = { MacFindPreferences.enabled() },
        soundEnabled: @escaping @Sendable () -> Bool = { MacFindPreferences.soundEnabled() },
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.notifications = notifications
        self.store = store
        self.makePlayer = player
        self.makeWindow = window
        self.readLid = readLid
        self.enabled = enabled
        self.soundEnabled = soundEnabled
        self.now = now
        self.sleep = sleep
        self.library = store.load()
        let saved = try? JSONDecoder().decode(
            [Owner: Date].self, from: Data(contentsOf: store.root.appending(path: "requests.json")))
        self.seen = (saved ?? [:]).filter { $0.value > Date() }
        startupCleanup = Task { await notifications.removeStale() }
    }

    func state(principal: String? = nil, includeLid: Bool = false, audio: Data? = nil) -> MacControlState {
        let instant = now()
        let live = active.flatMap {
            ($0.deadline ?? 0) > instant && (principal == nil || $0.owner.principal == principal) ? $0 : nil
        }
        let remaining = live?.deadline.map { Int(ceil(min(60, max(0, $0 - instant)) * 1000)) } ?? 0
        let audible = live?.started != nil
        let report = MacFindReport(
            revision: revision, soundEnabled: soundEnabled(), library: library,
            lid: includeLid ? (lid ?? .unknown) : nil, shownToken: live?.owner.token, startedAtMs: live?.started,
            remainingMs: remaining, reason: live?.reason, audio: audio)
        return .init(
            findMacSupported: true, findMacEnabled: enabled(), findMacActive: audible,
            findMacToken: audible ? live?.owner.token : nil, findReport: report)
    }

    func changes(principal: String?) -> AsyncStream<MacControlState> {
        let id = UUID()
        let (stream, sink) = AsyncStream<MacControlState>.makeStream(bufferingPolicy: .bufferingNewest(8))
        if lid == nil { lid = readLid() }
        observers[id] = (principal, sink)
        sink.onTermination = { [weak self] _ in Task { await self?.forget(id) } }
        sink.yield(state(principal: principal, includeLid: true))
        return stream
    }

    private func forget(_ id: UUID) { observers.removeValue(forKey: id) }

    private func publish(lidChanged: Bool = false) {
        revision += 1
        for (principal, sink) in observers.values { sink.yield(state(principal: principal, includeLid: lidChanged)) }
    }

    func lidChanged(_ value: MacFindLid) async {
        guard lid != value else { return }
        lid = value
        if value == .closed { active?.closed = true }
        if value == .open, let current = active, current.closed {
            await finish(current.owner, lidChanged: true)
        } else {
            publish(lidChanged: true)
        }
    }

    func callChanged(_ live: Bool) async {
        call = live
        if live { await silence(.call) }
    }

    func preferencesChanged() async {
        if !enabled(), let owner = active?.owner {
            await finish(owner)
            return
        }
        if !soundEnabled() { await silence(.soundOff) }
        publish()
    }

    private func silence(_ reason: MacFindSilence) async {
        guard let current = active, current.reason == nil else { return }
        active?.reason = reason
        active?.started = nil
        active?.player = nil
        await current.player?.stop(muteKey: false)
        if current.deadline != nil { publish() }
    }

    func sound(_ input: MacFindInput, principal: String, authorized: @escaping @Sendable () -> Bool) async throws
        -> MacControlState
    {
        guard input.valid, authorized() else { throw MacControlErrorCode.invalidRequest }
        var next = library
        var pending: MacFindSound?
        switch input.operation {
        case .watch: return state(principal: principal, includeLid: true)
        case .ring, .display: throw MacControlErrorCode.invalidRequest
        case .select:
            guard let id = input.id, next.contains(id) else { throw MacControlErrorCode.invalidRequest }
            next.selected = id
        case .add:
            guard next.sounds.count < MacFindContract.maximumSounds else { throw MacControlErrorCode.invalidRequest }
            let added = try await Task.detached { [store] in try store.stage(input) }.value
            pending = added
            next = library
            next.sounds.append(added)
            next.selected = added.id
        case .delete:
            guard let id = input.id, next.contains(id) else { throw MacControlErrorCode.invalidRequest }
            next.sounds.removeAll { $0.id == id }
            if next.selected == id { next.selected = MacFindTone.bell.rawValue }
        case .read:
            guard let id = input.id, next.contains(id) else { throw MacControlErrorCode.invalidRequest }
            let bytes = try await Task.detached { [store] in try store.audio(id) }.value
            guard authorized(), library.contains(id) else { throw MacControlErrorCode.stale }
            return state(principal: principal, audio: bytes)
        }
        do {
            guard authorized() else { throw MacControlErrorCode.stale }
            try store.save(next)
        } catch {
            if let pending { store.remove(pending.id) }
            throw error
        }
        library = next
        if input.operation == .delete, let id = input.id { store.remove(id) }
        publish()
        return state(principal: principal)
    }

    private func saveRequests() throws {
        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        try JSONEncoder().encode(seen).write(to: store.root.appending(path: "requests.json"), options: .atomic)
    }

    private func remember(_ owner: Owner) {
        let instant = Date()
        seen = seen.filter { $0.value > instant }
        seen[owner] = instant.addingTimeInterval(Self.retryWindow)
        try? saveRequests()
    }

    private func abandonPreparation(_ owner: Owner) async {
        guard active?.owner == owner else { return }
        seen[owner] = nil
        try? saveRequests()
        await finish(owner)
    }

    func start(
        principal: String, session: String, token: String, input: MacFindInput? = nil,
        authorized: @escaping @Sendable () -> Bool = { true }
    ) async throws -> MacControlState {
        guard authorized() else { throw MacControlErrorCode.stale }
        if let old = active, let deadline = old.deadline, now() >= deadline { await finish(old.owner) }
        guard !principal.isEmpty, enabled() else { throw MacControlHardwareError.permissionDenied }
        let owner = Owner(principal: principal, token: token)
        if let expires = seen[owner], expires > Date() { return state(principal: principal) }
        guard active == nil else { throw MacControlErrorCode.stale }
        guard authorized() else { throw MacControlErrorCode.stale }
        let preferred = input?.id ?? library.selected
        let selected = library.contains(preferred) ? preferred : MacFindTone.bell.rawValue
        if input?.id != nil, library.selected != selected {
            var next = library
            next.selected = selected
            if (try? store.save(next)) != nil {
                library = next
                publish()
            }
        }
        if lid == nil { lid = readLid() }
        remember(owner)
        active = .init(owner: owner, session: session, closed: lid == .closed)
        let window = await makeWindow()
        guard active?.owner == owner else { return state(principal: principal) }
        active?.window = window
        guard authorized(), enabled() else {
            await abandonPreparation(owner)
            throw MacControlErrorCode.stale
        }
        await window.show { [weak self] muteKey in Task { await self?.finish(owner, muteKey: muteKey) } }
        guard active?.owner == owner else { return state(principal: principal) }
        notice = Task { [notifications, startupCleanup] in
            await startupCleanup.value
            guard !Task.isCancelled else { return }
            await notifications.post(
                identifier: owner.identifier, session: session, token: token,
                sound: input == nil && !call && soundEnabled())
            if Task.isCancelled { await notifications.remove(identifier: owner.identifier) }
        }
        if call {
            active?.reason = .call
        } else if input?.operation != .ring || !soundEnabled() {
            active?.reason = .soundOff
        }
        if active?.reason == nil {
            let samples = await Task.detached(priority: .userInitiated) { [store] in store.ringing(selected) }.value
            let player = await makePlayer()
            guard active?.owner == owner else { return state(principal: principal) }
            guard authorized(), enabled() else {
                await abandonPreparation(owner)
                throw MacControlErrorCode.stale
            }
            if active?.reason == nil {
                active?.player = player
                do {
                    let started = try await player.start(samples, authorized: authorized) { [weak self] in
                        Task { await self?.finish(owner) }
                    }
                    guard active?.owner == owner else { return state(principal: principal) }
                    if active?.reason == nil { active?.started = started }
                } catch {
                    await player.stop(muteKey: false)
                    guard active?.owner == owner else { return state(principal: principal) }
                    if !authorized() {
                        await abandonPreparation(owner)
                        throw MacControlErrorCode.stale
                    }
                    active?.player = nil
                    if active?.reason == nil { active?.reason = .output }
                }
            }
        }
        guard active?.owner == owner else { return state(principal: principal) }
        let duration = input == nil ? 30 : Double(MacFindContract.durationMs) / 1000
        active?.deadline = now() + duration
        timer = Task { [weak self, sleep] in
            do {
                try await sleep(duration)
                try Task.checkCancellation()
            } catch { return }
            await self?.finish(owner)
        }
        publish()
        return state(principal: principal)
    }

    func stop(session: String, token: String) async -> MacControlState {
        let principal =
            active.flatMap { $0.session == session && $0.owner.token == token ? $0.owner.principal : nil } ?? session
        return await stop(principal: principal, session: session, token: token)
    }

    func stop(principal: String, session: String, token: String) async -> MacControlState {
        let owner = Owner(principal: principal, token: token)
        remember(owner)
        await finish(owner)
        return state(principal: principal)
    }

    private func finish(_ owner: Owner, muteKey: Bool = false, lidChanged: Bool = false) async {
        guard let current = active, current.owner == owner else { return }
        active = nil
        timer?.cancel()
        timer = nil
        notice?.cancel()
        notice = nil
        await current.player?.stop(muteKey: muteKey)
        publish(lidChanged: lidChanged)
        await current.window?.hide()
        await notifications.remove(identifier: owner.identifier)
    }

    func stopForQuit() async {
        if let owner = active?.owner { await finish(owner) }
    }

    func retire(principal: String) async {
        guard let owner = active?.owner, owner.principal == principal else { return }
        await finish(owner)
    }
}
