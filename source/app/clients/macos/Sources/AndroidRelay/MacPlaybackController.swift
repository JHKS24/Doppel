import AndroidRelayCore
import AppKit
import Carbon
import CryptoKit
import Foundation
import ScriptingBridge

protocol MacPlaybackPlatform: Sendable {
    func requestPermission(player: String) async throws
    func read(player: String, authorized: @Sendable () -> Bool) throws -> MacMediaPlayer
    func perform(_ input: MacMediaInput, authorized: @Sendable () -> Bool) throws
}
extension MacPlaybackPlatform {
    func requestPermission(player: String) async throws { throw MacControlErrorCode.unsupported }
}
actor MacPlaybackController {
    private let platform: any MacPlaybackPlatform
    let system: MacSystemPlayback
    private let sleep: @Sendable () async throws -> Void
    private let monotonicNow: @Sendable () -> ContinuousClock.Instant
    private var interaction = UUID()
    init(
        platform: any MacPlaybackPlatform = ScriptingBridgePlaybackPlatform(),
        system: MacSystemPlayback = MacSystemPlayback(),
        sleep: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(100)) },
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.platform = platform
        self.system = system
        self.sleep = sleep
        self.monotonicNow = monotonicNow
    }
    func requestPermission(player: String) async throws {
        guard MacMediaInput.players.contains(player) else { throw MacControlErrorCode.invalidRequest }
        try await platform.requestPermission(player: player)
    }
    private func directPlayers(confirmed: MacMediaPlayer? = nil, authorized: @Sendable () -> Bool) -> [MacMediaPlayer] {
        MacMediaInput.players.sorted().map { id -> MacMediaPlayer in
            if let confirmed, confirmed.id == id { return confirmed }
            do {
                let player = try platform.read(player: id, authorized: authorized)
                try player.validate()
                return player
            } catch let code as MacControlErrorCode {
                return .init(id: id, name: id == "com.apple.Music" ? "Music" : "Spotify", error: code)
            } catch {
                return .init(id: id, name: id == "com.apple.Music" ? "Music" : "Spotify", error: .executionFailed)
            }
        }
    }
    func snapshot(
        confirmed: MacMediaPlayer? = nil, includeSystem: Bool = false,
        artwork: MacArtworkRequest? = nil,
        authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState {
        guard authorized() else { throw MacControlErrorCode.stale }
        var players = directPlayers(confirmed: confirmed, authorized: authorized)
        if includeSystem, authorized(), let active = await system.read() {
            if let index = players.firstIndex(where: { $0.id == active.id }) {
                let direct = players[index]
                if direct.error == .permissionDenied {
                    players[index] = active.reporting(.permissionDenied)
                } else if direct.error != nil || direct == ScriptingBridgePlaybackPlatform.stopped(direct.id) {
                    players[index] = active
                }
            } else {
                players.append(active)
            }
            if let artwork, authorized(), let index = players.firstIndex(where: { $0.id == active.id }) {
                let player = players[index]
                if player.error == nil,
                    player.revision == active.revision
                        || (player.title?.isEmpty == false
                            && player.title == ScriptingBridgePlaybackPlatform.bounded(active.title)
                            && player.artist == ScriptingBridgePlaybackPlatform.bounded(active.artist))
                {
                    players[index] = player.withArtwork(await system.artwork(artwork, for: active))
                }
            }
            if let index = players.firstIndex(where: { $0.id == active.id }) {
                let current = players.remove(at: index)
                players.insert(current, at: 0)
            }
        }
        guard authorized() else { throw MacControlErrorCode.stale }
        if includeSystem { players.sort { $0.playing == true && $1.playing != true } }
        return .init(mediaPlayers: players)
    }
    func command(
        _ input: MacMediaInput, includeSystem: Bool = false,
        artwork: MacArtworkRequest? = nil,
        authorized: @escaping @Sendable () -> Bool
    ) async throws -> MacControlState {
        try input.validate()
        guard authorized() else { throw MacControlErrorCode.stale }
        interaction = UUID()
        guard MacMediaInput.players.contains(input.playerID) else {
            guard includeSystem else { throw MacControlErrorCode.unsupported }
            try await system.command(input, authorized: authorized)
            return try await snapshot(includeSystem: true, artwork: artwork, authorized: authorized)
        }
        if includeSystem, await system.isReadOnly(input) { throw MacControlErrorCode.permissionDenied }
        let after = try await performDirect(input, authorized: authorized)
        return try await snapshot(
            confirmed: after, includeSystem: includeSystem, artwork: artwork, authorized: authorized)
    }

    private func performDirect(
        _ input: MacMediaInput, forCall: Bool = false, expectedPosition: Double? = nil,
        authorized: @Sendable () -> Bool
    ) async throws -> MacMediaPlayer {
        let before = try platform.read(player: input.playerID, authorized: authorized)
        try before.validate()
        guard before.error == nil else { throw before.error! }
        if forCall {
            guard before.revision == input.revision, before.playing == (input.operation == .pause),
                let position = before.position, expectedPosition.map({ abs(position - $0) < 2 }) ?? true
            else { throw MacControlErrorCode.stale }
        } else if input.operation != .play && input.operation != .pause {
            guard before.revision == input.revision else { throw MacControlErrorCode.stale }
        }
        if input.operation == .seek {
            guard let duration = before.duration, input.position! <= duration else {
                throw MacControlErrorCode.invalidRequest
            }
        }
        guard authorized() else { throw MacControlErrorCode.stale }
        let sent = monotonicNow()
        try platform.perform(input, authorized: authorized)
        for attempt in 0..<10 {
            let confirmingPause = forCall && input.operation == .pause
            guard confirmingPause || authorized() else { throw MacControlErrorCode.stale }
            let after = try platform.read(player: input.playerID, authorized: { confirmingPause || authorized() })
            try after.validate()
            guard after.error == nil else { throw after.error! }
            if (forCall || input.operation == .seek) && after.revision != before.revision {
                throw MacControlErrorCode.stale
            }
            let elapsed = sent.duration(to: monotonicNow()) / .seconds(1)
            let rewound = after.restarted(after: before, within: elapsed)
            let applied: Bool
            switch input.operation {
            case .play: applied = after.playing == true
            case .pause: applied = after.playing == false
            case .seek:
                applied = after.revision == before.revision && after.reached(input.position!, within: elapsed)
            case .next:
                applied =
                    after.revision != before.revision || rewound || (before.playing == true && after.playing == false)
            case .previous: applied = after.revision != before.revision || rewound
            }
            if applied { return after }
            if attempt < 9 {
                if confirmingPause {
                    await Task.detached { [sleep] in try? await sleep() }.value
                } else {
                    try await sleep()
                }
            }
        }
        throw MacControlErrorCode.executionFailed
    }
}

