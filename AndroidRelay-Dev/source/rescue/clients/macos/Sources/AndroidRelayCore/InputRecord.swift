import Foundation

public enum InputRecordPhase: String, Codable, Sendable {
    case down, move, up, cancel, scroll, key, keyDown, keyUp, text
}

public enum InputRecordKeyboard {
    public enum SystemKey: String, CaseIterable, Sendable {
        case volumeUp, volumeDown, volumeMute, sleep, wakeSleep, rotate
    }
    public static let languageSwitch = 0x0c029d
    public static let metaMask = 0xff
    public static let maximumTextChunkCharacters = 16
    public static let keyCodes = Set(Array(0x04...0x67) + Array(0xe0...0xe7) + [languageSwitch])
    public static func validText(_ text: String) -> Bool {
        !text.isEmpty && !text.utf8.contains(0)
    }
    public static func validTextChunk(_ text: String) -> Bool {
        validText(text) && text.unicodeScalars.count <= 256 && text.utf8.count <= 1024
    }
}
