import AndroidRelayCore
import SwiftUI

extension AndroidTextMessage {
    var isRCS: Bool { id.hasPrefix("rcs-") || id.hasPrefix("rcsfile-") }
}

struct ConversationPerson: Identifiable, Equatable {
    let name: String?
    let number: String
    var id: String { number }

    static func people(in thread: AndroidMessageThread) -> [Self] {
        let people =
            thread.fieldsV2?.group == true
            ? thread.fieldsV2?.participants.filter { !$0.isSelf }.map { Self(name: nil, number: $0.address) } ?? []
            : [Self(name: MessageSender.knownName(thread.displayName), number: thread.address)]
        var seen = Set<String>()
        return people.filter {
            PhoneRecipient.validated($0.number, forMessage: false) != nil && seen.insert($0.number).inserted
        }
    }
}

struct PopoverPress {
    private var pressed: Date?
    private var closed = Date.distantPast

    mutating func press(at time: Date = Date()) { pressed = time }
    mutating func close(at time: Date = Date()) { closed = time }

    mutating func opens(_ open: Bool) -> Bool {
        defer { pressed = nil }
        guard !open else { return false }
        guard let pressed else { return true }
        return pressed.timeIntervalSince(closed) > 0.1
    }
}

private struct PressNotingStyle: ButtonStyle {
    let pressed: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        RelayActionButtonStyle(iconOnly: true).makeBody(configuration: configuration)
            .onChange(of: configuration.isPressed) { _, down in if down { pressed() } }
    }
}

struct ConversationInfo: View {
    @ObservedObject var model: ProductPhoneModel
    let root: ProductRoot?
    let threadID: String
    let people: [ConversationPerson]
    @State private var open = false
    @State private var press = PopoverPress()

    var body: some View {
        Button {
            open = press.opens(open)
        } label: {
            Label(L10n.render("연락처 정보"), systemImage: "info.circle")
        }
        .buttonStyle(PressNotingStyle { press.press() })
        .help(L10n.render("연락처 정보"))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            ConversationPeople(model: model, root: root, threadID: threadID, people: people) { open = false }
        }
        .onChange(of: open) { _, shown in if !shown { press.close() } }
    }
}

