import AndroidRelayCore
import SwiftUI

struct ConversationFind: Equatable {
    var isOpen = false
    var text = ""
    private(set) var matches: [String] = []
    private(set) var current: String?

    var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var position: Int? { current.flatMap { matches.firstIndex(of: $0) }.map { matches.count - $0 } }

    mutating func update(_ rows: [MessageHistoryRow], hidingCodes: Bool) {
        let query = query
        matches =
            query.isEmpty
            ? []
            : rows.filter {
                (!hidingCodes || $0.codes.isEmpty)
                    && ($0.body.localizedStandardContains(query)
                        || $0.local?.attachmentName?.localizedStandardContains(query) == true
                        || $0.attachments.contains { $0.name.localizedStandardContains(query) })
            }.map(\.id)
        if current.map(matches.contains) != true { current = matches.last }
    }

    mutating func move(older: Bool) {
        guard let current, let index = matches.firstIndex(of: current) else { return }
        let next = older ? index - 1 : index + 1
        self.current = matches[(next + matches.count) % matches.count]
    }

    mutating func close() { self = Self() }
}

struct ConversationFindBar: View {
    @Binding var find: ConversationFind
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(L10n.render("이 대화에서 검색"), text: $find.text)
                .textFieldStyle(.plain).focused($focused)
                .onSubmit {
                    find.move(older: true)
                    focused = true
                }
                .onExitCommand { find.close() }
            if !find.query.isEmpty {
                Text(find.position.map { "\($0) / \(find.matches.count)" } ?? L10n.render("검색 결과가 없어요"))
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            button(L10n.render("이전 메시지"), symbol: "chevron.up") { find.move(older: true) }
                .disabled(find.matches.count < 2)
            button(L10n.render("다음 메시지"), symbol: "chevron.down") { find.move(older: false) }
                .disabled(find.matches.count < 2)
            button(L10n.render("닫기"), symbol: "xmark") { find.close() }
        }
        .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.m)
        .background(.quaternary.opacity(0.25))
        .onAppear { focused = true }
    }

    private func button(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(RelayActionButtonStyle(iconOnly: true)).help(title).accessibilityLabel(title)
    }
}
