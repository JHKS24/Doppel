import AndroidRelayCore
import AppKit
import SwiftUI

enum DoppColors {
    static let high = Color(nsColor: RelayStatusColor.nsColor(light: 0xD92D20, dark: 0xFF8A80))
    static let calm = Color(nsColor: RelayStatusColor.nsColor(light: 0x2160E3, dark: 0x78A6FF))
    static let wash = Color(
        nsColor: NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return dark
                ? NSColor(srgbRed: 1, green: 0x8A / 255, blue: 0x80 / 255, alpha: 0.12)
                : NSColor(srgbRed: 0xD9 / 255, green: 0x2D / 255, blue: 0x20 / 255, alpha: 0.08)
        })

    static func warm(_ accent: ProductAccentColor, system: NSColor = .controlAccentColor) -> Bool {
        switch accent {
        case .red, .pink, .orange: return true
        case .system:
            guard let c = system.usingColorSpace(.sRGB), c.saturationComponent > 0.2 else { return false }
            let hue = c.hueComponent * 360
            return hue < 45 || hue >= 300
        default: return false
        }
    }

    static func normal(_ accent: ProductAccentColor, system: NSColor = .controlAccentColor) -> Color {
        if warm(accent, system: system) { return calm }
        if accent == .system { return .accentColor }
        return Color(nsColor: V4ProductAccentLook.nsColor(accent))
    }

    static func bar(_ level: DoppLevel, accent: ProductAccentColor) -> Color? {
        switch level {
        case .high: high
        case .normal: normal(accent)
        case .low: nil
        }
    }
}

enum V4ProductAccentLook {
    static func nsColor(_ accent: ProductAccentColor) -> NSColor {
        guard let light = accent.rgb(dark: false), let dark = accent.rgb(dark: true) else { return .controlAccentColor }
        return RelayStatusColor.nsColor(light: Int(light), dark: Int(dark))
    }
}

struct DoppSourceIcon: View {
    let package: String
    let app: String
    var profile: String?
    var isCurrent: Bool?
    let collections: ProductCollections?
    let edge: CGFloat

    var body: some View {
        Group {
            if let collections {
                NotificationAppIcon(
                    source: .init(
                        packageName: package, appName: app, activeCount: 0,
                        sourceProfileID: profile, sourceIsCurrentProfile: isCurrent), collection: collections,
                    edge: edge)
            } else {
                NotificationAppIcon.placeholder(edge: edge, package: package)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(app)
        .help(app)
    }
}

struct DoppRow<Trailing: View>: View {
    let level: DoppLevel
    let accent: ProductAccentColor
    let package: String
    let app: String
    var profile: String?
    var isCurrent: Bool?
    let collections: ProductCollections?
    let title: String
    let person: String?
    let rest: String
    var details: [String] = []
    var time: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            layout(wide: true)
            layout(wide: false)
        }
        .listRowBackground(level == .high ? DoppColors.wash : nil)
    }

