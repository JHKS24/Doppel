import AndroidRelayCore
import SwiftUI

struct NotificationAutoDismissSection: View {
    @ObservedObject var collection: ProductCollections
    @State private var editing: NotificationAutoDismissRule?
    var body: some View {
        Section(L10n.render("자동으로 지우기")) {
            ForEach(collection.autoDismissRules) { rule in
                HStack {
                    Toggle(
                        isOn: Binding(
                            get: { rule.isEnabled },
                            set: { enabled in
                                var changed = rule
                                changed.isEnabled = enabled
                                collection.updateAutoDismissRule(changed)
                            })
                    ) {
                        VStack(alignment: .leading) {
                            Text(rule.keyword)
                            Text(NotificationPackageRows.title(rule.packageName, in: collection.notificationSources))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.settingsSwitch()
                    Button(L10n.render("편집")) { editing = rule }.buttonStyle(RelayActionButtonStyle())
                    Button(L10n.render("규칙 삭제"), systemImage: "trash", role: .destructive) {
                        collection.removeAutoDismissRule(rule.id)
                    }.buttonStyle(RelayActionButtonStyle(iconOnly: true))
                }
            }
            HStack(alignment: .center, spacing: RelayMetrics.Spacing.m) {
                Text(L10n.render("오늘 자동으로 지운 알림 \(collection.autoDismissedToday)개"))
                Spacer(minLength: 0)
                Button(L10n.render("규칙 추가"), systemImage: "plus") { editing = .init(keyword: "") }
                    .disabled(collection.autoDismissRules.count >= 100)
            }
        }
        .sheet(item: $editing) { rule in NotificationAutoDismissEditor(collection: collection, rule: rule) }
        .onAppear { collection.refreshAutoDismissDay() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            collection.refreshAutoDismissDay()
        }
    }
}

struct NotificationAutoDismissEditor: View {
    @ObservedObject var collection: ProductCollections
    @Environment(\.dismiss) private var dismiss
    @State private var rule: NotificationAutoDismissRule
    init(collection: ProductCollections, rule: NotificationAutoDismissRule) {
        self.collection = collection
        _rule = State(initialValue: rule)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            Text(L10n.render("알림 자동 지우기 규칙")).font(.headline)
            TextField(L10n.render("포함할 키워드, 2자 이상"), text: $rule.keyword)
                .textFieldStyle(.roundedBorder)
            Picker(
                L10n.render("적용할 앱"),
                selection: Binding(get: { rule.packageName ?? "" }, set: { rule.packageName = $0.isEmpty ? nil : $0 })
            ) {
                Text(L10n.render("모든 앱")).tag("")
                ForEach(NotificationPackageRows.packageWide(collection.notificationSources), id: \.packageName) { app in
                    Text(app.appName).tag(app.packageName)
                }
                if let package = rule.packageName,
                    !collection.notificationSources.contains(where: { $0.packageName == package })
                {
                    Text(package).tag(package)
                }
            }
            Text(L10n.render("지금 목록에서 \(collection.autoDismissMatches(rule))개가 일치해요"))
            if rule.isEnabled {
                Text(L10n.render("저장하면 일치한 알림을 Mac과 폰에서 지워요. 진행 중인 알림은 유지돼요. Mac에서만 받는 앱의 알림은 배너 없이 보관해요."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L10n.render("취소")) { dismiss() }.relayCancelAction()
                Button(L10n.render("저장")) {
                    rule.keyword = rule.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                    if collection.autoDismissRules.contains(where: { $0.id == rule.id }) {
                        collection.updateAutoDismissRule(rule)
                    } else {
                        collection.addAutoDismissRule(rule)
                    }
                    dismiss()
                }.disabled(!rule.isValid).relayDefaultAction()
            }
        }.padding(RelayMetrics.Spacing.l).frame(width: 420)
            .staysWhenChanged(rule)
    }
}
