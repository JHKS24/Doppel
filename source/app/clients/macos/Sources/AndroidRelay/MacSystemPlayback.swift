import AndroidRelayCore
import Foundation

actor MacSystemPlayback {
    static let preferenceKey = "macMedia.showSystemPlayers"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: preferenceKey) as? Bool ?? true }

    struct Timing: Sendable {
        var phoneLease: Duration = .seconds(40)
        var startup: Duration = .seconds(2)
        var command: Duration = .seconds(2)
        var callCommand: Duration = .seconds(5)
        var artwork: Duration = .seconds(1)
        var retries: [Duration] = [.seconds(1), .seconds(4), .seconds(16)]
    }

    private struct Pending {
        let input: MacMediaInput
        let before: MacMediaPlayer
        let forCall: Bool
        var awaitingAcceptance: Bool
        let result: CheckedContinuation<Void, any Error>
    }

    private struct PendingArtwork {
        let id: String
        let pixels: Int
        let hadOriginal: Bool
        let result: CheckedContinuation<MacMediaArtwork?, Never>
        let timeout: Task<Void, Never>
    }

    private let enabled: @Sendable () -> Bool
    private let launch: @Sendable () throws -> MacNowPlayingPipe
    private let timing: Timing
    private let clock: @Sendable () -> TimeInterval
    private var phone: Task<Void, Never>?
    private var callAccess = 0
    private var pipe: MacNowPlayingPipe?
    private var generation = UUID()
    private var reader: Task<Void, Never>?
    private var startup: Task<Void, Never>?
    private var firstRead: [CheckedContinuation<Void, Never>] = []
    private var retry: Task<Void, Never>?
    private var failures = 0
    private var event: MacNowPlayingEvent?
    private var player: MacMediaPlayer? { event?.player }
    private var sampledAt: TimeInterval = 0
    private var pending: Pending?
    private var commandTimeout: Task<Void, Never>?
    private var pendingArtwork: PendingArtwork?
    private var missingArtwork = Set<Int>()

    init(
        timing: Timing = .init(), enabled: @escaping @Sendable () -> Bool = { MacSystemPlayback.isEnabled },
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        launch: @escaping @Sendable () throws -> MacNowPlayingPipe = MacNowPlayingPipe.bundled
    ) {
        self.timing = timing
        self.enabled = enabled
        self.clock = clock
        self.launch = launch
    }

    deinit {
        phone?.cancel()
        retry?.cancel()
        reader?.cancel()
        startup?.cancel()
        commandTimeout?.cancel()
        pendingArtwork?.timeout.cancel()
        pipe?.close()
    }

    func preferenceChanged() {
        if !enabled() {
            phone?.cancel()
            phone = nil
        }
        reconcile()
    }

    private func renewPhone() {
        phone?.cancel()
        phone = Task { [weak self, delay = timing.phoneLease] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.expirePhone()
        }
        reconcile()
    }

    private func expirePhone() {
        guard !Task.isCancelled else { return }
        phone = nil
        reconcile()
    }

    private func reconcile() {
        guard enabled(), phone != nil || callAccess > 0 else {
            retry?.cancel()
            retry = nil
            failures = 0
            stop()
            return
        }
        guard pipe == nil, retry == nil, failures <= timing.retries.count else { return }
        do {
            let session = try launch()
            pipe = session
            let token = generation
            startup = Task { [weak self, delay = timing.startup] in
                do { try await Task.sleep(for: delay) } catch { return }
                await self?.startupExpired(token)
            }
            reader = Task { [weak self] in
                var lines = MacNowPlayingLines()
                do {
                    for await chunk in session.output {
                        guard !Task.isCancelled else { return }
                        for update in try lines.append(chunk) { await self?.receive(update, token: token) }
                    }
                } catch {}
                await self?.failed(token)
            }
        } catch MacControlErrorCode.unsupported {
            failures = timing.retries.count + 1
        } catch {
            failed(generation)
        }
    }

    private func stop() {
        generation = UUID()
        reader?.cancel()
        reader = nil
        pipe?.close()
        pipe = nil
        event = nil
        finishStartup()
        finishCommand(.stale)
        finishArtwork(nil)
        missingArtwork.removeAll()
    }

    private func failed(_ token: UUID) {
        guard token == generation else { return }
        stop()
        failures += 1
        guard failures <= timing.retries.count else { return }
        retry = Task { [weak self, delay = timing.retries[failures - 1]] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.restart()
        }
    }

    private func restart() {
        guard !Task.isCancelled else { return }
        retry = nil
        reconcile()
    }

    private func finishStartup() {
        startup?.cancel()
        startup = nil
        for client in firstRead { client.resume() }
        firstRead.removeAll()
    }

    private func startupExpired(_ token: UUID) {
        if !Task.isCancelled && startup != nil { failed(token) }
    }

    func isReadOnly(_ input: MacMediaInput) -> Bool {
        MacMediaInput.players.contains(input.playerID) && player?.id == input.playerID
            && player?.revision == input.revision
    }

    func read() async -> MacMediaPlayer? {
        guard enabled() else {
            preferenceChanged()
            return nil
        }
        renewPhone()
        if startup != nil { await withCheckedContinuation { firstRead.append($0) } }
        guard enabled(), let player else { return nil }
        return player.advanced(by: clock() - sampledAt)
    }

    func artwork(_ request: MacArtworkRequest, for source: MacMediaPlayer) async -> MacMediaArtwork? {
        guard enabled(), phone != nil, !Task.isCancelled, let pipe, let revision = source.revision,
            player?.revision == revision, let id = event?.trackKey
        else { return nil }
        if request.cached.contains(id) { return MacMediaArtwork(id: id, pixels: request.pixels) }
        guard pendingArtwork == nil, !missingArtwork.contains(request.pixels),
            request.pixels == 600 || event?.hasArtwork == true
        else { return nil }
        return await withCheckedContinuation { result in
            let timeout = Task { [weak self, delay = timing.artwork] in
                do { try await Task.sleep(for: delay) } catch { return }
                await self?.expireArtwork()
            }
            pendingArtwork = PendingArtwork(
                id: id, pixels: request.pixels, hadOriginal: event?.hasArtwork == true,
                result: result, timeout: timeout)
            do { try pipe.send(.artwork(revision: revision, pixels: request.pixels)) } catch { failed(generation) }
        }
    }

    private func expireArtwork() {
        if !Task.isCancelled { finishArtwork(nil) }
    }

    private func finishArtwork(_ artwork: MacMediaArtwork?) {
        guard let pendingArtwork else { return }
        pendingArtwork.timeout.cancel()
        pendingArtwork.result.resume(returning: artwork)
        self.pendingArtwork = nil
    }

    func withCallPlayer<T: Sendable>(_ work: @Sendable (MacNowPlayingEvent?) async throws -> T) async rethrows -> T {
        callAccess += 1
        reconcile()
        defer {
            callAccess -= 1
            reconcile()
        }
        if startup != nil { await withCheckedContinuation { firstRead.append($0) } }
        return try await work(enabled() ? event : nil)
    }

    func callCommand(_ input: MacMediaInput) async throws -> MacNowPlayingEvent {
        guard callAccess > 0, input.operation == .play || input.operation == .pause,
            player?.playing == (input.operation == .pause)
        else { throw MacControlErrorCode.stale }
        try await command(input, forCall: true, authorized: { !Task.isCancelled })
        guard let event, event.player?.revision == input.revision, event.player?.playing == (input.operation == .play)
        else { throw MacControlErrorCode.stale }
        return event
    }

    func command(_ input: MacMediaInput, forCall: Bool = false, authorized: @escaping @Sendable () -> Bool) async throws
    {
        try input.validate()
        guard authorized(), enabled(), let pipe, let player, player.id == input.playerID,
            player.revision == input.revision
        else { throw MacControlErrorCode.stale }
        if forCall {
            guard event?.callCommands?.contains(input.operation) == true else { throw MacControlErrorCode.unsupported }
        } else {
            guard !MacMediaInput.players.contains(input.playerID),
                player.commands?.contains(input.operation) == true
            else { throw MacControlErrorCode.unsupported }
        }
        if let position = input.position, position > (player.duration ?? 0) { throw MacControlErrorCode.invalidRequest }
        guard pending == nil else { throw MacControlErrorCode.leaseBusy }
        if !forCall { renewPhone() }
        let before = player.advanced(by: clock() - sampledAt)
        try await withCheckedThrowingContinuation { result in
            pending = Pending(
                input: input, before: before, forCall: forCall, awaitingAcceptance: forCall, result: result)
            commandTimeout = Task { [weak self, delay = forCall ? timing.callCommand : timing.command] in
                do { try await Task.sleep(for: delay) } catch { return }
                await self?.expireCommand()
            }
            do {
                guard authorized(), enabled() else {
                    finishCommand(.stale)
                    return
                }
                try pipe.send(.command(input, forCall: forCall))
            } catch { failed(generation) }
        }
        guard (forCall || authorized()), enabled() else { throw MacControlErrorCode.stale }
    }

    private func expireCommand() {
        if !Task.isCancelled { finishCommand(.executionFailed) }
    }

    private func finishCommand(_ error: MacControlErrorCode?) {
        commandTimeout?.cancel()
        commandTimeout = nil
        if let error { pending?.result.resume(throwing: error) } else { pending?.result.resume() }
        pending = nil
    }

    private func receive(_ update: MacNowPlayingEvent, token: UUID) {
        guard generation == token else { return }
        guard enabled() else {
            preferenceChanged()
            return
        }
        if let artwork = update.artwork {
            guard let pendingArtwork, artwork.id == pendingArtwork.id, artwork.pixels == pendingArtwork.pixels else {
                return
            }
            if artwork.jpeg == nil, pendingArtwork.hadOriginal == (event?.hasArtwork == true) {
                missingArtwork.insert(artwork.pixels)
            }
            finishArtwork(artwork.jpeg == nil ? nil : artwork)
            return
        }
        if let accepted = update.callAccepted {
            guard pending?.awaitingAcceptance == true else { return }
            if accepted { pending?.awaitingAcceptance = false } else { finishCommand(.stale) }
            return
        }
        if player?.revision != update.player?.revision {
            finishArtwork(nil)
            missingArtwork.removeAll()
        } else if event?.hasArtwork != update.hasArtwork {
            missingArtwork.removeAll()
        }
        event = update
        sampledAt = clock()
        finishStartup()
        guard let pending, !pending.awaitingAcceptance else { return }
        guard let value = update.player, pending.input.playerID == value.id,
            !pending.forCall || pending.input.revision == value.revision
        else {
            finishCommand(.stale)
            return
        }
        let applied: Bool
        switch pending.input.operation {
        case .play: applied = value.playing == true
        case .pause: applied = value.playing == false
        case .next, .previous:
            applied =
                value.revision != pending.input.revision
                || ((value.position ?? 2) <= 1 && (pending.before.position ?? 0) > (value.position ?? 0))
        case .seek:
            guard let target = pending.input.position, let position = value.position else { return }
            guard pending.input.revision == value.revision else {
                finishCommand(.stale)
                return
            }
            applied = abs(target - position) <= 1
        }
        if applied { finishCommand(nil) }
    }
}

extension MacMediaPlayer {
    func advanced(by elapsed: TimeInterval) -> Self {
        guard playing == true, let position, let duration else { return self }
        return .init(
            id: id, name: name, revision: revision, title: title, artist: artist, playing: playing,
            position: min(duration, position + max(0, elapsed) * (playbackRate ?? 1)), duration: duration,
            error: error, commands: commands, playbackRate: playbackRate)
    }
}
