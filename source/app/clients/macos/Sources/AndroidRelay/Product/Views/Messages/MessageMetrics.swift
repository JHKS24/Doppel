import CoreGraphics
import Foundation

extension RelayMetrics.Size {
    static let messageListMinimum: CGFloat = 220
    static let messageListIdeal: CGFloat = 300
    static let messageListMaximum: CGFloat = 360
    static let messageConversationMinimum: CGFloat = 216
    static let conversationName: CGFloat = 144
    static let messageSheetMinimum: CGFloat = 400
    static let messageSheetIdeal: CGFloat = 500
    static let messageSheetHeight: CGFloat = 420
    static let messageThumbnail: CGFloat = 240
    static let messagePreviewWidth: CGFloat = 760
    static let messagePreviewHeight: CGFloat = 560
    static let messagePlaceholderWidth: CGFloat = 180
    static let messagePlaceholderHeight: CGFloat = 90
    static let messageUnreadDot: CGFloat = 6
    static let messageInputMinimum: CGFloat = 80
}

enum MessagePolicy {
    static let bubbleWidthFraction: CGFloat = 0.78
    static let composerMaximumLines: CGFloat = 6
    static let composeReceiptLimit = 3
    static let codeFeedbackSeconds: Double = 2
    static let attachmentMaximumBytes = 5 * 1_024 * 1_024
    static let attachmentChunkBytes = 32 * 1_024
    static let smallestPhotoBytes = 64 * 1_024
    static let thumbnailPixels = 480
    static let thumbnailCacheBytes = 16 * 1_024 * 1_024
    static let thumbnailCacheCount = 48
    static let thumbnailConcurrentLoads = 2
    static let previewPixels = 1_520
    static let confirmedReceiptLimit = 128
    static let draftWriteDelay: Duration = .milliseconds(500)
    static let draftQuitWait: Duration = .seconds(2)
    static let receiptDeadlineSeconds: Double = 300
    static let receiptInitialSeconds: Double = 2
    static let receiptSentMinimumSeconds: Double = 10
    static let receiptMaximumSeconds: Double = 30
    static let providerEarlyToleranceMilliseconds: Int64 = 5_000
    static let providerLateToleranceMilliseconds: Int64 = 120_000

    static func bubbleWidth(available: CGFloat) -> CGFloat {
        max(0, available) * bubbleWidthFraction
    }
}
