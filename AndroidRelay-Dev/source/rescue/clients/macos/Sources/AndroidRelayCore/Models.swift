import Foundation

public enum ExternalTool: String, CaseIterable, Identifiable, Sendable {
    case adb
    case scrcpy

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .adb: "ADB"
        case .scrcpy: "scrcpy"
        }
    }
}

public struct ToolState: Identifiable, Equatable, Sendable {
    public let kind: ExternalTool
    public let executableURL: URL?

    public init(kind: ExternalTool, executableURL: URL?) {
        self.kind = kind
        self.executableURL = executableURL
    }

    public var id: ExternalTool { kind }
    public var isAvailable: Bool { executableURL != nil }
}

public enum DeviceTransport: String, Sendable {
    case usb
    case network
    case emulator
    case unknown
}

public enum DeviceAuthorization: String, Sendable {
    case ready = "device"
    case unauthorized
    case offline
    case recovery
    case unknown
}

public struct AndroidDevice: Identifiable, Equatable, Sendable {
    public let serial: String
    public let authorization: DeviceAuthorization
    public let transport: DeviceTransport
    public let model: String?
    public let product: String?

    public init(
        serial: String,
        authorization: DeviceAuthorization,
        transport: DeviceTransport,
        model: String?,
        product: String?
    ) {
        self.serial = serial
        self.authorization = authorization
        self.transport = transport
        self.model = model
        self.product = product
    }

    public var id: String { serial }
    public var isReady: Bool { authorization == .ready }
    public var displayName: String { model?.replacingOccurrences(of: "_", with: " ") ?? serial }
}

public struct NetworkEndpoint: Equatable, Sendable, CustomStringConvertible {
    public let host: String
    public let port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    public var description: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    public static func parse(_ input: String, defaultPort: UInt16 = 5555) -> NetworkEndpoint? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \Character.isWhitespace) else { return nil }

        if value.hasPrefix("[") {
            guard let closingBracket = value.firstIndex(of: "]") else { return nil }
            let host = String(value[value.index(after: value.startIndex)..<closingBracket])
            let suffix = value[value.index(after: closingBracket)...]
            guard suffix.first == ":", let port = parsePort(String(suffix.dropFirst())) else { return nil }
            return host.isEmpty ? nil : NetworkEndpoint(host: host, port: port)
        }

        let colonCount = value.filter { $0 == ":" }.count
        if colonCount == 0 {
            return NetworkEndpoint(host: value, port: defaultPort)
        }
        guard colonCount == 1, let separator = value.lastIndex(of: ":") else { return nil }
        let host = String(value[..<separator])
        guard let port = parsePort(String(value[value.index(after: separator)...])), !host.isEmpty else { return nil }
        return NetworkEndpoint(host: host, port: port)
    }

    private static func parsePort(_ value: String) -> UInt16? {
        guard let integer = Int(value), (1...65_535).contains(integer) else { return nil }
        return UInt16(integer)
    }
}

public enum ScrcpyKeyboardMode: String, CaseIterable, Sendable {
    case sdk
    case uhid

    public var label: String {
        switch self {
        case .sdk: L10n.render("호환 입력")
        case .uhid: L10n.render("물리 키보드(UHID)")
        }
    }
}

public enum ScrcpyMouseMode: String, CaseIterable, Sendable {
    case sdk
    case uhid

    public var label: String {
        switch self {
        case .sdk: L10n.render("터치 포인터")
        case .uhid: L10n.render("물리 마우스(UHID)")
        }
    }
}

public enum ScrcpyVideoCodec: String, Codable, CaseIterable, Sendable {
    case h264
    case h265

    public var label: String {
        switch self {
        case .h264: L10n.render("호환성 우선 (H.264)")
        case .h265: L10n.render("데이터 절약 (H.265)")
        }
    }
}

public struct ScrcpyOptions: Equatable, Sendable {
    public static let defaultScrollSensitivity = 0.35
    public static let scrollSensitivityRange = 0.1...2.0
    public static let defaultTrackpadSensitivity = 0.65
    public static let trackpadSensitivityRange = 0.1...1.5

    public static func normalizedTrackpadSensitivity(_ value: Double) -> Double {
        guard value.isFinite else { return defaultTrackpadSensitivity }
        return min(max(value, trackpadSensitivityRange.lowerBound), trackpadSensitivityRange.upperBound)
    }

    public static func normalizedScrollSensitivity(_ value: Double) -> Double {
        guard value.isFinite else { return defaultScrollSensitivity }
        return min(max(value, scrollSensitivityRange.lowerBound), scrollSensitivityRange.upperBound)
    }

