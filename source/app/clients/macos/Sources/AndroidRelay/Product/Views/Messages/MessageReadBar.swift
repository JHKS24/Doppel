import AndroidRelayCore
import Combine
import SwiftUI

struct MessageReadBar: View {
    struct Count: Equatable {
        var unread = 0
        var ads = 0
        var picked = 0
        var marked: Int?
        var kept = 0
        var unchecked = 0
        var working = false
    }
    let count: Count
    var markPicked: () -> Void = {}
    var clear: () -> Void = {}
    var markAll: () -> Void = {}
    var markAds: () -> Void = {}
    var undo: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            if count.picked > 1 {
                line(L10n.render("\(count.picked)개 선택됨")) {
                    Button(L10n.render("선택 해제"), action: clear)
                    Button(L10n.render("읽음으로 표시"), action: markPicked)
                }
            } else {
                if let marked = count.marked {
                    if marked > 0 {
                        line(L10n.render("대화 \(marked)개를 읽음으로 표시했어요")) { Button(L10n.render("되돌리기"), action: undo) }
                    }
                    if count.kept > 0 { left(L10n.render("광고가 아닌 문자가 섞인 대화 \(count.kept)개는 그대로 두었어요.")) }
                    if count.unchecked > 0 { left(L10n.render("폰에서 문자를 읽지 못한 대화 \(count.unchecked)개는 그대로 두었어요.")) }
                }
                if count.unread > 0 {
                    line(L10n.render("읽지 않은 대화 \(count.unread)개")) {
                        Button(L10n.render("모두 읽음으로 표시"), action: markAll)
                    }
                    if count.ads > 0 {
                        line(L10n.render("그중 광고 \(count.ads)개")) {
                            if count.working { ProgressView().controlSize(.small) }
                            Button(L10n.render("광고만 읽음으로 표시"), action: markAds)
                        }
                    }
                }
            }
        }
        .font(.callout).buttonStyle(RelayActionButtonStyle()).disabled(count.working)
        .help(L10n.render("폰에 알림이 남아 있는 대화는 폰에서도 읽음으로 바뀌어요."))
        .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.vertical, RelayMetrics.Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func left(_ text: String) -> some View {
        Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func line<Actions: View>(_ text: String, @ViewBuilder actions: () -> Actions) -> some View {
        let actions = actions()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.l) {
                Text(text).foregroundStyle(RelayStatusColor.supporting).fixedSize()
                Spacer(minLength: RelayMetrics.Spacing.m)
                actions.fixedSize()
            }
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(text).foregroundStyle(RelayStatusColor.supporting)
                HStack(spacing: RelayMetrics.Spacing.l) { actions }
            }
        }
    }
}

struct MessageReadControls: View {
    struct AdQuery: Equatable {
        let threads: [AndroidMessageThread]
        let revision: Int
    }
    @ObservedObject var model: ProductPhoneModel
    let root: ProductRoot?
    let visible: [MessageThreadEntry]
    let unreadOnly: Bool
    @Binding var picked: Set<String>
    @State private var ads: [AndroidMessageThread] = []
    @State private var revision = 0
    @State private var working = false

    var body: some View {
        let unseen = unreadOnly ? visible.map(\.thread).filter(model.isUnseen) : []
        let undo = model.readUndo.flatMap { $0.device == model.messageContentDevice ? $0 : nil }
        Group {
            if picked.count > 1 || undo != nil || !unseen.isEmpty {
                MessageReadBar(
                    count: .init(
                        unread: unseen.count, ads: ads.count, picked: picked.count, marked: undo?.before.count,
                        kept: undo?.kept ?? 0, unchecked: undo?.unchecked ?? 0, working: working),
                    markPicked: {
                        mark(visible.map(\.id).filter(picked.contains))
                        picked = []
                    }, clear: { picked = [] },
                    markAll: { mark(unseen.map(\.id)) }, markAds: markAds, undo: model.undoRead)
                Divider()
            }
        }
        .task(id: AdQuery(threads: unseen, revision: revision)) {
            let candidates = unseen.filter { model.mixedAdThreads[$0.id] != $0 }
            let found = await model.ads(in: candidates, dopp: root?.doppAgent.auto ?? DoppAutoState())
            if !Task.isCancelled { ads = found }
        }
        .onReceive(
            root?.doppAgent.$book.dropFirst().map { _ in }.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()
        ) {
            model.mixedAdThreads.removeAll()
            revision += 1
        }
        .onChange(of: visible.map(\.id)) { _, ids in
            let kept = picked.intersection(ids)
            if kept != picked { picked = kept }
        }
        .onDisappear {
            model.mixedAdThreads.removeAll()
            model.readUndo = nil
        }
    }

    private func mark(_ ids: [String]) { tellPhone(model.markRead(ids)) }
    private func tellPhone(_ marked: [AndroidMessageThread]) {
        guard let root else { return }
        model.markReadOnPhoneAfterUndo(marked, collections: root.collections)
    }
    private func markAds() {
        guard !working else { return }
        working = true
        Task {
            let marked = await model.markAdsRead(ads, dopp: root?.doppAgent.auto ?? DoppAutoState())
            working = false
            revision += 1
            tellPhone(marked)
        }
    }
}
