import Foundation
import SwiftUI

extension RelayMetrics.Size {
    static let clipboardCurrentThumbnail: CGFloat = 80
    static let clipboardPreview: CGFloat = 260
    static let clipboardPreviewMinWidth: CGFloat = 220
    static let clipboardEditorMinWidth: CGFloat = 360
    static let clipboardEditorIdealWidth: CGFloat = 620
    static let clipboardEditorMinHeight: CGFloat = 360
    static let clipboardEditorIdealHeight: CGFloat = 420
    static let clipboardTextMinHeight: CGFloat = 200
    static let clipboardLimitIdealWidth: CGFloat = 340
}

enum ClipboardTuning {
    static let pasteboardPollMilliseconds = 250
    static let receiveInterval: TimeInterval = 0.75
    static let fallbackImagePollInterval: TimeInterval = 1
    static let pendingCopyLifetime: TimeInterval = 120
    static let maximumRetryExponent = 5
    static let maximumRetryDelay: TimeInterval = 30
    static let copiedFeedbackSeconds: TimeInterval = 0.8
    static let noticeSeconds: TimeInterval = 3
    static let searchDebounceMilliseconds = 80
    static let searchCacheEntries = 8
    static let searchCacheItemBudget = 40_000
    static let currentPreviewCharacters = 800
    static let rowPreviewCharacters = 240
    static let currentPreviewLines = 4
    static let rowPreviewLines = 2
    static let retentionPresets = [10, 30, 50]
    static let defaultRetention = 50
    static let maximumImageBytes = 80 * 1_024 * 1_024
    static let maximumTransferImageBytes = 20 * 1_024 * 1_024
    static let maximumImagePixels = 40_000_000
    static let imageChunkBytes = 32_768
    static let imageChunkConcurrency = 4
    static let rememberedImageEvents = 128
}
