import AndroidRelayCore
import Foundation

enum MirrorScreenOffState: Equatable {
    enum Failure: Equatable { case unavailable, unconfirmed, commandWrite }
    case idle, requested(UUID), confirmed(UUID), failed(UUID, Failure)

    var requestID: UUID? {
        switch self {
        case .idle: nil
        case .requested(let id), .confirmed(let id), .failed(let id, _): id
        }
    }

    func confirmingDisplayOff() -> Self {
        switch self {
        case .requested(let id), .failed(let id, .unconfirmed): .confirmed(id)
        default: self
        }
    }
}

enum MirrorDisplayState: String, Sendable {
    case on = "ON", off = "OFF", doze = "DOZE", dozeSuspend = "DOZE_SUSPEND"
    var asleep: Bool { self != .on }
}

enum MirrorScreenPower {
    static func read(adbURL: URL, serial: String) async throws -> MirrorDisplayState? {
        try await read(adbURL: adbURL, serial: serial, runner: LiveCommandRunner(timeout: 1, outputLimit: 65_536))
    }
    static func read(adbURL: URL, serial: String, runner: any CommandRunning) async throws -> MirrorDisplayState? {
        let result = try await runner.run(
            executableURL: adbURL,
            arguments: ["-s", serial, "shell", "cmd", "display", "get-displays"])
        guard result.exitCode == 0 else { return nil }
        return parse(result.standardOutput)
    }
    static func parse(_ text: String) -> MirrorDisplayState? {
        let lines = text.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("Display id 0:") }
        guard lines.count == 1, let line = lines.first,
            let match = line.range(of: #"\bstate (OFF|ON|DOZE|DOZE_SUSPEND)\b"#, options: .regularExpression)
        else { return nil }
        return MirrorDisplayState(rawValue: String(line[match].dropFirst(6)))
    }
}
