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
    private let sleep: @Sendable () async throws -> Void
    init(
        platform: any MacPlaybackPlatform = ScriptingBridgePlaybackPlatform(),
        sleep: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(100)) }
    ) {
        self.platform = platform
        self.sleep = sleep
    }
    func requestPermission(player: String) async throws {
        guard MacMediaInput.players.contains(player) else { throw MacControlErrorCode.invalidRequest }
        try await platform.requestPermission(player: player)
    }
    func snapshot(authorized: @escaping @Sendable () -> Bool) throws -> MacControlState {
        guard authorized() else { throw MacControlErrorCode.stale }
        let players = MacMediaInput.players.sorted().map { id -> MacMediaPlayer in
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
        guard authorized() else { throw MacControlErrorCode.stale }
        return .init(mediaPlayers: players)
    }
    func command(_ input: MacMediaInput, authorized: @escaping @Sendable () -> Bool) async throws -> MacControlState {
        try input.validate()
        guard authorized() else { throw MacControlErrorCode.stale }
        let before = try platform.read(player: input.playerID, authorized: authorized)
        try before.validate()
        guard before.error == nil else { throw before.error! }
        if input.operation != .play && input.operation != .pause {
            guard before.revision == input.revision else { throw MacControlErrorCode.stale }
        }
        if input.operation == .seek {
            guard let duration = before.duration, input.position! <= duration else {
                throw MacControlErrorCode.invalidRequest
            }
        }
        guard authorized() else { throw MacControlErrorCode.stale }
        try platform.perform(input, authorized: authorized)
        for attempt in 0..<10 {
            guard authorized() else { throw MacControlErrorCode.stale }
            let after = try platform.read(player: input.playerID, authorized: authorized)
            try after.validate()
            guard after.error == nil else { throw after.error! }
            if input.operation == .seek && after.revision != before.revision { throw MacControlErrorCode.stale }
            let rewound = before.position.flatMap { old in after.position.map { $0 < old && $0 <= 1 } } == true
            let applied: Bool
            switch input.operation {
            case .play: applied = after.playing == true
            case .pause: applied = after.playing == false
            case .seek:
                applied = after.revision == before.revision && abs((after.position ?? -100) - input.position!) <= 1
            case .next:
                applied =
                    after.revision != before.revision || rewound || (before.playing == true && after.playing == false)
            case .previous: applied = after.revision != before.revision || rewound
            }
            if applied { return try snapshot(authorized: authorized) }
            if attempt < 9 { try await sleep() }
        }
        throw MacControlErrorCode.executionFailed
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
    func requestPermission(player: String) async throws {
        try await MainActor.run {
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
    }
    private func application(_ id: String, authorized: @Sendable () -> Bool) throws -> (
        SBApplication, PlaybackAppleEventErrors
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
        return (app, errors)
    }
    private func bounded(_ value: Any?) -> String { String((value as? String ?? "").prefix(64)) }
    private func property(_ object: SBObject, _ key: String, authorized: @Sendable () -> Bool) throws -> Any? {
        guard authorized() else { throw MacControlErrorCode.stale }
        guard object.responds(to: NSSelectorFromString(key)) else { throw MacControlErrorCode.unsupported }
        return object.value(forKey: key)
    }
    func read(player id: String, authorized: @Sendable () -> Bool) throws -> MacMediaPlayer {
        let (app, errors) = try application(id, authorized: authorized)
        guard authorized(), app.responds(to: NSSelectorFromString("currentTrack")),
            let track = app.value(forKey: "currentTrack") as? SBObject
        else { throw MacControlErrorCode.unsupported }
        guard authorized() else { throw MacControlErrorCode.stale }
        let title = bounded(try property(track, "name", authorized: authorized))
        let artist = bounded(try property(track, "artist", authorized: authorized))
        let trackID = bounded(
            try property(track, id == "com.apple.Music" ? "persistentID" : "id", authorized: authorized))
        let rawDuration = (try property(track, "duration", authorized: authorized) as? NSNumber)?.doubleValue ?? 0
        let duration = id == "com.spotify.client" ? rawDuration / 1000 : rawDuration
        guard duration.isFinite, (0...604800).contains(duration), authorized() else {
            throw MacControlErrorCode.executionFailed
        }
        let position = (try property(app, "playerPosition", authorized: authorized) as? NSNumber)?.doubleValue ?? 0
        let playing =
            (try property(app, "playerState", authorized: authorized) as? NSNumber)?.uint32Value == 0x6b50_5350
        if let error = errors.code { throw error }
        guard !title.isEmpty || !trackID.isEmpty, authorized(), app.isRunning else {
            throw MacControlErrorCode.unsupported
        }
        let revision = SHA256.hash(
            data: Data([id, trackID, title, artist, String(duration)].joined(separator: "\u{0}").utf8)
        ).map { String(format: "%02x", $0) }.joined()
        return .init(
            id: id, name: id == "com.apple.Music" ? "Music" : "Spotify", revision: revision,
            title: title, artist: artist, playing: playing,
            position: min(max(0, position.isFinite ? position : 0), duration), duration: duration)
    }
    func perform(_ input: MacMediaInput, authorized: @Sendable () -> Bool) throws {
        let (app, errors) = try application(input.playerID, authorized: authorized)
        let current = try read(player: input.playerID, authorized: authorized)
        guard authorized() else { throw MacControlErrorCode.stale }
        if input.operation != .play && input.operation != .pause {
            guard current.revision == input.revision else { throw MacControlErrorCode.stale }
        }
        if input.operation == .seek {
            guard input.position! <= current.duration!, app.responds(to: NSSelectorFromString("setPlayerPosition:")),
                authorized()
            else { throw MacControlErrorCode.invalidRequest }
            app.setValue(input.position!, forKey: "playerPosition")
        } else {
            switch try MacPlaybackAction.command(input) {
            case .musicEvent(let eventID):
                guard
                    let running = NSRunningApplication.runningApplications(withBundleIdentifier: input.playerID).first,
                    !running.isTerminated, authorized()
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
