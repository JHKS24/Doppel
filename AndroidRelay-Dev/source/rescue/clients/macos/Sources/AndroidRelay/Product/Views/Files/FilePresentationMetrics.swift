import CoreGraphics
import Foundation

extension RelayMetrics.Size {
  static let fileTileMinimum: CGFloat = 144
  static let fileTileMaximum: CGFloat = 210
  static let fileListMetadataMinimum: CGFloat = 620
  static let fileViewPicker: CGFloat = 76
  static let fileLocationPicker: CGFloat = 260
  static let filePeriodPicker: CGFloat = 180
  static let fileBar: CGFloat = 40
  static let fileFooter: CGFloat = 36
  static let fileDropZone: CGFloat = 84
  static let filePopoverWidth: CGFloat = 380
  static let filePopoverHeight: CGFloat = 320
  static let filePreviewMinimumWidth: CGFloat = 480
  static let filePreviewWidth: CGFloat = 880
  static let filePreviewMinimumHeight: CGFloat = 360
  static let filePreviewHeight: CGFloat = 650
  static let fileCompactTimelineSlider: CGFloat = 18
  static let fileTimelineSlider: CGFloat = 22
  static let filePreviewSymbol: CGFloat = 58
}

struct FileListColumns {
  let available: CGFloat
  var showsKind: Bool { available >= RelayMetrics.Size.fileListMetadataMinimum }
  var modified: CGFloat { available * (showsKind ? 0.27 : 0.34) }
  var size: CGFloat { available * 0.14 }
  var kind: CGFloat { available * 0.18 }
  init(width: CGFloat) {
    available = max(0, width - RelayMetrics.Spacing.xxxl * 2 - RelayMetrics.Spacing.l * 3)
  }
}

extension RelayFormat {
  static func fileModified(_ milliseconds: Int64) -> String {
    let formatter: DateFormatter = cached("s6.fileModified") { locale in
      let formatter = DateFormatter()
      formatter.locale = locale
      formatter.setLocalizedDateFormatFromTemplate("MMMdjm")
      return formatter
    }
    return formatter.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
  }
}
