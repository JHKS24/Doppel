import Foundation

public enum MirrorToolbarItem: String, CaseIterable, Codable, Sendable {
    case back, forward, home, recents, rotate, rotationGuard, cover, more, drawer
    case wakeSleep, volumeDown, volumeUp, volumeMute, audio

    public var commands: [RelayControlCommand] {
        switch self {
        case .back: [.back]
        case .forward: [.forward]
        case .home: [.home]
        case .recents: [.recents]
        case .rotate: [.rotate]
        case .rotationGuard: [.rotationGuard]
        case .wakeSleep: [.screenWake, .screenSleep]
        case .volumeDown: [.volumeDown]
        case .volumeUp: [.volumeUp]
        case .volumeMute: [.volumeMute]
        case .audio: [.phoneAudioForwarding]
        case .cover, .more, .drawer: []
        }
    }

    public var isRequired: Bool { self == .more }

    static let legacyTags: [Int: MirrorToolbarItem] = [
        1: .back, 2: .home, 3: .recents, 4: .rotate, 5: .cover, 6: .more, 7: .drawer,
    ]
}

public enum MirrorToolbarSide: String, Codable, Sendable { case left, right }

extension MirrorToolbarItem {
    public var defaultSide: MirrorToolbarSide {
        switch self {
        case .back, .forward, .home, .recents: .left
        default: .right
        }
    }
}

public struct MirrorToolbarEntry: Equatable, Codable, Sendable {
    public var item: MirrorToolbarItem
    public var side: MirrorToolbarSide
    public var isVisible: Bool
    public init(item: MirrorToolbarItem, side: MirrorToolbarSide = .right, isVisible: Bool) {
        self.item = item
        self.side = side
        self.isVisible = isVisible
    }
}

public enum MirrorToolbarEditError: Error, Equatable, Sendable {
    case duplicate, required, notPresent
}

public struct MirrorToolbarLayout: Equatable, Sendable {
    public static let defaultVisible: [MirrorToolbarItem] = [.back, .home, .recents, .rotate, .cover, .more, .drawer]
    public static let standard = MirrorToolbarLayout(
        entries: MirrorToolbarItem.allCases.map {
            MirrorToolbarEntry(item: $0, side: $0.defaultSide, isVisible: defaultVisible.contains($0))
        })

    public private(set) var entries: [MirrorToolbarEntry]

    public init(entries raw: [MirrorToolbarEntry]) {
        var seen = Set<MirrorToolbarItem>()
        var result: [MirrorToolbarEntry] = []
        for entry in raw where seen.insert(entry.item).inserted { result.append(entry) }
        for item in MirrorToolbarItem.allCases where !seen.contains(item) {
            result.append(
                MirrorToolbarEntry(item: item, side: item.defaultSide, isVisible: Self.defaultVisible.contains(item)))
        }
        entries = result.map { entry in
            var entry = entry
            if entry.item.isRequired { entry.isVisible = true }
            return entry
        }
    }

    public func entries(on side: MirrorToolbarSide) -> [MirrorToolbarEntry] {
        entries.filter { $0.isVisible && $0.side == side }
    }
    public var hiddenItems: [MirrorToolbarItem] { entries.filter { !$0.isVisible }.map(\.item) }

    private func index(of item: MirrorToolbarItem) -> Int { entries.firstIndex { $0.item == item }! }

    public func adding(_ item: MirrorToolbarItem, side: MirrorToolbarSide) throws -> MirrorToolbarLayout {
        guard !entries[index(of: item)].isVisible else { throw MirrorToolbarEditError.duplicate }
        var copy = self
        copy.entries.remove(at: index(of: item))
        let entry = MirrorToolbarEntry(item: item, side: side, isVisible: true)
        let anchor = copy.entries.lastIndex { $0.isVisible && $0.side == side }.map { $0 + 1 } ?? copy.entries.count
        copy.entries.insert(entry, at: anchor)
        return copy
    }

