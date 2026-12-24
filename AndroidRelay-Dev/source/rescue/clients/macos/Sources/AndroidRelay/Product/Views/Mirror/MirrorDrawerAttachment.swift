import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

@MainActor protocol MirrorDrawerSurface: AnyObject {
    var frame: NSRect { get }
    func place(_ frame: NSRect)
    func orderAbove(_ number: Int, level: Int)
    func hideAttachment()
}

@MainActor final class MirrorDrawerPanel: NSPanel, MirrorDrawerSurface {
    static let attachmentStyle: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
    var toggleDrawer: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func performClose(_ sender: Any?) {}
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.charactersIgnoringModifiers == "5", modifiers == [.command, .option] {
            if !event.isARepeat { toggleDrawer?() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    func place(_ frame: NSRect) { setFrame(frame, display: true, animate: false) }
    func orderAbove(_ number: Int, level: Int) {
        self.level = NSWindow.Level(rawValue: level)
        order(.above, relativeTo: number)
    }
    func hideAttachment() { orderOut(nil) }
}

@MainActor final class MirrorDrawerVisibility: ObservableObject {
    @Published var isVisible = false
}

@MainActor final class MirrorDrawerController {
    private var surface: (any MirrorDrawerSurface)?
    private var mirror: MirrorWindowFrame?
    private var owner: UUID?
    private var requested = false
    private var mirrorHidden = false
    let visibility = MirrorDrawerVisibility()
    private let screens: () -> [CGRect]
    private var screenChanges: AnyCancellable?
    private let readChrome: () -> MirrorChromeSettings
    private var chrome: MirrorChromeSettings
    private var chromeChanges: AnyCancellable?

    init(
        surface: (any MirrorDrawerSurface)? = nil,
        screens: @escaping () -> [CGRect] = { NSScreen.screens.map(\.visibleFrame) },
        chrome: @escaping () -> MirrorChromeSettings = { MirrorChromeStore.shared().load() },
        chromeCenter: NotificationCenter = DistributedNotificationCenter.default()
    ) {
        self.surface = surface
        self.screens = screens
        readChrome = chrome
        self.chrome = chrome()
        screenChanges = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in Task { @MainActor in self?.reconcile() } }
        chromeChanges = chromeCenter.publisher(for: MirrorChromeStore.changedNotification)
            .sink { [weak self] _ in Task { @MainActor in self?.chromeChanged() } }
    }

    func chromeChanged() {
        let latest = readChrome()
        guard latest != chrome else { return }
        chrome = latest
        reconcile()
    }

    func toggle(root: ProductRoot? = nil) {
        guard !mirrorHidden, mirror?.visible != false else { return }
        if surface == nil {
            guard let root else { return }
            let panel = MirrorDrawerPanel(
                contentRect: .zero, styleMask: MirrorDrawerPanel.attachmentStyle,
                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isFloatingPanel = false
            panel.hidesOnDeactivate = false
            panel.isMovable = false
            panel.hasShadow = false
            panel.animationBehavior = .none
            panel.collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle, .fullScreenNone]
            panel.toggleDrawer = { [weak self] in self?.toggle() }
            let host = NSHostingView(
                rootView: MirrorDrawerRoot(root: root, preferences: root.preferences, visibility: visibility))
            host.sizingOptions = []
            panel.contentView = host
            surface = panel
        }
        (surface as? NSWindow)?.title = L10n.render("곁 서랍")
        requested.toggle()
        reconcile()
    }

    func follow(_ frame: MirrorWindowFrame, owner: UUID? = nil) {
        guard frame.isValid else { return }
        let changedAnchor = mirror?.windowNumber != frame.windowNumber || mirror?.level != frame.level
        mirror = frame
        self.owner = owner
        if let visible = frame.visible { mirrorHidden = !visible }
        reconcile(order: changedAnchor)
    }
    func hide() {
        mirrorHidden = true
        reconcile()
    }
    func restore() {
        guard mirror?.visible != false else { return }
        mirrorHidden = false
        reconcile(order: true)
    }
    func raise() { reconcile(order: true) }
    func isOwned(by owner: UUID) -> Bool { self.owner == owner }
    func engineTerminated(owner: UUID) {
        guard self.owner == owner else { return }
        mirrorHidden = true
        reconcile()
        mirror = nil
        self.owner = nil
    }
    func close() {
        requested = false
        reconcile()
        mirror = nil
        owner = nil
        mirrorHidden = false
    }

    private func reconcile(order: Bool = false) {
        guard requested, !mirrorHidden, let mirror, mirror.visible != false,
            let number = mirror.windowNumber, let surface
        else {
            visibility.isVisible = false
            surface?.hideAttachment()
            return
        }
        let mirrorFrame = CGRect(x: mirror.x, y: mirror.y, width: mirror.width, height: mirror.height)
        let frame = MirrorDrawerPlacement.frame(
            mirror: mirrorFrame, width: RelayMetrics.Size.mirrorDrawerWidth, screens: screens(),
            preferredSide: MirrorDrawerPlacement.preferredSide(settings: chrome, mirror: mirrorFrame))
        if surface.frame != frame { surface.place(frame) }
        let wasVisible = visibility.isVisible
        visibility.isVisible = true
        if order || !wasVisible { surface.orderAbove(number, level: mirror.level ?? 0) }
    }
}

enum MirrorDrawerPlacement {
    static func frame(mirror: CGRect, width: Double, screens: [CGRect], preferredSide: MirrorDrawerSide = .auto)
        -> CGRect
    {
        let screen = screens.max { $0.intersection(mirror).area < $1.intersection(mirror).area } ?? mirror
        let desired = max(1, width)
        let rightRoom = max(0, screen.maxX - mirror.maxX)
        let leftRoom = max(0, mirror.minX - screen.minX)
        let onRight: Bool
        if preferredSide == .left {
            onRight = leftRoom < desired && rightRoom > leftRoom
        } else {
            onRight = rightRoom >= desired || rightRoom >= leftRoom
        }
        let room = onRight ? rightRoom : leftRoom
        let actualWidth = room > 0 ? min(desired, room) : desired
        return CGRect(
            x: onRight ? mirror.maxX : mirror.minX - actualWidth,
            y: mirror.minY, width: actualWidth, height: mirror.height)
    }

    static func preferredSide(settings: MirrorChromeSettings, mirror: CGRect) -> MirrorDrawerSide {
        if settings.drawerSide != .auto { return settings.drawerSide }
        let landscape = mirror.width > mirror.height
        return settings.style == .toolbar && settings.placement(isLandscape: landscape) == .right ? .left : .right
    }
}
extension CGRect { fileprivate var area: Double { isNull ? 0 : width * height } }

struct MirrorDrawerRoot: View {
    let root: ProductRoot
    @ObservedObject var preferences: ProductPreferences
    @ObservedObject var visibility: MirrorDrawerVisibility
    var body: some View {
        MirrorDrawerHost(root: root, visibility: visibility)
            .productAppearance(preferences.policy.appearance, accent: preferences.policy.accentColor)
            .productLocalization()
    }
}