extension MacPlaybackController {
    struct Paused: Sendable {
        let playerID: String
        let track: String
        let position: Double
        let system: Bool
        let interaction: UUID
    }

    func pauseForCall() async throws -> Paused? {
        let token = interaction
        return try await system.withCallPlayer { event in
            try await self.pauseForCall(event, token: token)
        }
    }

    private func pauseForCall(_ event: MacNowPlayingEvent?, token: UUID) async throws -> Paused? {
        try Task.checkCancellation()
        guard token == interaction else { return nil }
        let direct = directPlayers(authorized: { !Task.isCancelled })
        let current = event?.player
        let selected: MacMediaPlayer?
        if let current, current.playing == true {
            selected =
                direct.first {
                    $0.id == current.id && $0.error == nil && $0 != ScriptingBridgePlaybackPlatform.stopped($0.id)
                } ?? current
        } else {
            selected = direct.first { $0.playing == true }
        }
        guard let selected, selected.playing == true, let revision = selected.revision else { return nil }
        let input = MacMediaInput(playerID: selected.id, revision: revision, operation: .pause)
        if selected.commands != nil {
            let paused = try await system.callCommand(input)
            guard let track = paused.trackKey, let position = paused.player?.position else { return nil }
            return Paused(
                playerID: selected.id, track: track, position: position, system: true,
                interaction: token)
        }
        let paused = try await performDirect(input, forCall: true, authorized: { !Task.isCancelled })
        guard let position = paused.position else { return nil }
        return Paused(
            playerID: selected.id, track: revision, position: position, system: false,
            interaction: token)
    }

