import Foundation

public enum MirrorChromeStyle: String, CaseIterable, Codable, Sendable {
    case toolbar
    case edge
    case deviceFrame
    case v4
}

public enum MirrorToolbarPlacement: String, CaseIterable, Codable, Sendable {
    case top, bottom, left, right, float

    public var isVertical: Bool { self == .left || self == .right }

    public init(_ edge: MirrorEdgeBarEdge) {
        self =
            switch edge {
            case .top: .top
            case .bottom: .bottom
            case .left: .left
            case .right: .right
            }
    }
}

public enum MirrorDrawerSide: String, CaseIterable, Codable, Sendable { case auto, left, right }

public enum MirrorEdgeBarEdge: String, CaseIterable, Codable, Sendable { case top, bottom, left, right }

public struct MirrorEdgeBarSettings: Equatable, Sendable {
    public static let delayRange: ClosedRange<Double> = 0...1
    public var autoHide: Bool
    public var delay: Double
    public var edge: MirrorEdgeBarEdge

    public init(autoHide: Bool = true, delay: Double = 0.2, edge: MirrorEdgeBarEdge = .bottom) {
        self.autoHide = autoHide
        self.delay = delay.isFinite ? min(max(delay, Self.delayRange.lowerBound), Self.delayRange.upperBound) : 0.2
        self.edge = edge
    }

    public var wire: String { "\(autoHide ? 1 : 0),\(delay),\(edge.rawValue)" }

    public init(wire: String?) {
        let fields = (wire ?? "").split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        let standard = MirrorEdgeBarSettings()
        self.init(
            autoHide: fields.count > 0
                ? (fields[0] == "0" ? false : (fields[0] == "1" ? true : standard.autoHide)) : standard.autoHide,
            delay: fields.count > 1 ? (Double(fields[1]) ?? standard.delay) : standard.delay,
            edge: fields.count > 2 ? (MirrorEdgeBarEdge(rawValue: fields[2]) ?? standard.edge) : standard.edge)
    }
}

public enum MirrorDeviceNavigation: String, CaseIterable, Codable, Sendable { case threeButton, gesture }
public enum MirrorCameraHole: String, CaseIterable, Codable, Sendable { case auto, top, left, none }
public enum MirrorBezelColor: String, CaseIterable, Codable, Sendable { case auto, black, silver }

public struct MirrorDeviceFrameSettings: Equatable, Sendable {
    public var navigation: MirrorDeviceNavigation
    public var sideButtons: Bool
    public var camera: MirrorCameraHole
    public var bezel: MirrorBezelColor

    public init(
        navigation: MirrorDeviceNavigation = .threeButton, sideButtons: Bool = true,
        camera: MirrorCameraHole = .auto, bezel: MirrorBezelColor = .auto
    ) {
        self.navigation = navigation
        self.sideButtons = sideButtons
        self.camera = camera
        self.bezel = bezel
    }

    public var wire: String { "\(navigation.rawValue),\(sideButtons ? 1 : 0),\(camera.rawValue),\(bezel.rawValue)" }

    public init(wire: String?) {
        let fields = (wire ?? "").split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        let standard = MirrorDeviceFrameSettings()
        self.init(
            navigation: fields.count > 0
                ? (MirrorDeviceNavigation(rawValue: fields[0]) ?? standard.navigation) : standard.navigation,
            sideButtons: fields.count > 1
                ? (fields[1] == "0" ? false : (fields[1] == "1" ? true : standard.sideButtons)) : standard.sideButtons,
            camera: fields.count > 2 ? (MirrorCameraHole(rawValue: fields[2]) ?? standard.camera) : standard.camera,
            bezel: fields.count > 3 ? (MirrorBezelColor(rawValue: fields[3]) ?? standard.bezel) : standard.bezel)
    }
}

public struct MirrorFloatOrigin: Equatable, Sendable {
    public static let standard = MirrorFloatOrigin(x: 0.5, y: 0.92)
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x.isFinite ? min(max(x, 0), 1) : Self.standard.x
        self.y = y.isFinite ? min(max(y, 0), 1) : Self.standard.y
    }

    public var wire: String { "\(x),\(y)" }

    public init?(wire: String?) {
        let parts = (wire ?? "").split(separator: ",").compactMap { Double($0) }
        guard parts.count == 2 else { return nil }
        self.init(x: parts[0], y: parts[1])
    }
}

