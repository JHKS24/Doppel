import AndroidRelayCore
import SwiftUI

struct RecentDatesSheet: View {
    let apply: (ProductRecentRange) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var first: Date
    @State private var last: Date

    init(range: ProductRecentRange, now: Date = Date(), apply: @escaping (ProductRecentRange) -> Void) {
        self.apply = apply
        let days = range.days
        _first = State(initialValue: days?.first ?? Calendar.current.date(byAdding: .day, value: -6, to: now) ?? now)
        _last = State(initialValue: min(days?.last ?? now, now))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            Text(L10n.render("날짜 지정")).font(.headline)
            Grid(
                alignment: .leading, horizontalSpacing: RelayMetrics.Spacing.xl, verticalSpacing: RelayMetrics.Spacing.l
            ) {
                GridRow {
                    Text(L10n.render("시작일"))
                    picker(L10n.render("시작일"), selection: $first)
                }
                GridRow {
                    Text(L10n.render("종료일"))
                    picker(L10n.render("종료일"), selection: $last)
                }
            }
            HStack {
                Spacer()
                Button(L10n.render("취소")) { dismiss() }.relayCancelAction()
                Button(L10n.render("적용")) {
                    apply(ProductRecentRange(from: first, to: last))
                    dismiss()
                }.relayDefaultAction()
            }
        }
        .padding(RelayMetrics.Spacing.xxl).frame(width: 320)
        .staysWhenChanged(["\(first.timeIntervalSince1970)", "\(last.timeIntervalSince1970)"])
    }

    private func picker(_ title: String, selection: Binding<Date>) -> some View {
        DatePicker(title, selection: selection, in: ...Date(), displayedComponents: .date)
            .datePickerStyle(.compact).labelsHidden()
    }
}
