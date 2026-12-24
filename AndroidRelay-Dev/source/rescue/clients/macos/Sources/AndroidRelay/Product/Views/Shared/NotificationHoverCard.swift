import SwiftUI

extension RelayMetrics.Size {
    static let hoverCardMaxWidth: CGFloat = 420
}

enum NotificationHoverCardTiming {
    static let showDelay: Duration = .milliseconds(400)
}

struct NotificationHoverCard<Icon: View>: View {
    let appName: String
    let title: String
    let bodyText: String
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
            icon()
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(appName).font(.caption).foregroundStyle(.secondary)
                if !title.isEmpty { Text(title).font(.body.weight(.semibold)) }
                if !bodyText.isEmpty { Text(bodyText).font(.body).foregroundStyle(.secondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(RelayMetrics.Spacing.l)
        .frame(width: RelayMetrics.Size.hoverCardMaxWidth)
        .accessibilityHidden(true)
    }
}

private struct TruncationProbe: ViewModifier {
    let text: String
    let font: Font
    let lineLimit: Int
    @Binding var truncated: Bool
    @State private var limited: CGFloat = 0
    @State private var full: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { proxy in
                    Color.clear.onAppear { limited = proxy.size.height }
                        .onChange(of: proxy.size.height) { _, value in limited = value }
                }
            )
            .background(
                Text(text).font(font).fixedSize(horizontal: false, vertical: true).hidden()
                    .background(
                        GeometryReader { proxy in
                            Color.clear.onAppear { full = proxy.size.height }
                                .onChange(of: proxy.size.height) { _, value in full = value }
                        })
            )
            .onChange(of: limited) { _, _ in truncated = full > limited + 1 }
            .onChange(of: full) { _, _ in truncated = full > limited + 1 }
            .onChange(of: text) { _, _ in truncated = full > limited + 1 }
    }
}

extension View {
    func reportsTruncation(of text: String, font: Font, lineLimit: Int, into truncated: Binding<Bool>) -> some View {
        modifier(TruncationProbe(text: text, font: font, lineLimit: lineLimit, truncated: truncated))
    }

    func notificationHoverCard<Card: View>(enabled: Bool, @ViewBuilder card: @escaping () -> Card) -> some View {
        modifier(NotificationHoverCardPresenter(enabled: enabled, card: card))
    }
}

private struct NotificationHoverCardPresenter<Card: View>: ViewModifier {
    let enabled: Bool
    let card: () -> Card
    @State private var shown = false
    @State private var pending: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                pending?.cancel()
                guard inside, enabled else {
                    shown = false
                    return
                }
                pending = Task { @MainActor in
                    try? await Task.sleep(for: NotificationHoverCardTiming.showDelay)
                    if !Task.isCancelled { shown = true }
                }
            }
            .onChange(of: enabled) { _, now in
                if !now {
                    pending?.cancel()
                    shown = false
                }
            }
            .onDisappear {
                pending?.cancel()
                shown = false
            }
            .popover(isPresented: $shown, attachmentAnchor: .rect(.bounds), arrowEdge: .top) { card() }
    }
}
