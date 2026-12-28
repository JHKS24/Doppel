import AndroidRelayCore
import Foundation

struct SecureButtonReading: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    struct Button: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        let name: String
        let x: Int
        let y: Int
        let width: Int
        let height: Int
        var description: String { "SecureButton(redacted)" }
        var debugDescription: String { description }
    }
    static let capability = "secureButtonsV1"
    static let parameters = ["secureButtons": "true"]
    static let empty = Self(width: 0, height: 0, buttons: [])
    let width: Int
    let height: Int
    let buttons: [Button]
    var description: String { "SecureButtonReading(redacted)" }
    var debugDescription: String { description }

    var checked: Self {
        guard (1...20_000).contains(width), (1...20_000).contains(height), buttons.count <= 8 else { return .empty }
        let valid = buttons.filter {
            !$0.name.isEmpty && $0.name.utf16.count <= 40 && $0.name.first?.isNumber == false
                && $0.name.contains(where: \.isLetter)
                && $0.x >= 0 && $0.y >= 0 && $0.width > 0 && $0.height > 0
                && $0.width <= width - $0.x && $0.height <= height - $0.y
        }
        return valid.isEmpty ? .empty : Self(width: width, height: height, buttons: valid)
    }
    var encoded: String { ((try? JSONEncoder().encode(self)) ?? Data("{}".utf8)).base64EncodedString() }
}

enum MirrorDarkness: Equatable, Sendable { case lit, partly, wholly }

@MainActor protocol MirrorSecureButtonDrawing: AnyObject {
    func drawSecureButtons(_ reading: SecureButtonReading, to handle: ExternalProcessHandle) throws
}

@MainActor final class SecureButtonGuide {
    struct Window {
        let id: UUID
        let device: String
        let draw: (SecureButtonReading) throws -> Void
    }
    private static let failureLimit = 3
    private static let darkerScreenStart = 5
    private let window: @MainActor () -> Window?
    private let supports: @MainActor (String) async throws -> Bool
    private let read: @MainActor (String) async throws -> SecureButtonReading
    private let sleep: @MainActor (Duration) async throws -> Void
    private var supported: (id: UUID, device: String, answer: Bool)?
    private var shown: Window?
    private var drawn = SecureButtonReading.empty
    private var darkness = MirrorDarkness.lit
    private var empty = 0
    private var generation = UUID()
    private var task: Task<Void, Never>?

    init(
        window: @escaping @MainActor () -> Window?, supports: @escaping @MainActor (String) async throws -> Bool,
        read: @escaping @MainActor (String) async throws -> SecureButtonReading,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.window = window
        self.supports = supports
        self.read = read
        self.sleep = sleep
    }
    deinit { task?.cancel() }

    static func pause(afterEmptyReads empty: Int, darkness: MirrorDarkness) -> Duration? {
        switch empty {
        case 0: .milliseconds(500)
        case ...6: .milliseconds(400)
        case _ where darkness != .wholly: nil
        case ...20: .seconds(2)
        default: .seconds(5)
        }
    }

    func screenChanged(_ darkness: MirrorDarkness) {
        generation = UUID()
        task?.cancel()
        task = nil
        empty = darkness == self.darkness ? min(empty, Self.darkerScreenStart) : 0
        self.darkness = darkness
        guard darkness != .lit, let owner = window() else {
            draw(.empty)
            return
        }
        if let shown, shown.id != owner.id || shown.device != owner.device { draw(.empty) }
        let token = generation
        task = Task { [weak self] in await self?.follow(owner, darkness: darkness, token: token) }
    }
    func finish() async { await task?.value }

    private func owns(_ owner: Window, _ token: UUID) -> Bool {
        guard generation == token, !Task.isCancelled else { return false }
        guard let live = window(), live.id == owner.id, live.device == owner.device else {
            draw(.empty)
            return false
        }
        return true
    }
    private func follow(_ owner: Window, darkness: MirrorDarkness, token: UUID) async {
        var failures = 0
        while owns(owner, token) {
            do {
                if supported?.id != owner.id || supported?.device != owner.device {
                    let answer = try await supports(owner.device)
                    guard owns(owner, token) else { return }
                    supported = (owner.id, owner.device, answer)
                }
                guard supported?.answer == true else { return }
                let reading = try await read(owner.device).checked
                guard owns(owner, token) else { return }
                failures = 0
                empty = reading.buttons.isEmpty ? empty + 1 : 0
                draw(reading, on: owner)
            } catch {
                guard owns(owner, token) else { return }
                draw(.empty)
                failures += 1
                empty += 1
                if failures == Self.failureLimit { return }
            }
            guard let pause = Self.pause(afterEmptyReads: empty, darkness: darkness) else { return }
            do { try await sleep(pause) } catch { return }
        }
    }
    private func draw(_ reading: SecureButtonReading, on owner: Window? = nil) {
        guard reading != drawn else { return }
        guard let target = owner ?? shown else { return }
        drawn = reading
        shown = reading.buttons.isEmpty ? nil : target
        try? target.draw(reading)
    }
}
