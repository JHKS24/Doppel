import Foundation

public enum AudioCaptureMode: String, Codable, CaseIterable, Sendable {
    case compatible, systemOutput
    public var title: String { self == .compatible ? L10n.render("호환 캡처") : L10n.render("기기 전체 출력") }
}

public enum AudioShareArguments {
    public static func make(serial: String, androidSDK: Int, captureMode: AudioCaptureMode = .compatible) -> [String] {
        let source = captureMode == .compatible && androidSDK >= 33 ? "playback" : "output"
        return [
            "--serial", serial, "--no-video", "--no-window", "--no-control", "--no-power-on",
            "--audio-source=\(source)", "--audio-bit-rate=128K", "--require-audio",
        ]
    }
}