    private func layout(wide: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            DoppSourceIcon(
                package: package, app: app, profile: profile, isCurrent: isCurrent, collections: collections,
                edge: RelayMetrics.Size.compactRow)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                    if let color = DoppColors.bar(level, accent: accent) {
                        Circle().fill(color).frame(width: RelayMetrics.Spacing.m, height: RelayMetrics.Spacing.m)
                            .alignmentGuide(.firstTextBaseline) { $0.height + RelayMetrics.Spacing.xxs }
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: title).fontWeight(level == .high ? .semibold : .regular)
                        .foregroundStyle(level == .low ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)).lineLimit(
                            2
                        )
                        .accessibilityLabel(level == .high ? title + ", " + L10n.render("중요") : title)
                }
                secondLine.font(.callout).lineLimit(1)
                ForEach(details, id: \.self) {
                    Text(verbatim: $0).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                if !wide { actions.padding(.top, RelayMetrics.Spacing.xs) }
            }
            .frame(
                minWidth: wide ? Self.titleWidth : nil, idealWidth: wide ? Self.titleWidth : nil, maxWidth: .infinity,
                alignment: .leading
            )
            .padding(.leading, RelayMetrics.Spacing.l)
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                if wide { actions }
                if let time {
                    Text(verbatim: time).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .fixedSize()
            .frame(minHeight: RelayMetrics.Size.compactRow)
            .padding(.leading, RelayMetrics.Spacing.m)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    static var titleWidth: CGFloat { 200 }

    private var actions: some View {
        HStack(spacing: RelayMetrics.Spacing.m) { trailing() }.buttonStyle(RelayActionButtonStyle()).fixedSize()
    }

    private var secondLine: Text {
        let tail = Text(verbatim: rest).foregroundStyle(.secondary)
        guard let person, !person.isEmpty else { return tail }
        let head = Text(verbatim: person).foregroundStyle(level == .high ? DoppColors.high : .secondary)
        if rest.isEmpty || person == rest || person.hasPrefix(rest + " (") { return head }
        return head + Text(verbatim: ", ").foregroundStyle(.secondary) + tail
    }
}

struct DoppRecordMenu: View {
    @ObservedObject var agent: DoppAgent
    let record: DoppSortedNotice
    let collections: ProductCollections

    private func priority(app: Bool) -> Binding<DoppPriority> {
        Binding {
            let memory = agent.auto.memory
            if app {
                return
                    (memory.appForNotice(record.package, record.profile, record.isCurrent) ?? DoppApp(record.appSource))
                    .priority
            }
            return memory.sender(record.author)?.priority ?? .normal
        } set: { value in
            Task { await agent.setPriority(value, for: record, app: app) }
        }
    }

    var body: some View {
        let person = L10n.render("이 사람 중요도")
        let app = L10n.render("이 앱 중요도")
        Menu(person) { DoppPriorityPicker(name: person, priority: priority(app: false)).pickerStyle(.inline) }
            .disabled(record.author.isEmpty)
        Menu(app) { DoppPriorityPicker(name: app, priority: priority(app: true)).pickerStyle(.inline) }
        Button(L10n.render("이 앱 제외")) { Task { await agent.setPriority(.excluded, for: record, app: true) } }
        Divider()
        if record.kind != .promotion {
            Button(L10n.render("광고로 분류")) { Task { await agent.correct(record, .ad, collections: collections) } }
        }
        if record.kind != .spam {
            Button(L10n.render("스팸으로 분류")) { Task { await agent.correct(record, .spam, collections: collections) } }
        }
    }
}

struct DoppRecordRow: View {
    @ObservedObject var agent: DoppAgent
    let record: DoppSortedNotice
    let entry: DoppAutoEntry?
    let collections: ProductCollections
    let accent: ProductAccentColor
    let now: Date
    var onMeet: ((DoppSortedNotice) -> Void)?
    var onTime: ((DoppAutoEntry) -> Void)?
    var onSeen: ((DoppSortedNotice) -> Void)?