    public var maxSize: Int
    public var videoBitRateMbps: Int
    public var gatewayLocalBitRateMbps: Int? = nil
    public var gatewayBitRateCeilingMbps: Int {
        min(20, max(videoBitRateMbps, gatewayLocalBitRateMbps ?? videoBitRateMbps))
    }
    public var gatewayStartBitRateMbps: Int {
        videoBitRateMbps < Self.minimumLiveBitRateMbps ? videoBitRateMbps : gatewayBitRateCeilingMbps
    }
    public static let minimumLiveBitRateMbps = 2
    public var maxFPS: Int
    public var videoCodec: ScrcpyVideoCodec
    public var keepDeviceAwake: Bool
    public var turnDeviceScreenOff: Bool
    public var audioEnabled: Bool
    public var keyboardMode: ScrcpyKeyboardMode
    public var mouseMode: ScrcpyMouseMode
    public var scrollSensitivity: Double
    public var trackpadSensitivity: Double
    public var keyboardLanguageSync = true
    public var clipboardAutoSync: Bool
    public var legacyPaste: Bool
    public var windowDeviceName: String? = nil
    public var windowModel: String? = nil
    public var windowCovered = false
    public var viewOnlyProjection = false

    public init(
        maxSize: Int = 1_920,
        videoBitRateMbps: Int = 12,
        maxFPS: Int = 60,
        videoCodec: ScrcpyVideoCodec = .h264,
        keepDeviceAwake: Bool = true,
        turnDeviceScreenOff: Bool = false,
        audioEnabled: Bool = false,
        keyboardMode: ScrcpyKeyboardMode = .uhid,
        mouseMode: ScrcpyMouseMode = .sdk,
        scrollSensitivity: Double = ScrcpyOptions.defaultScrollSensitivity,
        trackpadSensitivity: Double = ScrcpyOptions.defaultTrackpadSensitivity,
        clipboardAutoSync: Bool = true,
        legacyPaste: Bool = false
    ) {
        self.maxSize = min(max(maxSize, 640), 4_096)
        self.videoBitRateMbps = min(max(videoBitRateMbps, 1), 100)
        self.maxFPS = min(max(maxFPS, 5), 120)
        self.videoCodec = videoCodec
        self.keepDeviceAwake = keepDeviceAwake
        self.turnDeviceScreenOff = turnDeviceScreenOff
        self.audioEnabled = audioEnabled
        self.keyboardMode = keyboardMode
        self.mouseMode = mouseMode
        self.scrollSensitivity = Self.normalizedScrollSensitivity(scrollSensitivity)
        self.trackpadSensitivity = Self.normalizedTrackpadSensitivity(trackpadSensitivity)
        self.clipboardAutoSync = clipboardAutoSync
        self.legacyPaste = legacyPaste
    }

    public func arguments(serial: String) -> [String] {
        var result = [
            "--serial", serial,
            "--max-size", String(maxSize),
            "--video-bit-rate", "\(videoBitRateMbps)M",
            "--max-fps", String(maxFPS),
            "--video-codec", videoCodec.rawValue,
            "--video-codec-options", "max-bframes=0",
            "--window-title",
            MirrorWindowTitle.make(name: windowDeviceName, model: windowModel, covering: windowCovered),
        ]
        if !viewOnlyProjection { result += ["--keyboard", keyboardMode.rawValue, "--mouse", mouseMode.rawValue] }
        if keepDeviceAwake && !turnDeviceScreenOff && !viewOnlyProjection { result.append("--keep-active") }
        if turnDeviceScreenOff && !viewOnlyProjection {
            result.append("--turn-screen-off")
            result.append("--screen-off-timeout=86400")
        }
        if viewOnlyProjection {
            result += ["--no-control", "--no-power-on"]
        }
        if !audioEnabled || viewOnlyProjection { result.append("--no-audio") }
        if !clipboardAutoSync { result.append("--no-clipboard-autosync") }
        if legacyPaste && !viewOnlyProjection { result.append("--legacy-paste") }
        return result
    }

    public static var mobileData: ScrcpyOptions {
        ScrcpyOptions(
            maxSize: 1_280,
            videoBitRateMbps: 1,
            maxFPS: 15,
            videoCodec: .h265,
            keepDeviceAwake: false,
            turnDeviceScreenOff: true,
            audioEnabled: false,
            keyboardMode: .uhid,
            mouseMode: .sdk,
            clipboardAutoSync: false,
            legacyPaste: false
        )
    }
}

extension ScrcpyOptions {
    public var safePhysicalScreen: ScrcpyOptions {
        var value = self
        value.turnDeviceScreenOff = false
        value.keepDeviceAwake = false
        return value
    }
}

public enum MirrorWindowTitle {
    public static func make(name: String?, model: String?, covering: Bool) -> String {
        func clean(_ value: String?) -> String? {
            guard let value else { return nil }
            let text = value.components(separatedBy: .controlCharacters).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !text.contains("127.0.0.1:"), !text.contains("localhost:"),
                !text.contains("[::1]:")
            else { return nil }
            return String(text.prefix(100))
        }
        let device = clean(name) ?? clean(model)?.replacingOccurrences(of: "_", with: " ") ?? L10n.render("폰")
        return device
    }
}
