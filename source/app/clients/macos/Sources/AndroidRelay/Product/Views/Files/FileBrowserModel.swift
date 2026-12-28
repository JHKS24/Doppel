import AndroidRelayCore
import AppKit
import Foundation

struct FileClickInput: Equatable {
    var shift = false
    var command = false
    var count = 1

    @MainActor static func current() -> Self { from(NSApp?.currentEvent) }

    static func from(_ event: NSEvent?) -> Self {
        let flags = event?.modifierFlags ?? NSEvent.modifierFlags
        let mouse = event.map { [NSEvent.EventType.leftMouseDown, .leftMouseUp].contains($0.type) } ?? false
        return Self(
            shift: flags.contains(.shift), command: flags.contains(.command),
            count: mouse ? max(event?.clickCount ?? 1, 1) : 1)
    }
}

enum FileClickSide { case row, list }

struct FileClickOwner: Equatable {
    private var number: Int?
    private var side: FileClickSide?

    @MainActor mutating func takes(_ side: FileClickSide) -> Bool {
        takes(side, click: Self.click(NSApp?.currentEvent))
    }

    mutating func takes(_ side: FileClickSide, click: Int?) -> Bool {
        guard let click else { return true }
        if number == click, self.side != side { return false }
        number = click
        self.side = side
        return true
    }

    static func click(_ event: NSEvent?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int? {
        guard let event, [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type),
            now - event.timestamp < 1
        else { return nil }
        return event.eventNumber
    }
}

enum FileSelectionDirection { case up, down, left, right }

enum FileBrowserGridLayout {
    static let minimumTileWidth = Double(RelayMetrics.Size.fileTileMinimum)
    static let maximumTileWidth = Double(RelayMetrics.Size.fileTileMaximum)
    static let spacing = Double(RelayMetrics.Spacing.l)
    static let horizontalPadding = Double(RelayMetrics.Spacing.xl)

    static func columnCount(viewportWidth: Double) -> Int {
        guard viewportWidth.isFinite else { return 1 }
        let count = floor((max(0, viewportWidth - 2 * horizontalPadding) + spacing) / (minimumTileWidth + spacing))
        guard count < Double(Int.max) else { return 1 }
        return max(1, Int(count))
    }
}

struct FileSelectionState<ID: Hashable>: Equatable {
    private(set) var selected = Set<ID>()
    private(set) var anchor: ID?
    private(set) var focused: ID?
    private var reconciledOrder: FileSelectionOrder<ID>?

    static func == (left: Self, right: Self) -> Bool {
        left.selected == right.selected && left.anchor == right.anchor && left.focused == right.focused
    }

    @discardableResult
    mutating func move(
        _ direction: FileSelectionDirection, ordered: [ID], columns: Int = 1,
        extending: Bool = false
    ) -> ID? {
        move(direction, order: FileSelectionOrder(ordered), columns: columns, extending: extending)
    }

    @discardableResult
    mutating func move(
        _ direction: FileSelectionDirection, order: FileSelectionOrder<ID>, columns: Int = 1,
        extending: Bool = false
    ) -> ID? {
        reconcile(order)
        let ordered = order.ids
        guard !ordered.isEmpty else { return nil }
        guard let focused, let index = order.positions[focused] else {
            click(ordered[0], order: order)
            return self.focused
        }
        let columns = max(1, columns)
        let last = ordered.count - 1
        let target: Int
        switch direction {
        case .left: target = max(0, index - 1)
        case .right: target = min(last, index + 1)
        case .up: target = index / columns > 0 ? index - columns : index
        case .down: target = index / columns < last / columns ? min(last, index + columns) : index
        }
        click(ordered[target], order: order, shift: extending)
        return self.focused
    }

    mutating func updateFromList(_ ids: Set<ID>, ordered: [ID], extending: Bool = false, command: Bool = false) {
        updateFromList(ids, order: FileSelectionOrder(ordered), extending: extending, command: command)
    }

    mutating func updateFromList(
        _ ids: Set<ID>, order: FileSelectionOrder<ID>, extending: Bool = false, command: Bool = false
    ) {
        reconcile(order)
        let ordered = order.ids
        let valid = Set(ids.filter { order.positions[$0] != nil })
        guard valid != selected else { return }
        if extending && anchor == nil { anchor = focused }
        let added = valid.subtracting(selected)
        let removed = selected.subtracting(valid)
        if extending, let anchor, let start = order.positions[anchor] {
            let endpoints = added.isEmpty ? valid : added
            let end = endpoints.lazy.compactMap { order.positions[$0] }.max {
                let left = abs($0 - start)
                let right = abs($1 - start)
                return left == right ? $0 > $1 : left < right
            }
            focused = end.map { ordered[$0] }
        } else {
            let changed = !added.isEmpty ? added : (command && !removed.isEmpty ? removed : valid)
            focused = changed.lazy.compactMap { order.positions[$0] }.min().map { ordered[$0] }
            anchor = focused
        }
        selected = valid
    }

    mutating func click(_ id: ID, ordered: [ID], shift: Bool = false, command: Bool = false) {
        click(id, order: FileSelectionOrder(ordered), shift: shift, command: command)
    }

