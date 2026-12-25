import AndroidRelayCore
import Foundation

struct MirrorQualityPreferences {
    static let bitratesMbps = [2, 4, 8, 12, 16, 20, 24]
    private let defaults: UserDefaults
    private let key = "androidRelay.mirror.localQuality.v1"
    init(defaults: UserDefaults) { self.defaults = defaults }
    func load() -> ScrcpyOptions {
        guard let value = defaults.dictionary(forKey: key) else { return ScrcpyOptions() }
        var options = ScrcpyOptions(
            maxSize: value["size"] as? Int ?? 1920,
            videoBitRateMbps: value["bitrate"] as? Int ?? 12,
            maxFPS: value["fps"] as? Int ?? 60,
            videoCodec: (value["codec"] as? String).flatMap(ScrcpyVideoCodec.init(rawValue:)) ?? .h264)
        options.keyboardLanguageSync = value["keyboardLanguageSync"] as? Bool ?? true
        options.viewOnlyProjection = value["viewOnlyProjection"] as? Bool ?? false
        return options
    }
    func save(_ value: ScrcpyOptions) {
        var saved = defaults.dictionary(forKey: key) ?? [:]
        saved["size"] = value.maxSize
        saved["bitrate"] = value.videoBitRateMbps
        saved["fps"] = value.maxFPS
        saved["codec"] = value.videoCodec.rawValue
        saved["keyboardLanguageSync"] = value.keyboardLanguageSync
        saved["viewOnlyProjection"] = value.viewOnlyProjection
        saved.removeValue(forKey: "independentVideo")
        defaults.set(saved, forKey: key)
    }
}