    var body: some View {
        let r = record
        let store = agent.reminders
        let level = DoppLevel.of(
            r.facts(entry: entry, memory: agent.auto.memory, open: { store.status($0) == .open }), now: now)
        let calendar = agent.calendar
        var details = [String]()
        if DoppGroup(r.kind) == .plans, let did = DoppSortedPage.did(entry) { details.append(did) }
        if let detail = r.related, !detail.isEmpty, detail != r.line { details.append(detail) }
        let time =
            calendar.isDate(r.date, inSameDayAs: now)
            ? DoppAutoWords.time(r.date, calendar: calendar)
            : DoppAutoWords.when(r.date, hasTime: false, calendar: calendar)
        return DoppRow(
            level: level, accent: accent, package: r.package, app: r.app, profile: r.profile, isCurrent: r.isCurrent,
            collections: collections, title: r.line,
            person: r.spamReason?.title ?? r.displayWho(in: agent.auto.memory), rest: r.sender,
            details: details, time: time
        ) {
            if r.kind.silent {
                Button(r.kind == .spam ? L10n.render("스팸 아님") : L10n.render("광고 아님")) {
                    Task { await agent.correct(r, r.kind == .spam ? .notSpam : .notAd, collections: collections) }
                }
            } else if let entry, entry.canRemind(at: now, calendar: calendar) {
                Button(L10n.render("미리 알림 추가"), systemImage: "plus") { Task { await agent.remindAuto(entry.id) } }
            } else if let onTime, let entry, entry.takesTime {
                Button(L10n.render("미리 알림 추가"), systemImage: "plus") { onTime(entry) }
            } else if let onMeet, r.canMeet, entry.map({ $0.undone }) ?? true {
                Button(L10n.render("미리 알림 추가"), systemImage: "plus") { onMeet(r) }
            }
            if let onSeen {
                Button(L10n.render("읽음으로 표시|Dopp")) { onSeen(r) }
            }
        }
        .contextMenu { DoppRecordMenu(agent: agent, record: r, collections: collections) }
    }
}

enum DoppTimeChoice: Identifiable {
    case meet(DoppSortedNotice), remind(DoppAutoEntry), reschedule(DoppAutoEntry)

    var id: UUID {
        switch self {
        case .meet(let record): record.id
        case .remind(let entry), .reschedule(let entry): entry.id
        }
    }

    var title: String {
        switch self {
        case .meet: L10n.render("만날 시각")
        case .remind: L10n.render("언제 알릴까요?")
        case .reschedule: L10n.render("시각 바꾸기")
        }
    }

    var detail: String? {
        switch self {
        case .meet(let record): record.related
        case .remind(let entry), .reschedule(let entry): entry.title
        }
    }

    func start(now: Date) -> Date {
        switch self {
        case .meet(let record): record.relatedDue ?? now
        case .remind(let entry), .reschedule(let entry): max(entry.due ?? now, now)
        }
    }

    @MainActor func add(_ agent: DoppAgent, at: Date) async -> Bool {
        switch self {
        case .meet(let record): await agent.meetCall(record.id, at: at)
        case .remind(let entry): await agent.remindAt(entry.id, at: at)
        case .reschedule(let entry):
            await agent.reschedule(entry.id, at: agent.calendar.dateInterval(of: .minute, for: at)?.start ?? at)
        }
    }
}

struct DoppMeetSheet: View {
    @ObservedObject var agent: DoppAgent
    let choice: DoppTimeChoice
    @Binding var at: Date
    let close: () -> Void
    @State private var adding = false
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            Text(verbatim: choice.title).font(.headline)
            if let detail = choice.detail { Text(verbatim: detail).font(.callout).foregroundStyle(.secondary) }
            DatePicker(L10n.render("시각"), selection: $at, in: agent.clock()...).datePickerStyle(.field)
            if let issue {
                Text(verbatim: issue).font(.callout).foregroundStyle(RelayStatusColor.warning).fixedSize(
                    horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(L10n.render("취소")) { close() }.relayCancelAction()
                if case .reschedule = choice {
                    Button(L10n.render("저장"), action: add).relayDefaultAction()
                } else {
                    Button(L10n.render("추가"), systemImage: "plus", action: add).relayDefaultAction()
                }
            }
        }.padding(RelayMetrics.Spacing.xxl).frame(width: 380).disabled(adding)
            .staysWhenChanged(at, saving: adding)
    }

    private func add() {
        guard at > agent.clock() else {
            issue = L10n.render("지금보다 뒤의 시각을 골라 주세요.")
            return
        }
        issue = nil
        adding = true
        Task {
            if await choice.add(agent, at: at) { close() } else { issue = agent.deliveryIssue }
            adding = false
        }
    }
}
