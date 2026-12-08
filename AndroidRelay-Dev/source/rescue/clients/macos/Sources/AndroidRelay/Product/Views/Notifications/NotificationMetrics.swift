import Foundation
import SwiftUI

extension RelayMetrics.Size {
  static let notificationContentMax: CGFloat = 900
  static let notificationPictureMax: CGFloat = 420
}

enum NotificationInteraction {
  static let expansionDuration: TimeInterval = 0.2
  static let clickSuppression: TimeInterval = 0.5
  static let swipeMinimum = RelayMetrics.Spacing.l
  static let horizontalDominance: CGFloat = 1.5
  static let swipeFraction: CGFloat = 0.4
  static let minimumCommit: CGFloat = 80
  static let maximumCommit: CGFloat = 160
  static let previewLines = 4
}

enum NotificationCollectionLimits {
  static let feedbackDuration: Duration = .seconds(3)
  static let mediaStaleGrace: Duration = .seconds(15)
  static let iconBatchSize = 12
  static let iconBytes = 32_768
  static let detailBytes = 262_144
  static let detailCharacters = 20_000
  static let iconCount = 256
  static let iconPixels = 96
  static let detailPixels = 1_024
}
