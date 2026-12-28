import AndroidRelayCore
import SwiftUI

struct WhatsNewPresenter: ViewModifier {
    @ObservedObject var news: WhatsNew
    let waits: Bool

    func body(content: Content) -> some View {
        content.sheet(
            isPresented: Binding(get: { !waits && news.previous != nil }, set: { if !$0, !waits { news.close() } })
        ) {
            WhatsNewContent(news: news)
        }
    }
}

private struct WhatsNewContent: View {
    let news: WhatsNew

    var body: some View {
        if let page = news.page { WhatsNewSheet(page: page, close: news.close) }
    }
}

struct WhatsNewSheet: View {
    let page: WhatsNew.Page
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                Text(L10n.render("업데이트로 바뀐 점")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if page.sections.count == 1, let section = page.sections.first {
                    Text(section.version).font(.callout).monospacedDigit().foregroundStyle(RelayStatusColor.metadata)
                }
            }
            ViewThatFits(in: .vertical) {
                list
                ScrollView { list.padding(.trailing, RelayMetrics.Spacing.l) }.scrollIndicatorsFlash(onAppear: true)
            }.frame(maxHeight: RelayMetrics.Size.whatsNewList)
            HStack {
                Spacer()
                EscapeCloseButton { close() }
                Button(L10n.render("닫기")) { close() }.relayDefaultAction()
            }
        }.padding(RelayMetrics.Spacing.xxxl).frame(width: RelayMetrics.Size.whatsNewSheet)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxxl) {
            ForEach(page.sections, id: \.version) { section in
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxl) {
                    if page.sections.count > 1 {
                        Text(section.version).font(.title3.weight(.semibold)).monospacedDigit().accessibilityAddTraits(
                            .isHeader)
                    }
                    ForEach(Array(section.groups.enumerated()), id: \.offset) { _, group in self.group(group) }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func group(_ group: WhatsNew.Page.Group) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.l) {
            Image(systemName: group.topic.symbol).font(.title3).foregroundStyle(Color.accentColor)
                .frame(width: RelayMetrics.Size.iconMedium).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                Text(group.topic.title).font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(group.lines, id: \.self) { line in
                    Text(line).foregroundStyle(RelayStatusColor.metadata).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