public struct MirrorV4Look: Equatable, Sendable {
    public enum Width: String, CaseIterable, Sendable { case narrow, normal, wide }
    public enum Mode: String, CaseIterable, Sendable {
        case icon, text, both
        var letter: Character { self == .icon ? "i" : self == .text ? "t" : "b" }
        init?(letter: Character) {
            switch letter {
            case "i": self = .icon
            case "t": self = .text
            case "b": self = .both
            default: return nil
            }
        }
    }
    public enum Bar: String, CaseIterable, Sendable {
        case title, tools, nav
        public var items: [String] {
            switch self {
            case .title: ["name", "link", "fps"]
            case .tools: ["cover", "rotate", "shot", "drawer", "more"]
            case .nav: ["back", "home", "recents"]
            }
        }
    }
    public struct Entry: Equatable, Sendable {
        public var item: String
        public var shown: Bool
        public var mode: Mode
        public init(item: String, shown: Bool, mode: Mode) {
            self.item = item
            self.shown = shown
            self.mode = mode
        }
    }

    public var top: Width = .normal
    public var bottom: Width = .normal
    public var hint = true
    public var title: [Entry] = Self.standard(.title)
    public var tools: [Entry] = Self.standard(.tools)
    public var nav: [Entry] = Self.standard(.nav)

    public init() {}

    public static func standardEntry(_ bar: Bar, _ item: String) -> Entry {
        guard bar == .title else { return Entry(item: item, shown: true, mode: .icon) }
        return Entry(item: item, shown: item != "fps", mode: item == "link" ? .icon : .text)
    }
    static func standard(_ bar: Bar) -> [Entry] { bar.items.map { standardEntry(bar, $0) } }

    public static func isRequired(_ bar: Bar, _ item: String) -> Bool { bar == .tools && item == "more" }

    public func entries(_ bar: Bar) -> [Entry] {
        switch bar {
        case .title: title
        case .tools: tools
        case .nav: nav
        }
    }
    public mutating func setEntries(_ bar: Bar, _ value: [Entry]) {
        switch bar {
        case .title: title = value
        case .tools: tools = value
        case .nav: nav = value
        }
    }
    public func entry(_ bar: Bar, _ item: String) -> Entry? { entries(bar).first { $0.item == item } }

    @discardableResult public mutating func setShown(_ bar: Bar, _ item: String, _ shown: Bool) -> Bool {
        var list = entries(bar)
        guard let at = list.firstIndex(where: { $0.item == item }), list[at].shown != shown,
            shown || !Self.isRequired(bar, item)
        else { return false }
        list[at].shown = shown
        setEntries(bar, list)
        return true
    }
    @discardableResult public mutating func setMode(_ bar: Bar, _ item: String, _ mode: Mode) -> Bool {
        var list = entries(bar)
        guard let at = list.firstIndex(where: { $0.item == item }), list[at].mode != mode else { return false }
        list[at].mode = mode
        setEntries(bar, list)
        return true
    }
    @discardableResult public mutating func move(_ bar: Bar, _ item: String, by step: Int) -> Bool {
        var list = entries(bar)
        guard let at = list.firstIndex(where: { $0.item == item }), step == 1 || step == -1,
            list.indices.contains(at + step)
        else { return false }
        list.swapAt(at, at + step)
        setEntries(bar, list)
        return true
    }

    public var wire: String {
        func bar(_ bar: Bar) -> String {
            bar.rawValue + ":"
                + entries(bar).map { "\($0.item).\($0.shown ? 1 : 0).\($0.mode.letter)" }.joined(separator: "+")
        }
        return "top:\(top.rawValue)|bottom:\(bottom.rawValue)|hint:\(hint ? 1 : 0)|"
            + Bar.allCases.map(bar).joined(separator: "|")
    }

