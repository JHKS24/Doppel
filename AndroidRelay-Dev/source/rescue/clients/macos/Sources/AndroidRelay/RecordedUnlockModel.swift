import AndroidRelayCore
import Foundation

public enum MirrorLabUnlockMacroState: Equatable, Sendable {
    case notConfigured, ready, recording(stepCount: Int), running, failed(String)
}

public enum MirrorLabUnlockPath: String, Sendable, CaseIterable {
    case normal, accidentalTouchProtection
}

@MainActor
public protocol MirrorLabUnlockMacroControlling: AnyObject {
    var state: MirrorLabUnlockMacroState { get }
    var isPreparingRecording: Bool { get }
    var autoRunAfterWake: Bool { get set }
    func startRecording()
    func finishRecording() async throws
    func cancelRecording()
    func run() async throws
    func delete() async throws
    func startRecording(path: MirrorLabUnlockPath)
    func run(path: MirrorLabUnlockPath?) async throws
    func delete(path: MirrorLabUnlockPath) async throws
    func isConfigured(_ path: MirrorLabUnlockPath) -> Bool
}

extension MirrorLabUnlockMacroControlling {
    public var isPreparingRecording: Bool { false }
    public func startRecording() { startRecording(path: .normal) }
    public func run() async throws { try await run(path: nil) }
    public func delete() async throws { try await delete(path: .normal) }
}

public enum MirrorLabUnlockMacroError: String, Error, LocalizedError {
    case notConfigured, busy, noDevice, storage, loginLocked, mainAppRequired, migrationUnavailable,
        migrationDeleteFailed, invalidRecording, recordingLimit
    case orientationChanged, streamLost, screenOff, inputRefused, userInput, wakeFailed, freshFrameTimeout, cancelled
    case stillLocked, verificationUnavailable, protectionNotRecorded, protectionStillShowing

    public var errorDescription: String? {
        switch self {
        case .notConfigured: L10n.text("저장된 잠금 해제 동작이 없어요")
        case .busy: L10n.text("잠금 해제 동작이 이미 진행 중이에요")
        case .noDevice: L10n.text("폰 연결을 확인하세요")
        case .storage: L10n.text("잠금 해제 동작의 키체인에 접근할 수 없어요")
        case .loginLocked: L10n.text("로그인 키체인이 잠겨 있어요. Mac에서 키체인을 직접 연 뒤 다시 시도해 주세요.")
        case .mainAppRequired: L10n.render("잠금 해제 기록은 메인 앱에서만 관리해요. \(RelayIdentity.current.name) 메인 앱 연결을 확인해 주세요.")
        case .migrationUnavailable:
            L10n.text("이전 잠금 해제 기록에 접근할 수 없어 옮기지 못했어요. 이 Mac에서 동작을 다시 기록해 주세요. 이전 기록은 지우지 않았어요.")
        case .migrationDeleteFailed: L10n.text("기록을 로그인 키체인에 옮겼지만 이전 기록을 지우지 못했어요. 이전 키체인의 접근 권한을 확인해 주세요.")
        case .invalidRecording: L10n.text("완료된 터치 동작과 키보드 입력을 다시 기록하세요")
        case .recordingLimit: L10n.text("기록 한도를 넘었어요. 60초 이내로 다시 기록하세요")
        case .orientationChanged: L10n.text("기록할 때와 같은 방향으로 폰을 돌려 주세요")
        case .streamLost: L10n.text("영상 연결이 끊겨 잠금 해제 동작을 멈췄어요")
        case .screenOff: L10n.text("폰 화면이 꺼져 잠금 해제 동작을 멈췄어요")
        case .inputRefused: L10n.text("폰이 입력을 거부해 잠금 해제 동작을 멈췄어요")
        case .userInput: L10n.text("직접 입력하여 잠금 해제 동작을 멈췄어요")
        case .wakeFailed: L10n.text("폰 화면을 켜지 못했어요")
        case .freshFrameTimeout: L10n.text("새 화면을 받지 못해 잠금 해제 동작을 멈췄어요")
        case .cancelled: L10n.text("잠금 해제 동작을 취소했어요")
        case .protectionNotRecorded: L10n.text("어두운 곳에서 오동작 방지 화면이 떴어요. 센서를 가리지 말고 밝은 곳에서 화면을 닫거나 오동작 방지 순서를 기록하세요.")
        case .protectionStillShowing: L10n.text("오동작 방지 화면이 닫혔는지 확인하지 못했어요. 밝은 곳에서 화면을 직접 닫아 주세요. 다시 입력하지 않았어요.")
        case .stillLocked: L10n.text("동작을 재생했지만 폰이 아직 잠겨 있어요")
        case .verificationUnavailable: L10n.text("동작을 재생했지만 잠금 해제 여부를 확인할 수 없어요")
        }
    }
}

public protocol MirrorLabUnlockMacroStore {
    func load(deviceID: String) throws -> Data?
    func save(_ data: Data, deviceID: String) throws
    func delete(deviceID: String) throws
}

struct MirrorLabUnlockMacroPoint: Codable, Equatable {
    var x: Double
    var y: Double
    func pixels(width: Int, height: Int) throws -> (x: Int, y: Int) {
        guard width > 1, height > 1, x.isFinite, y.isFinite,
            (0...1).contains(x), (0...1).contains(y)
        else { throw MirrorLabUnlockMacroError.invalidRecording }
        return (Int((x * Double(width - 1)).rounded()), Int((y * Double(height - 1)).rounded()))
    }
}

