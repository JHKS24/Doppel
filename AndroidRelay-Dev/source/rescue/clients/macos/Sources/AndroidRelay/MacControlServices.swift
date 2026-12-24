import AndroidRelayCore
import Foundation

struct MacControlServices: Sendable {
    let trackpad: MacTrackpadExecutor
    let media: MacPlaybackController
    let notifications: MacNotificationServices

    init(
        inputArbiter: MacPhysicalInputArbiter = MacPhysicalInputArbiter(),
        trackpad: MacTrackpadExecutor? = nil,
        media: MacPlaybackController = MacPlaybackController(),
        notifications: MacNotificationServices = MacNotificationServices()
    ) {
        self.trackpad = trackpad ?? MacTrackpadExecutor(arbiter: inputArbiter)
        self.media = media
        self.notifications = notifications
    }
}