    public init(wire: String?) {
        self.init()
        for field in (wire ?? "").split(separator: "|") {
            guard let colon = field.firstIndex(of: ":") else { continue }
            let key = String(field[..<colon])
            let value = String(field[field.index(after: colon)...])
            switch key {
            case "top": if let width = Width(rawValue: value) { top = width }
            case "bottom": if let width = Width(rawValue: value) { bottom = width }
            case "hint": if value == "0" || value == "1" { hint = value == "1" }
            default:
                guard let bar = Bar(rawValue: key) else { continue }
                var list: [Entry] = []
                for part in value.split(separator: "+") {
                    let pieces = part.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
                    guard pieces.count == 3, bar.items.contains(pieces[0]),
                        !list.contains(where: { $0.item == pieces[0] }),
                        pieces[1] == "0" || pieces[1] == "1", pieces[2].count == 1,
                        let mode = Mode(letter: pieces[2].first!)
                    else { continue }
                    list.append(
                        Entry(item: pieces[0], shown: pieces[1] == "1" || Self.isRequired(bar, pieces[0]), mode: mode))
                }
                for item in bar.items where !list.contains(where: { $0.item == item }) {
                    list.append(Self.standardEntry(bar, item))
                }
                setEntries(bar, list)
            }
        }
    }

    public static func labelKey(_ bar: Bar, _ item: String) -> String { bar.rawValue + "." + item }
}

public struct MirrorChromeSettings: Equatable, Sendable {
    public var style: MirrorChromeStyle = .toolbar
    public var placement: MirrorToolbarPlacement = .top
    public var landscapePlacement: MirrorToolbarPlacement?
    public var floatOrigin: MirrorFloatOrigin = .standard
    public var edgeBar = MirrorEdgeBarSettings()
    public var deviceFrame = MirrorDeviceFrameSettings()
    public var drawerSide: MirrorDrawerSide = .auto
    public var v4 = MirrorV4Look()
    public var v4Labels: [String: String] = [:]

    public init() {}

    public func placement(isLandscape: Bool) -> MirrorToolbarPlacement {
        isLandscape ? (landscapePlacement ?? placement) : placement
    }
}

extension MirrorChromeSettings {
    public var wire: String {
        "style=\(style.rawValue);placement=\(placement.rawValue);landscape=\(landscapePlacement?.rawValue ?? "-");"
            + "float=\(floatOrigin.wire);edge=\(edgeBar.wire);frame=\(deviceFrame.wire);drawer=\(drawerSide.rawValue)"
            + (style == .v4 ? ";v4=\(v4.wire)" : "")
    }
}

public struct MirrorChromeStore {
    public static let suiteName = suiteName(for: .current)
    public static func suiteName(for identity: RelayIdentity) -> String { identity.scoped("local.androidrelay.screen") }
    public static func changedName(for identity: RelayIdentity) -> String {
        identity.scoped("local.androidrelay.mirrorChromeChanged")
    }
    static let styleKey = "RelayMirrorChromeStyle"
    static let placementKey = "RelayToolbarPlacement"
    static let legacyBottomKey = "RelayToolbarAtBottom"
    static let landscapeKey = "RelayToolbarPlacementLandscape"
    static let floatOriginKey = "RelayToolbarFloatOrigin"
    static let edgeBarKey = "RelayEdgeBar"
    static let deviceFrameKey = "RelayDeviceFrame"
    static let drawerSideKey = "RelayDrawerSide"
    public static let v4LookKey = "RelayV4Look"
    public static let v4LabelsKey = "RelayV4Labels"
    public static let appAppearanceKey = "RelayAppAppearance"

    public var appAppearance: String { defaults.string(forKey: Self.appAppearanceKey) ?? "system" }

    @discardableResult public func setAppAppearance(_ name: String) -> Bool {
        let value = ["light", "dark"].contains(name) ? name : "system"
        guard appAppearance != value || defaults.string(forKey: Self.appAppearanceKey) == nil else { return false }
        defaults.set(value, forKey: Self.appAppearanceKey)
        return true
    }

    static let v4LinkIconKey = "RelayV4LinkIconDefault"
    public static let changedNotification = Notification.Name(changedName(for: .current))
    public static func engineEnvironment(for identity: RelayIdentity) -> [String: String] {
        [
            "ANDROID_RELAY_CHROME_SUITE": suiteName(for: identity),
            "ANDROID_RELAY_CHROME_CHANGED": changedName(for: identity),
        ]
    }