    public func removing(_ item: MirrorToolbarItem) throws -> MirrorToolbarLayout {
        guard !item.isRequired else { throw MirrorToolbarEditError.required }
        guard entries[index(of: item)].isVisible else { throw MirrorToolbarEditError.notPresent }
        var copy = self
        copy.entries[index(of: item)].isVisible = false
        return copy
    }

    public func moving(_ item: MirrorToolbarItem, by step: Int) -> MirrorToolbarLayout {
        guard step == -1 || step == 1, entries[index(of: item)].isVisible else { return self }
        let side = entries[index(of: item)].side
        let peers = entries.indices.filter { entries[$0].isVisible && entries[$0].side == side }
        guard let position = peers.firstIndex(of: index(of: item)), peers.indices.contains(position + step) else {
            return self
        }
        return swapping(item, with: entries[peers[position + step]].item)
    }

    public func swapping(_ item: MirrorToolbarItem, with peer: MirrorToolbarItem) -> MirrorToolbarLayout {
        let i = index(of: item)
        let j = index(of: peer)
        guard entries[i].isVisible, entries[j].isVisible, entries[i].side == entries[j].side else { return self }
        var copy = self
        copy.entries.swapAt(i, j)
        return copy
    }

    public func placing(_ item: MirrorToolbarItem, on side: MirrorToolbarSide) -> MirrorToolbarLayout {
        guard entries[index(of: item)].isVisible, entries[index(of: item)].side != side else { return self }
        var copy = self
        var entry = copy.entries.remove(at: index(of: item))
        entry.side = side
        let anchor = copy.entries.lastIndex { $0.isVisible && $0.side == side }.map { $0 + 1 } ?? copy.entries.count
        copy.entries.insert(entry, at: anchor)
        return copy
    }

    public var wire: String {
        entries.map { "\($0.item.rawValue):\($0.side == .left ? "L" : "R"):\($0.isVisible ? 1 : 0)" }.joined(
            separator: ",")
    }

    public init?(wire: String) {
        var parsed: [MirrorToolbarEntry] = []
        for part in wire.split(separator: ",", omittingEmptySubsequences: true) {
            let fields = part.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count == 3, let item = MirrorToolbarItem(rawValue: String(fields[0])),
                fields[1] == "L" || fields[1] == "R", fields[2] == "0" || fields[2] == "1"
            else { continue }
            parsed.append(
                MirrorToolbarEntry(item: item, side: fields[1] == "L" ? .left : .right, isVisible: fields[2] == "1"))
        }
        guard !parsed.isEmpty else { return nil }
        self.init(entries: parsed)
    }

    public init?(legacyOrder: [Int]) {
        let items = legacyOrder.compactMap { MirrorToolbarItem.legacyTags[$0] }
        guard !items.isEmpty else { return nil }
        self.init(entries: items.map { MirrorToolbarEntry(item: $0, isVisible: true) })
    }
}

public struct MirrorToolbarStore {
    static let key = "androidRelay.mirror.toolbar.v1"
    static let legacyOrderKey = "RelayToolbarOrder"
    private let defaults: UserDefaults
    public init(defaults: UserDefaults) { self.defaults = defaults }

    public func load() -> MirrorToolbarLayout {
        if let text = defaults.string(forKey: Self.key), let layout = MirrorToolbarLayout(wire: text) { return layout }
        if let legacy = defaults.array(forKey: Self.legacyOrderKey) as? [Int],
            let layout = MirrorToolbarLayout(legacyOrder: legacy)
        {
            return layout
        }
        return .standard
    }
    public func save(_ layout: MirrorToolbarLayout) { defaults.set(layout.wire, forKey: Self.key) }
    public func reset() {
        defaults.removeObject(forKey: Self.key)
        defaults.removeObject(forKey: Self.legacyOrderKey)
    }
}