struct MirrorLabUnlockMacroStep: Codable {
    var offset: Double
    var phase: InputRecordPhase
    var point: MirrorLabUnlockMacroPoint?
    var text = Data()
    var usage: Int?
    var repeatCount = 0
    var modifiers = 0
    var key: String?
    var systemKey: String?

    func validate() throws {
        guard offset.isFinite, (0...60).contains(offset) else { throw MirrorLabUnlockMacroError.recordingLimit }
        switch phase {
        case .down, .move, .up:
            guard let point, text.isEmpty, usage == nil, repeatCount == 0, modifiers == 0,
                key == nil, systemKey == nil
            else { throw MirrorLabUnlockMacroError.invalidRecording }
            _ = try point.pixels(width: 2, height: 2)
        case .text:
            guard point == nil, usage == nil, repeatCount == 0, modifiers == 0, key == nil, systemKey == nil,
                let value = String(data: text, encoding: .utf8), InputRecordKeyboard.validTextChunk(value)
            else {
                throw MirrorLabUnlockMacroError.invalidRecording
            }
        case .keyDown, .keyUp:
            guard let usage, InputRecordKeyboard.keyCodes.contains(usage),
                modifiers >= 0, modifiers & ~InputRecordKeyboard.metaMask == 0,
                point == nil, text.isEmpty, key == nil, systemKey == nil, (0...10_000).contains(repeatCount),
                phase == .keyDown || repeatCount == 0
            else { throw MirrorLabUnlockMacroError.invalidRecording }
        case .key:
            guard point == nil, text.isEmpty, usage == nil, modifiers == 0, repeatCount == 0,
                (systemKey == nil && ["back", "home", "recents"].contains(key ?? ""))
                    || (key == nil && systemKey.flatMap(InputRecordKeyboard.SystemKey.init(rawValue:)) != nil)
            else {
                throw MirrorLabUnlockMacroError.invalidRecording
            }
        case .cancel:
            guard point == nil, text.isEmpty, usage == nil, modifiers == 0, repeatCount == 0,
                key == nil, systemKey == nil
            else { throw MirrorLabUnlockMacroError.invalidRecording }
        default: throw MirrorLabUnlockMacroError.invalidRecording
        }
    }
    mutating func clear() {
        text.resetBytes(in: 0..<text.count)
        text.removeAll(keepingCapacity: false)
        point?.x = 0
        point?.y = 0
        point = nil
        usage = nil
        repeatCount = 0
        modifiers = 0
        key = nil
        systemKey = nil
        offset = 0
    }
}

final class MirrorLabUnlockMacroDocument: Codable, CustomDebugStringConvertible, CustomReflectable {
    var debugDescription: String { "RecordedUnlockDocument(redacted)" }
    var customMirror: Mirror { Mirror(self, children: [:]) }
    var orientation: UInt8 = 0
    var captureGeometry: RecordedUnlockGeometry?
    var steps: [MirrorLabUnlockMacroStep] = []

    func validate(allowEmpty: Bool = false) throws {
        guard orientation < 4, steps.count <= 4096,
            allowEmpty || !steps.isEmpty
        else { throw MirrorLabUnlockMacroError.invalidRecording }
        var touching = false
        var keys = Set<Int>()
        var previous = 0.0
        for (index, step) in steps.enumerated() {
            try step.validate()
            guard step.offset >= previous, index != 0 || step.offset == 0 else {
                throw MirrorLabUnlockMacroError.invalidRecording
            }
            previous = step.offset
            switch step.phase {
            case .down:
                guard !touching else { throw MirrorLabUnlockMacroError.invalidRecording }
                touching = true
            case .move:
                guard touching else { throw MirrorLabUnlockMacroError.invalidRecording }
            case .up:
                guard touching else { throw MirrorLabUnlockMacroError.invalidRecording }
                touching = false
            case .keyDown:
                guard let usage = step.usage, keys.insert(usage).inserted || step.repeatCount > 0 else {
                    throw MirrorLabUnlockMacroError.invalidRecording
                }
            case .keyUp:
                guard let usage = step.usage, keys.remove(usage) != nil else {
                    throw MirrorLabUnlockMacroError.invalidRecording
                }
            case .cancel:
                touching = false
                keys.removeAll()
            default: break
            }
        }
        guard !touching, keys.isEmpty else { throw MirrorLabUnlockMacroError.invalidRecording }
    }
    func clear() {
        for index in steps.indices { steps[index].clear() }
        steps.removeAll(keepingCapacity: false)
        orientation = 0
        captureGeometry = nil
    }
    deinit { clear() }
}

final class MirrorLabUnlockMacroArchive: Codable, CustomDebugStringConvertible, CustomReflectable {
    var debugDescription: String { "RecordedUnlockArchive(redacted)" }
    var customMirror: Mirror { Mirror(self, children: [:]) }
    var version = 1
    var autoRunAfterWake = false
    var migrationNotice: String?
    var paths: [String: MirrorLabUnlockMacroDocument] = [:]
    var previous: [String: MirrorLabUnlockMacroDocument]?
    func validate() throws {
        guard version == 1, paths.keys.allSatisfy({ MirrorLabUnlockPath(rawValue: $0) != nil }) else {
            throw MirrorLabUnlockMacroError.invalidRecording
        }
        for document in paths.values { try document.validate() }
    }
    func clear() {
        for document in paths.values { document.clear() }
        paths.removeAll(keepingCapacity: false)
        previous = nil
    }
    deinit { clear() }
}