    private let defaults: UserDefaults
    public init(defaults: UserDefaults) { self.defaults = defaults }
    public static func shared() -> MirrorChromeStore {
        MirrorChromeStore(defaults: UserDefaults(suiteName: suiteName) ?? .standard)
    }

    public func load() -> MirrorChromeSettings {
        migrateLinkIconDefault()
        var settings = MirrorChromeSettings()
        settings.style = defaults.string(forKey: Self.styleKey).flatMap(MirrorChromeStyle.init(rawValue:)) ?? .v4
        settings.placement = placement
        settings.landscapePlacement = defaults.string(forKey: Self.landscapeKey).flatMap(
            MirrorToolbarPlacement.init(rawValue:))
        settings.floatOrigin = MirrorFloatOrigin(wire: defaults.string(forKey: Self.floatOriginKey)) ?? .standard
        settings.edgeBar = MirrorEdgeBarSettings(wire: defaults.string(forKey: Self.edgeBarKey))
        settings.deviceFrame = MirrorDeviceFrameSettings(wire: defaults.string(forKey: Self.deviceFrameKey))
        settings.drawerSide =
            defaults.string(forKey: Self.drawerSideKey).flatMap(MirrorDrawerSide.init(rawValue:)) ?? .auto
        settings.v4 = MirrorV4Look(wire: defaults.string(forKey: Self.v4LookKey))
        settings.v4Labels = (defaults.dictionary(forKey: Self.v4LabelsKey) as? [String: String] ?? [:]).filter {
            !$0.value.isEmpty
        }
        return settings
    }

    func migrateLinkIconDefault() {
        guard !defaults.bool(forKey: Self.v4LinkIconKey) else { return }
        defaults.set(true, forKey: Self.v4LinkIconKey)
        guard let wire = defaults.string(forKey: Self.v4LookKey) else { return }
        var look = MirrorV4Look(wire: wire)
        guard look.entry(.title, "link")?.mode == .both else { return }
        look.setMode(.title, "link", .icon)
        defaults.set(look.wire, forKey: Self.v4LookKey)
    }

    public var placement: MirrorToolbarPlacement {
        if let saved = defaults.string(forKey: Self.placementKey).flatMap(MirrorToolbarPlacement.init(rawValue:)) {
            return saved
        }
        return defaults.bool(forKey: Self.legacyBottomKey) ? .bottom : .top
    }

    public func setPlacement(_ value: MirrorToolbarPlacement) {
        defaults.set(value.rawValue, forKey: Self.placementKey)
        defaults.removeObject(forKey: Self.legacyBottomKey)
    }

    public func save(_ settings: MirrorChromeSettings) {
        defaults.set(settings.style.rawValue, forKey: Self.styleKey)
        setPlacement(settings.placement)
        if let landscape = settings.landscapePlacement {
            defaults.set(landscape.rawValue, forKey: Self.landscapeKey)
        } else {
            defaults.removeObject(forKey: Self.landscapeKey)
        }
        defaults.set(settings.floatOrigin.wire, forKey: Self.floatOriginKey)
        defaults.set(settings.edgeBar.wire, forKey: Self.edgeBarKey)
        defaults.set(settings.deviceFrame.wire, forKey: Self.deviceFrameKey)
        defaults.set(settings.drawerSide.rawValue, forKey: Self.drawerSideKey)
        defaults.set(settings.v4.wire, forKey: Self.v4LookKey)
        defaults.set(settings.v4Labels, forKey: Self.v4LabelsKey)
    }

    public func resetPlacement() {
        for key in [Self.placementKey, Self.legacyBottomKey, Self.landscapeKey, Self.floatOriginKey] {
            defaults.removeObject(forKey: key)
        }
    }

    public func reset() {
        defaults.set(MirrorChromeStyle.v4.rawValue, forKey: Self.styleKey)
        for key in [
            Self.placementKey, Self.legacyBottomKey, Self.landscapeKey, Self.floatOriginKey,
            Self.edgeBarKey, Self.deviceFrameKey, Self.drawerSideKey,
        ] { defaults.removeObject(forKey: key) }
        let saved = MirrorV4Look(wire: defaults.string(forKey: Self.v4LookKey))
        var look = MirrorV4Look()
        look.tools = saved.tools
        look.nav = saved.nav
        defaults.set(look.wire, forKey: Self.v4LookKey)
    }
}
