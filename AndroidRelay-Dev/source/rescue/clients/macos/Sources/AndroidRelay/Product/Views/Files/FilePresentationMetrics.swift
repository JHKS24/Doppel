import CoreGraphics
import Foundation

extension RelayMetrics.Size {
    static let fileTileMinimum: CGFloat = 144
    static let fileTileMaximum: CGFloat = 210
    static let fileListMetadataMinimum: CGFloat = 620
    static let fileViewPicker: CGFloat = 76
    static let fileLocationPicker: CGFloat = 260
    static let filePeriodPicker: CGFloat = 180
    static let fileBar: CGFloat = 46
    static let fileEdge: CGFloat = 32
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
    let showsKind: Bool
    var name: CGFloat
    var modified: CGFloat
    var size: CGFloat
    var kind: CGFloat

    init(width: CGFloat, nameEnd: CGFloat = 0.46, dateEnd: CGFloat = 0.71, sizeShare: CGFloat = 0.13) {
        let inset = RelayMetrics.Size.fileEdge * 2
        showsKind = width - inset - RelayMetrics.Spacing.l * 3 >= RelayMetrics.Size.fileListMetadataMinimum
        available = max(0, width - inset - RelayMetrics.Spacing.l * (showsKind ? 3 : 2))
        let a = available
        let minDate = min(a * 0.32, 110)
        let minName = min(a * 0.4, 116)
        size = min(max(a * sizeShare, min(64, a * 0.21)), a - minName - minDate - (showsKind ? 72 : 0))
        name = min(max(minName, a * nameEnd), a - size - minDate - (showsKind ? 72 : 0))
        kind = showsKind ? max(72, a - size - max(a * dateEnd, name + minDate)) : 0
        modified = a - size - name - kind
    }

    mutating func resize(after column: FileBrowserSort, translation dx: CGFloat) {
        let minDate = min(available * 0.32, 110)
        switch column {
        case .name:
            let shift = max(min(available * 0.4, 116) - name, min(dx, modified - minDate))
            name += shift
            modified -= shift
        case .modified where showsKind:
            let shift = max(minDate - modified, min(dx, kind - 72))
            modified += shift
            kind -= shift
        case .modified, .kind:
            let shift = max(showsKind ? 72 - kind : minDate - modified, min(dx, size - min(64, available * 0.21)))
            if showsKind { kind += shift } else { modified += shift }
            size -= shift
        case .size: break
        }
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