    mutating func click(_ id: ID, order: FileSelectionOrder<ID>, shift: Bool = false, command: Bool = false) {
        reconcile(order)
        guard let end = order.positions[id] else { return }
        if shift && anchor == nil { anchor = focused }
        let ordered = order.ids
        if shift, let anchor, let start = order.positions[anchor] {
            let range = Set(ordered[min(start, end)...max(start, end)])
            selected = command ? selected.union(range) : range
        } else if command {
            if !selected.insert(id).inserted { selected.remove(id) }
            anchor = id
        } else {
            selected = [id]
            anchor = id
        }
        focused = id
    }

    mutating func selectAll(_ ordered: [ID]) {
        reconciledOrder = nil
        selected = Set(ordered)
        anchor = ordered.first
        focused = ordered.first
    }

    mutating func reconcile(_ ordered: [ID]) {
        reconcile(FileSelectionOrder(ordered))
    }

    mutating func reconcile(_ order: FileSelectionOrder<ID>) {
        guard reconciledOrder !== order else { return }
        selected = Set(selected.filter { order.positions[$0] != nil })
        if let anchor, order.positions[anchor] == nil { self.anchor = nil }
        if let focused, order.positions[focused] == nil { self.focused = order.ids.first { selected.contains($0) } }
        reconciledOrder = order
    }

    mutating func clear() {
        selected = []
        anchor = nil
        focused = nil
    }
}

enum FileOpenDecision: Equatable {
    case enterFolder(String), preview, savedCopy

    static func decide(isDirectory: Bool, mime: String, folder: String?, plays: Bool) -> Self {
        if isDirectory { return .enterFolder(folder ?? "") }
        let mime = mime.baseMIMEType
        let media = mime.hasPrefix("video/") || mime.hasPrefix("audio/")
        return mime.hasPrefix("image/") || plays && media ? .preview : .savedCopy
    }
}

struct FileBrowserHistory: Equatable {
    private(set) var folders = [""]
    private(set) var index = 0
    var current: String { folders[index] }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index + 1 < folders.count }

    @discardableResult mutating func visit(_ folder: String, connected: Bool = true) -> Bool {
        guard connected else { return false }
        if folder != current {
            folders = Array(folders.prefix(index + 1)) + [folder]
            index += 1
        }
        return true
    }
    mutating func back() -> String {
        if canGoBack { index -= 1 }
        return current
    }
    mutating func forward() -> String {
        if canGoForward { index += 1 }
        return current
    }

    static func breadcrumbs(_ folder: String) -> [(name: String, path: String)] {
        let components = folder.split(separator: "/").map(String.init)
        return components.indices.map { (components[$0], components[...$0].joined(separator: "/")) }
    }
}

enum FileBrowserSort: String, CaseIterable {
    case name, modified, size, kind
    var title: String {
        switch self {
        case .name: L10n.render("이름")
        case .modified: L10n.render("수정한 날짜")
        case .size: L10n.render("크기")
        case .kind: L10n.render("종류")
        }
    }
    var remoteSort: ProductRecentSort { self == .modified ? .modified : .name }

    var photoSort: ProductRecentSort? {
        switch self {
        case .name: .name
        case .modified: .modified
        case .size, .kind: nil
        }
    }

    static func photoColumn(for sort: ProductRecentSort) -> Self? {
        switch sort {
        case .name: .name
        case .modified: .modified
        case .created: nil
        }
    }

    static func orderedPhotos(_ items: [ProductRecentItem], by sort: ProductRecentSort, descending: Bool)
        -> [ProductRecentItem]
    {
        if let column = photoColumn(for: sort) { return column.ordered(items, descending: descending) }
        return items.sorted { a, b in
            if a.createdAtMilliseconds == b.createdAtMilliseconds { return a.id < b.id }
            guard let left = a.createdAtMilliseconds, let right = b.createdAtMilliseconds else {
                return a.createdAtMilliseconds != nil
            }
            return descending ? left > right : left < right
        }
    }

    func ordered(_ items: [ProductRecentItem], descending: Bool, phoneVersion: Int64? = nil) -> [ProductRecentItem] {
        if (phoneVersion ?? 0) >= 293, self == .name || self == .modified { return items }
        return items.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            let comparison: ComparisonResult
            switch self {
            case .name: comparison = a.name.localizedStandardCompare(b.name)
            case .modified:
                comparison =
                    a.modifiedAtMilliseconds == b.modifiedAtMilliseconds
                    ? .orderedSame
                    : a.modifiedAtMilliseconds < b.modifiedAtMilliseconds ? .orderedAscending : .orderedDescending
            case .size:
                comparison = a.size == b.size ? .orderedSame : a.size < b.size ? .orderedAscending : .orderedDescending
            case .kind: comparison = a.mime.localizedStandardCompare(b.mime)
            }
            if comparison == .orderedSame { return a.id < b.id }
            return comparison == (descending ? .orderedDescending : .orderedAscending)
        }
    }
}

enum FilePreviewNavigation {
    static func adjacent<ID: Equatable>(to id: ID, offset: Int, in ordered: [ID]) -> ID? {
        guard let index = ordered.firstIndex(of: id), ordered.indices.contains(index + offset) else { return nil }
        return ordered[index + offset]
    }

    static func duration(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return nil }
        let whole = Int(seconds)
        return whole >= 3_600
            ? String(format: "%d:%02d:%02d", whole / 3_600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