    func resumeAfterCall(_ saved: Paused) async -> Bool {
        guard saved.interaction == interaction, !Task.isCancelled else { return false }
        return await system.withCallPlayer { event in
            await self.resumeAfterCall(saved, event: event)
        }
    }

    private func resumeAfterCall(_ saved: Paused, event: MacNowPlayingEvent?) async -> Bool {
        guard saved.interaction == interaction, !Task.isCancelled, event?.player?.playing != true else { return false }
        let direct = directPlayers(authorized: { !Task.isCancelled })
        guard !direct.contains(where: { $0.playing == true }) else { return false }
        if saved.system {
            guard let current = event?.player, current.id == saved.playerID, current.playing == false,
                let revision = current.revision, event?.trackKey == saved.track,
                let position = current.position, abs(position - saved.position) < 2
            else { return false }
            let input = MacMediaInput(playerID: current.id, revision: revision, operation: .play)
            return (try? await system.callCommand(input)) != nil
        }
        let input = MacMediaInput(playerID: saved.playerID, revision: saved.track, operation: .play)
        return
            (try? await performDirect(
                input, forCall: true, expectedPosition: saved.position,
                authorized: { !Task.isCancelled })) != nil
    }
}

private final class PlaybackAppleEventErrors: NSObject, SBApplicationDelegate {
    var code: MacControlErrorCode?
    func eventDidFail(_ event: UnsafePointer<AppleEvent>, withError error: any Error) -> Any? {
        code = (error as NSError).code == -1743 ? .permissionDenied : .executionFailed
        return nil
    }
}
enum MacPlaybackAction: Equatable {
    case musicEvent(UInt32)
    case selector(String)
    static func command(_ input: MacMediaInput) throws -> Self {
        try input.validate()
        guard MacMediaInput.players.contains(input.playerID) else { throw MacControlErrorCode.invalidRequest }
        if input.playerID == "com.apple.Music" && [.play, .pause].contains(input.operation) {
            return .musicEvent(input.operation == .play ? 0x506c_6179 : 0x5061_7573)
        }
        switch input.operation {
        case .play: return .selector("play")
        case .pause: return .selector("pause")
        case .next: return .selector("nextTrack")
        case .previous: return .selector("previousTrack")
        case .seek: throw MacControlErrorCode.invalidRequest
        }
    }
}
struct ScriptingBridgePlaybackPlatform: MacPlaybackPlatform {
    @concurrent func requestPermission(player: String) async throws {
        guard MacMediaInput.players.contains(player),
            !NSRunningApplication.runningApplications(withBundleIdentifier: player).isEmpty,
            let target = NSAppleEventDescriptor(descriptorType: typeApplicationBundleID, data: Data(player.utf8))
        else {
            throw MacControlErrorCode.unsupported
        }
        guard AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true) == noErr else {
            throw MacControlErrorCode.permissionDenied
        }
    }
    private func application(_ id: String, authorized: @Sendable () -> Bool) throws -> (
        SBApplication, PlaybackAppleEventErrors, pid_t
    ) {
        guard MacMediaInput.players.contains(id), authorized(),
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first,
            !running.isTerminated
        else { throw MacControlErrorCode.unsupported }
        guard let target = NSAppleEventDescriptor(descriptorType: typeApplicationBundleID, data: Data(id.utf8)) else {
            throw MacControlErrorCode.unsupported
        }
        let permission = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
        guard permission == noErr else { throw MacControlErrorCode.permissionDenied }
        guard authorized(), let app = SBApplication(processIdentifier: running.processIdentifier), app.isRunning else {
            throw MacControlErrorCode.stale
        }
        let errors = PlaybackAppleEventErrors()
        app.delegate = errors
        app.timeout = 30
        app.sendMode = AESendMode(kAEWaitReply | kAENeverInteract | kAEDontRecord)
        return (app, errors, running.processIdentifier)
    }
    static func stopped(_ id: String) -> MacMediaPlayer {
        .init(
            id: id, name: id == "com.apple.Music" ? "Music" : "Spotify", revision: String(repeating: "0", count: 64),
            title: "", artist: "", playing: false, position: 0, duration: 0)
    }
    static func bounded(_ value: Any?) -> String {
        var text = String((value as? String ?? "").prefix(64))
        while text.utf8.count > 256 { text.removeLast() }
        return text
    }
    private func property(_ object: SBObject, _ key: String, authorized: @Sendable () -> Bool) throws -> Any? {
        guard authorized() else { throw MacControlErrorCode.stale }
        guard object.responds(to: NSSelectorFromString(key)) else { throw MacControlErrorCode.unsupported }
        return object.value(forKey: key)
    }
    func read(player id: String, authorized: @Sendable () -> Bool) throws -> MacMediaPlayer {
        let (app, errors, pid) = try application(id, authorized: authorized)
        guard authorized(), app.responds(to: NSSelectorFromString("currentTrack")),
            let track = app.value(forKey: "currentTrack") as? SBObject
        else { throw MacControlErrorCode.unsupported }
        guard authorized() else { throw MacControlErrorCode.stale }
        let title = Self.bounded(try property(track, "name", authorized: authorized))
        let artist = Self.bounded(try property(track, "artist", authorized: authorized))
        let trackID = Self.bounded(
            try property(track, id == "com.apple.Music" ? "persistentID" : "id", authorized: authorized))
        let rawDuration = (try property(track, "duration", authorized: authorized) as? NSNumber)?.doubleValue ?? 0
        let duration = id == "com.spotify.client" ? rawDuration / 1000 : rawDuration
        guard duration.isFinite, (0...604800).contains(duration), authorized() else {
            throw MacControlErrorCode.executionFailed
        }
        let position = (try property(app, "playerPosition", authorized: authorized) as? NSNumber)?.doubleValue ?? 0
        let state = (try property(app, "playerState", authorized: authorized) as? NSNumber)?.uint32Value
        let playing = state == 0x6b50_5350
        if title.isEmpty, trackID.isEmpty, state == 0x6b50_5353, errors.code != .permissionDenied {
            return Self.stopped(id)
        }
        if let error = errors.code { throw error }
        guard !title.isEmpty || !trackID.isEmpty, authorized(), app.isRunning else {
            throw MacControlErrorCode.unsupported
        }
        let identity = [
            id, String(pid), trackID, title, artist, String(duration), state == 0x6b50_5353 ? "stopped" : "",
        ]
        let revision = SHA256.hash(data: Data(identity.joined(separator: "\u{0}").utf8)).map {
            String(format: "%02x", $0)
        }.joined()
        return .init(
            id: id, name: id == "com.apple.Music" ? "Music" : "Spotify", revision: revision,
            title: title, artist: artist, playing: playing,
            position: min(max(0, position.isFinite ? position : 0), duration), duration: duration)
    }
    func perform(_ input: MacMediaInput, authorized: @Sendable () -> Bool) throws {
        let (app, errors, pid) = try application(input.playerID, authorized: authorized)
        let current =
            [.play, .pause].contains(input.operation) ? nil : try read(player: input.playerID, authorized: authorized)
        guard authorized(), current == nil || current?.revision == input.revision else {
            throw MacControlErrorCode.stale
        }
        if input.operation == .seek {
            guard input.position! <= current!.duration!, app.responds(to: NSSelectorFromString("setPlayerPosition:")),
                authorized()
            else { throw MacControlErrorCode.invalidRequest }
            app.setValue(input.position!, forKey: "playerPosition")
        } else {
            switch try MacPlaybackAction.command(input) {
            case .musicEvent(let eventID):
                guard
                    let running = NSRunningApplication.runningApplications(withBundleIdentifier: input.playerID).first,
                    running.processIdentifier == pid, !running.isTerminated, authorized()
                else { throw MacControlErrorCode.stale }
                let event = NSAppleEventDescriptor(
                    eventClass: 0x686f_6f6b, eventID: eventID,
                    targetDescriptor: NSAppleEventDescriptor(processIdentifier: running.processIdentifier),
                    returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
                do { _ = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 0.5) } catch {
                    throw (error as NSError).code == -1743 ? MacControlErrorCode.permissionDenied : .executionFailed
                }
            case .selector(let selector):
                let action = NSSelectorFromString(selector)
                guard app.responds(to: action), authorized() else { throw MacControlErrorCode.unsupported }
                _ = app.perform(action)
            }
        }
        if let error = errors.code { throw error }
    }
}
