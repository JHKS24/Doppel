import Darwin
import Foundation

public enum ScreenGuardPipe {
    public static func readChunk(from handle: FileHandle) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = Darwin.read(handle.fileDescriptor, &bytes, bytes.count)
            if count >= 0 { return Data(bytes.prefix(count)) }
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

public enum ScreenGuardReleaseReason: String, Codable, Sendable {
    case none, drag, disabled, locked, call, restored, unknown
    case callStateUnavailable = "call_state_unavailable"
    case localRelease = "local_release", desktopStop = "desktop_stop", displayChanged = "display_changed"
    case unlockRequired = "unlock_required", phonePermissionRevoked = "phone_permission_revoked"
    case permissionRevoked = "permission_revoked", accessibilityConflict = "accessibility_conflict"
    case inputIncompatible = "input_incompatible", screenOff = "screen_off"
    case systemInterruption = "system_interruption", heartbeatLost = "heartbeat_lost", sessionLimit = "session_limit"
    case uiTimeout = "ui_timeout", serviceReconnected = "service_reconnected"
    case setupTouch = "setup_touch"
    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
    public var permitsRestoration: Bool {
        switch self {
        case .none, .desktopStop, .restored, .displayChanged: true
        default: ScreenGuardRecoveryPolicy.automaticallyRearms(rawValue)
        }
    }
}

public struct ScreenGuardReply: Codable, Sendable, Equatable {
    public var lastReleaseReason: ScreenGuardReleaseReason? = nil
    public let version: Int?
    public let ok: Bool?
    public let phase: String?
    public let reason: String?
    public let error: String?
    public let session: String?
    public let apkPath: String?
    public let remainingMs: Int64?
    public let allowed: Bool?
    public let accessibilityReady: Bool?
    public let sdkReady: Bool?
    public let physicalRootProbe: Bool?
    public static func fromGateway(_ result: V2GatewayResult) -> Self? {
        guard let phase = result.guardPhase else { return nil }
        return Self(
            version: 1, ok: true, phase: phase.rawValue, reason: result.guardReason ?? "unavailable",
            error: nil, session: nil, apkPath: nil, remainingMs: nil, allowed: nil,
            accessibilityReady: nil, sdkReady: nil, physicalRootProbe: nil)
    }
    public func release(of lease: String, noticed: String? = nil) -> Self? {
        if session == lease { return phase == "released" ? self : nil }
        guard phase == "idle", session?.isEmpty == true, accessibilityReady == true else { return nil }
        return Self(
            version: version, ok: ok, phase: "released",
            reason: noticed ?? ScreenGuardReleaseReason.serviceReconnected.rawValue,
            error: nil, session: lease, apkPath: nil, remainingMs: nil, allowed: allowed,
            accessibilityReady: accessibilityReady, sdkReady: sdkReady, physicalRootProbe: nil)
    }
}
public enum ScreenGuardReleaseBehavior: String, CaseIterable, Sendable {
    case show, sleep, lock
    public var title: String {
        switch self {
        case .show: L10n.render("화면 켜기")
        case .sleep: L10n.render("화면 끄기, AOD")
        case .lock: L10n.render("기기 잠금")
        }
    }
}
public struct ScreenGuardClient: Sendable {
    public let executableURL: URL
    public let serial: String
    private let runner: any CommandRunning
    public init(executableURL: URL, serial: String, runner: any CommandRunning = LiveCommandRunner()) {
        self.executableURL = executableURL
        self.serial = serial
        self.runner = runner
    }
    public func request(_ action: String, session: String = "") async throws -> ScreenGuardReply {
        guard ["prepare", "status", "stop", "recheck", "rechecked"].contains(action) else {
            throw ScreenGuardError.invalidReply
        }
        let seconds: Int64
        if action == "prepare" {
            let clock = try await runner.run(
                executableURL: executableURL, arguments: ["-s", serial, "shell", "date", "+%s"])
            guard clock.exitCode == 0, clock.standardOutput.utf8.count < 32,
                let value = Int64(clock.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)),
                value >= 0, value <= (Int64.max - 20_000) / 1_000
            else { throw ScreenGuardError.unavailable }
            seconds = value
        } else {
            seconds = Int64(Date().timeIntervalSince1970)
        }
        let json: [String: String] = [
            "action": action, "session": session,
            "expiry": String(seconds * 1_000 + 20_000),
        ]
        let encoded = try JSONEncoder().encode(json).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let result = try await runner.run(
            executableURL: executableURL,
            arguments: [
                "-s", serial, "shell", "content", "read", "--uri",
                "content://\(RelayIdentity.current.authorityPrefix).guard/request/" + encoded,
            ])
        guard result.exitCode == 0, result.standardOutput.utf8.count < 8_192,
            let data = result.standardOutput.data(using: .utf8)
        else { throw ScreenGuardError.unavailable }
        let value = try JSONDecoder().decode(ScreenGuardReply.self, from: data)
        guard value.ok == true, value.version == 1 else {
            throw ScreenGuardError.rejected(value.error ?? "unavailable")
        }
        return value
    }
    public static func shellCommand(apkPath: String, session: String, physicalRootProbe: Bool = false) throws -> String
    {
        let helper = try helperCommand(apkPath: apkPath, session: session)
        let restore = helper.replacingOccurrences(
            of: "CLASSPATH='\(apkPath)' app_process /",
            with: "CLASSPATH=\"$apk\" exec app_process /")
        return helper + (physicalRootProbe ? " --physical-root" : "") + "; "
            + "apk='\(apkPath)'; if [ ! -r \"$apk\" ]; then "
            + "apk=$(cmd package path \(RelayIdentity.current.companionPackage) | "
            + #"sed -n '/\.\./d;s|^package:\(/data/app/[a-zA-Z0-9_~+=./-]*/base\.apk\)$|\1|p'); fi; "#
            + "[ -n \"$apk\" ] && " + restore + " --restore-double-tap"
    }
    private static func helperCommand(apkPath: String, session: String) throws -> String {
        guard UUID(uuidString: session) != nil, apkPath.hasPrefix("/data/app/"), apkPath.hasSuffix("/base.apk"),
            !apkPath.contains(".."), apkPath.utf8.count < 1_024,
            apkPath.unicodeScalars.allSatisfy({
                CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_~+=./-")
                    .contains($0)
            })
        else {
            throw ScreenGuardError.invalidReply
        }
        return "CLASSPATH='\(apkPath)' app_process / local.androidrelay.companion.guard.shell.GuardShellMain \(session)"
    }
    public static func releaseCommand(apkPath: String, session: String, behavior: ScreenGuardReleaseBehavior) throws
        -> String
    {
        guard behavior != .show else { throw ScreenGuardError.invalidReply }
        return try helperCommand(apkPath: apkPath, session: session)
            .replacingOccurrences(of: "guard.shell.GuardShellMain", with: "guard.shell.GuardReleaseShellMain") + " "
            + behavior.rawValue
    }
    public func applyReleaseBehavior(_ behavior: ScreenGuardReleaseBehavior, apkPath: String, session: String)
        async throws
    {
        guard behavior != .show else { return }
        let command = try Self.releaseCommand(apkPath: apkPath, session: session, behavior: behavior)
        let result = try await runner.run(
            executableURL: executableURL, arguments: ["-s", serial, "shell", "-T", command])
        guard result.exitCode == 0, result.standardOutput.utf8.count < 8_192,
            let data = result.standardOutput.data(using: .utf8),
            let reply = try? JSONDecoder().decode(ScreenGuardReply.self, from: data), reply.ok == true
        else {
            throw ScreenGuardError.unavailable
        }
    }
}
public enum ScreenGuardError: Error, LocalizedError, Sendable {
    case unavailable, invalidReply, rejected(String)
    public var errorDescription: String? {
        let code: String
        switch self {
        case .unavailable: code = "unavailable"
        case .invalidReply: code = "invalid"
        case .rejected(let value): code = value
        }
        return Self.message(code)
    }
    public static func message(_ code: String) -> String {
        switch code {
        case "mac_capture_permission":
            L10n.render("Mac의 화면 기록 권한이 필요해요. 실제 폰 화면 창에서 가림막이 가려지지 않는지 확인하며 화면 파일은 저장하지 않아요. ‘Mac 권한 확인’을 눌러 주세요.")
        case "accessibility_required":
            L10n.render(
                "폰의 접근성이 꺼져 있어 화면을 가리지 못했어요. 폰 설정의 접근성에서 ‘\(RelayIdentity.current.name) 화면 보호’를 켜 주세요. 갤럭시에서는 ‘설치된 앱’ 안에 있어요. ‘제한된 설정’ 창이 뜨면 폰 앱 정보의 ⋮ 메뉴에서 ‘제한된 설정 허용’을 먼저 눌러 주세요."
            )
        case "guard_disabled":
            L10n.render("화면 보호가 꺼져 있어요. 폰의 ‘화면 보호’ 설정에서 허용해 주세요.")
        case "phone_permission", "phone_permission_revoked":
            L10n.render("폰에 화면 보호 권한이 없어요. 폰의 ‘화면 보호’ 설정에서 권한을 허용해 주세요.")
        case "unlock_required": L10n.render("폰 잠금을 푼 뒤 다시 가려 주세요.")
        case "screen_not_on": L10n.render("폰 화면이 켜지면 자동으로 가리기 상태를 다시 확인해요.")
        case "connection_wait": L10n.render("연결이 끊겨 폰 화면을 가리지 못하고 있어요. 연결이 돌아오면 다시 가려요.")
        case "mirror_window_missing": L10n.render("폰 화면 창을 찾지 못했어요. 화면을 다시 열어 주세요.")
        case "renderer_wait": L10n.render("폰 영상이 준비되면 가리기 상태를 다시 확인해요. 폰 화면은 가리지 않았어요.")
        case "mirror_content_black", "hidden_probe_unavailable":
            L10n.render("폰 영상이 어두워 가리기 상태를 확인하지 못했어요. 폰에서 내용이 보이는 화면을 열어 주세요.")
        case "mirror_cover_missing": L10n.render("폰 영상의 가리기 준비를 확인하지 못했어요. 화면을 다시 열어 주세요.")
        case "mirror_marker_missing": L10n.render("폰 화면 창에서 검증 표시를 확인하지 못했어요. 폰 화면은 가리지 않았어요.")
        case "mirror_marker_present": L10n.render("가림막이 Mac 영상에도 보여 절전을 취소했어요.")
        case "accessibility_conflict": L10n.render("사용 중인 접근성 기능과 함께 화면을 가릴 수 없어요. 폰 화면은 그대로 둬요.")
        case "input_incompatible": L10n.render("폰의 터치 입력과 함께 쓸 수 없어 가리기를 풀었어요.")
        case "call": L10n.render("통화 중에는 화면을 가리지 않아요. 통화가 끝난 뒤 다시 켜 주세요.")
        case "panel_interrupted", "panel_power_unavailable":
            L10n.render("폰을 깨어 있게 하고 화면을 가리는 상태를 유지하지 못했어요. 폰 상태를 확인해 주세요.")
        case "overlay_unavailable": L10n.render("폰이 가리기 창을 띄우지 못했어요. 폰을 다시 시작한 뒤 다시 가려 주세요.")
        case "call_state_unavailable": L10n.render("폰의 통화 상태를 확인하지 못해 화면을 가리지 않았어요. 통화 중이 아니라면 다시 가려 주세요.")
        case "surface_unavailable": L10n.render("폰의 가리기 화면이 아직 준비되지 않아 가리지 못했어요. 다시 가려 주세요.")
        default: L10n.render("이 기기에서 가리기 상태를 확인하지 못했어요. 화면은 그대로 둬요. 폰 설정에서 다시 확인해 주세요.")
        }
    }
}

public struct ScreenGuardLines: Sendable {
    private var pending = Data()
    public init() {}
    public mutating func append(_ data: Data) throws -> [ScreenGuardReply] {
        pending.append(data)
        guard pending.count <= 16_384 else { throw ScreenGuardError.invalidReply }
        var replies: [ScreenGuardReply] = []
        while let end = pending.firstIndex(of: 10) {
            let line = pending.prefix(upTo: end)
            pending.removeSubrange(...end)
            guard line.count < 8_192 else { throw ScreenGuardError.invalidReply }
            guard let reply = try? JSONDecoder().decode(ScreenGuardReply.self, from: Data(line)), reply.version == 1
            else { continue }
            replies.append(reply)
        }
        return replies
    }
}