struct ConversationPeople: View {
    @ObservedObject var model: ProductPhoneModel
    let root: ProductRoot?
    let threadID: String
    let people: [ConversationPerson]
    let close: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: RelayMetrics.Spacing.xl) {
                if people.count == 1, let person = people.first {
                    card(person)
                } else {
                    ForEach(people) { row($0) }
                }
                if let hint = model.contactEditorHint {
                    Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(RelayMetrics.Spacing.xl).frame(maxWidth: .infinity)
        }.scrollBounceBehavior(.basedOnSize)
            .frame(width: RelayMetrics.Size.shellPopoverIdeal).frame(maxHeight: RelayMetrics.Size.inspectorMinWidth)
            .fixedSize(horizontal: false, vertical: true)
            .task { await model.refreshContacts() }
            .onDisappear { model.contactEditorHint = nil }
    }

    private func card(_ person: ConversationPerson) -> some View {
        VStack(spacing: RelayMetrics.Spacing.xl) {
            ContactAvatar(name: name(person), size: 72)
            VStack(spacing: RelayMetrics.Spacing.xxs) {
                Text(name(person)).font(.title3.bold()).multilineTextAlignment(.center).lineLimit(2).textSelection(
                    .enabled)
                if name(person) != number(person) {
                    Text(number(person)).font(.callout).foregroundStyle(RelayStatusColor.supporting).textSelection(
                        .enabled)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: RelayMetrics.Spacing.m) { actions(person, iconOnly: false) }.fixedSize()
                VStack(spacing: RelayMetrics.Spacing.m) { actions(person, iconOnly: false) }
            }
        }
    }

    private func row(_ person: ConversationPerson) -> some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            ContactAvatar(name: name(person))
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                Text(name(person)).font(.headline).lineLimit(2).textSelection(.enabled)
                if name(person) != number(person) {
                    Text(number(person)).font(.callout).foregroundStyle(RelayStatusColor.supporting).textSelection(
                        .enabled)
                }
            }
            Spacer(minLength: 0)
            actions(person, iconOnly: true)
        }
    }

    @ViewBuilder private func actions(_ person: ConversationPerson, iconOnly: Bool) -> some View {
        let style = RelayActionButtonStyle(iconOnly: iconOnly)
        Button {
            close()
            model.onSamePhone { await model.dial(number: person.number, from: .conversation(threadID)) }
        } label: {
            label(L10n.render("전화 걸기"), "phone", iconOnly)
        }
        .buttonStyle(style).disabled(!model.callState.canDial || model.callActionPending).help(L10n.render("전화 걸기"))
        Button {
            NSPasteboard.relay.clearContents()
            NSPasteboard.relay.setString(person.number, forType: .string)
            close()
        } label: {
            label(L10n.render("번호 복사"), "doc.on.doc", iconOnly)
        }
        .buttonStyle(style).help(L10n.render("번호 복사"))
        if let root, saved(person) {
            Button {
                close()
                root.showContact(person.number)
            } label: {
                label(L10n.render("연락처 보기"), "person.crop.circle", iconOnly)
            }
            .buttonStyle(style).help(L10n.render("연락처 보기"))
        } else if model.canAddContact(person.number) {
            Button {
                model.onSamePhone { await model.addContact(person.number) }
            } label: {
                label(L10n.render("연락처 추가"), "plus", iconOnly)
            }
            .buttonStyle(style).help(L10n.render("폰에서 1분 안에 도플 알림을 눌러 연락처를 저장해 주세요."))
        }
    }

    @ViewBuilder private func label(_ title: String, _ symbol: String, _ iconOnly: Bool) -> some View {
        if iconOnly { Label(title, systemImage: symbol) } else { Text(title) }
    }

    private func number(_ person: ConversationPerson) -> String {
        RecentGroup.displayNumber(person.number, country: model.phoneNumberCountryISO)
    }

    private func name(_ person: ConversationPerson) -> String {
        let name = model.contact(for: person.number)?.name ?? person.name ?? person.number
        return name == person.number ? number(person) : name
    }

    private func saved(_ person: ConversationPerson) -> Bool {
        if model.contact(for: person.number) != nil { return true }
        let named = person.name.map { $0 != person.number && $0 != number(person) } ?? false
        return named && model.contactsLoadState != .loaded
    }
}

struct RCSReplyNote: View {
    let root: ProductRoot?
    let service: ProductService
    let screenAvailable: Bool
    @State private var loading = false
    @State private var choosing = false
    @State private var appeared = false
    @State private var apps: [AndroidApplication] = []

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                note
                link
            }.fixedSize()
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                note
                link
            }
        }.font(.caption).help(L10n.render("RCS로 답장하려면 폰의 메시지 앱에서 보내 주세요."))
            .confirmationDialog(L10n.render("메시지 앱 선택"), isPresented: $choosing) {
                ForEach(apps) { app in Button(title(app)) { launch(app) } }
            }
            .onAppear { appeared = true }
            .onDisappear { appeared = false }
    }

    private var note: some View {
        Text(L10n.render("RCS에 답장하면 문자로 보내요.")).foregroundStyle(RelayStatusColor.metadata)
    }

    @ViewBuilder private var link: some View {
        if root != nil, screenAvailable {
            Button(L10n.render("폰에서 열기")) { openOnPhone() }.buttonStyle(.link).disabled(loading)
                .accessibilityLabel(L10n.render("폰 메시지 앱 열기"))
        }
    }

    private func title(_ app: AndroidApplication) -> String {
        switch app.packageName {
        case "com.samsung.android.messaging": L10n.render("삼성 메시지")
        case "com.google.android.apps.messaging": L10n.render("Google 메시지")
        default: app.name
        }
    }

    private func launch(_ app: AndroidApplication) {
        guard AppAccessSnapshot(service).canLaunch else { return }
        root?.openApp(packageName: app.id, displayName: app.name)
    }

    private func openOnPhone() {
        guard let root, let device = service.mainDeviceID else { return }
        loading = true
        Task {
            await root.collections.refreshApplications(loadIcons: false)
            loading = false
            guard device == service.mainDeviceID, appeared, AppAccessSnapshot(service).canLaunch else { return }
            apps = NotificationRoute.messagingApps(root.collections.applications)
            if apps.count > 1 {
                choosing = true
            } else if let app = apps.first {
                launch(app)
            } else {
                root.showPhoneScreen()
            }
        }
    }
}
