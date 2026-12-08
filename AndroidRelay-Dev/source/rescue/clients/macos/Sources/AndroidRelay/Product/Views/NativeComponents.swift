import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

struct WindowChromeConfigurator: NSViewRepresentable {
  var opaqueToolbar = false
  func makeNSView(context: Context) -> WindowChromeProbe {
    let view = WindowChromeProbe()
    view.opaqueToolbar = opaqueToolbar
    return view
  }
  func updateNSView(_ view: WindowChromeProbe, context: Context) {
    view.opaqueToolbar = opaqueToolbar
    view.applyWindowChrome()
  }
}

final class WindowChromeProbe: NSView {
  var opaqueToolbar = false
  private weak var sidebarSplit: NSSplitView?
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    sidebarSplit = nil
    applyWindowChrome()
    DispatchQueue.main.async { [weak self] in self?.applyWindowChrome() }
  }

  override func layout() {
    super.layout()
    applyWindowChrome()
  }

  func applyWindowChrome() {
    guard let window else { return }
    if !window.styleMask.contains(.fullSizeContentView) { window.styleMask.insert(.fullSizeContentView) }
    if window.titlebarAppearsTransparent == opaqueToolbar { window.titlebarAppearsTransparent = !opaqueToolbar }
    if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
    let separator: NSTitlebarSeparatorStyle = opaqueToolbar ? .line : .none
    if window.titlebarSeparatorStyle != separator { window.titlebarSeparatorStyle = separator }
    if window.toolbarStyle != .unified { window.toolbarStyle = .unified }
    if sidebarSplit?.window !== window, let rootView = window.contentView?.superview {
      sidebarSplit = ShellSidebarLookup.find(in: rootView)
    }
    if let controller = sidebarSplit?.delegate as? NSSplitViewController,
      let sidebar = controller.splitViewItems.first, !sidebar.canCollapse {
        sidebar.canCollapse = true
    }
  }
}

@MainActor enum ShellSidebarLookup {
  static func find(in view: NSView) -> NSSplitView? {
    if let split = view as? NSSplitView,
      split.identifier?.rawValue.localizedCaseInsensitiveContains("SidebarNavigationSplitView") == true,
      let controller = split.delegate as? NSSplitViewController, !controller.splitViewItems.isEmpty { return split }
    for child in view.subviews {
      if let split = find(in: child) { return split }
    }
    return nil
  }
}

struct NativeMaterial: NSViewRepresentable {
  let material: NSVisualEffectView.Material
  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    v.material = material
    v.blendingMode = .behindWindow
    v.state = .followsWindowActiveState
    return v
  }
  func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

struct MacSidebarRow: View {
  let title: String
  let systemImage: String
  let color: Color
  var body: some View {
    HStack(spacing: RelayMetrics.Spacing.l) {
      Image(systemName: systemImage)
        .symbolRenderingMode(.monochrome).foregroundStyle(Color.accentColor)
        .font(.title3).frame(width: RelayMetrics.Size.iconLarge).accessibilityHidden(true)
      Text(title).font(.body).lineLimit(1)
      Spacer(minLength: 0)
    }
    .frame(minHeight: RelayMetrics.Size.compactRow).contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

struct NativeHelp: View {
  let title: String
  let text: String
  @State private var open = false
  var body: some View {
    Button {
      open.toggle()
    } label: {
      Image(systemName: "questionmark")
        .font(.callout.weight(.semibold))
        .foregroundStyle(.primary)
        .frame(width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
    }
    .buttonStyle(.plain)
    .frame(width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
    .contentShape(Circle())
    .help(title)
    .accessibilityLabel(title + L10n.render(" 도움말"))
      .popover(isPresented: $open) {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
          HStack {
            Text(title).font(.headline)
            Spacer()
            Button(L10n.render("닫기")) { open = false }.keyboardShortcut(.cancelAction)
          }
          Text(text).fixedSize(horizontal: false, vertical: true)
        }.padding(RelayMetrics.Spacing.xxl).frame(minWidth: RelayMetrics.Size.shellPopoverMinimum, idealWidth: RelayMetrics.Size.shellPopoverIdeal, maxWidth: RelayMetrics.Size.shellPopoverMaximum).background(NativeMaterial(material: .popover))
      }
  }
}

struct ToolbarRefreshRun: Equatable, Sendable {
  private(set) var running = false
  mutating func begin(busy: Bool) -> Bool {
    guard !busy, !running else { return false }
    running = true
    return true
  }
  mutating func end() { running = false }
}

enum ToolbarRefreshBusy {
  static func messages(_ threads: MessageLoadingState) -> Bool { threads == .loading }
  static func calls(calls: CallListLoadState, contacts: CallListLoadState) -> Bool {
    calls == .loading || contacts == .loading
  }
  static func apps(refreshing: Bool, canBrowse: Bool) -> Bool { refreshing || !canBrowse }
  static func recent(showsSaved: Bool, savedLoading: Bool, phoneBusy: Bool) -> Bool {
    showsSaved ? savedLoading : phoneBusy
  }
}

struct ToolbarRefreshButton: View {
  let label: String
  var busy = false
  let refresh: @MainActor () async -> Void
  @State private var run = ToolbarRefreshRun()

  var body: some View {
    Button {
      guard run.begin(busy: busy) else { return }
      Task { await refresh(); run.end() }
    } label: {
      Image(systemName: "arrow.clockwise")
        .frame(width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(busy || run.running)
    .keyboardShortcut("r", modifiers: .command)
    .help(L10n.render("새로고침") + " (⌘R)")
    .accessibilityLabel(label)
  }
}
public enum ProductAppearanceCoordinator {
  @MainActor public static func applyStored(from root: ProductRoot) {
    apply(root.preferences.policy.appearance)
  }

  @MainActor static func apply(_ name: String) {
    guard let app = NSApp else { return }
    let target: NSAppearance? = switch name {
    case "dark": NSAppearance(named: .darkAqua)
    case "light": NSAppearance(named: .aqua)
    default: nil
    }
    if app.appearance?.name != target?.name { app.appearance = target }
  }
}
extension View {
  func productAppearance(_ name: String, accent: ProductAccentColor = .blue) -> some View {
    preferredColorScheme(name == "dark" ? .dark : name == "light" ? .light : nil)
      .accentColor(accent.color)
      .task(id: name) { await ProductAppearanceCoordinator.apply(name) }
  }
}
extension ProductAccentColor {
  var color: Color {
    guard rgb(dark: false) != nil else { return Color(nsColor: .controlAccentColor) }
    return Color(nsColor: NSColor(name: nil) { appearance in
      let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      let value = rgb(dark: dark) ?? 0x3B7CFF
      return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
        blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    })
  }
}
extension ToolbarContent {
  @ToolbarContentBuilder func productToolbarBackground() -> some ToolbarContent {
    if #available(macOS 26.0, *) { sharedBackgroundVisibility(.hidden) }
    else { self }
  }
}
