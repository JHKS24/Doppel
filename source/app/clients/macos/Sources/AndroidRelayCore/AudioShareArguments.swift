import Foundation

public enum AudioCaptureMode: String, Codable, CaseIterable, Sendable {
    case compatible, systemOutput
    public var title: String { self == .compatible ? L10n.render("호환 캡처") : L10n.render("기기 전체 출력") }
}

public enum AudioShareArguments {
    public static func effectiveCaptureMode(_ requested: AudioCaptureMode, androidSDK: Int) -> AudioCaptureMode {
        androidSDK >= 33 ? requested : .systemOutput
    }

    public static func make(serial: String, androidSDK: Int, captureMode: AudioCaptureMode = .compatible) -> [String] {
        let source = effectiveCaptureMode(captureMode, androidSDK: androidSDK) == .compatible ? "playback" : "output"
        return [
            "--serial", serial, "--no-video", "--no-window", "--no-control", "--no-power-on",
            "--audio-source=\(source)", "--audio-bit-rate=128K", "--require-audio",
        ]
    }
}
