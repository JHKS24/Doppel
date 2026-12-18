import AndroidRelayCore
import AppKit
import Combine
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

@MainActor final class DoppIconObservation: ObservableObject {
    @Published private(set) var image: NSImage?
    private var observation: AnyCancellable?

    init(package: String, collections: ProductCollections?) {
        guard let collections else { return }
        image = collections.icons[package]
        observation = collections.$icons.receive(on: RunLoop.main).sink { [weak self, weak collections] _ in
            guard let self, let collections else { return }
            let next = collections.icons[package]
            if next != nil, self.image !== next { self.image = next }
        }
    }
}

struct DoppSourceIcon: View {
    let package: String
    let app: String
    let collections: ProductCollections?
    let edge: CGFloat
    @StateObject private var observation: DoppIconObservation

    init(package: String, app: String, collections: ProductCollections?, edge: CGFloat) {
        self.package = package
        self.app = app
        self.collections = collections
        self.edge = edge
        _observation = StateObject(wrappedValue: DoppIconObservation(package: package, collections: collections))
    }

    var body: some View {
        Group {
            if let image = observation.image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: edge / 4, style: .continuous).fill(Color.secondary.opacity(0.16))
                    .overlay(
                        Text(verbatim: String(app.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                            .font(.system(size: edge * 0.5, weight: .medium)).foregroundStyle(.secondary))
            }
        }
        .frame(width: edge, height: edge)
        .help(app)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(app)
        .task(id: package) {
            guard let collections, !package.isEmpty, observation.image == nil else { return }
            _ = await collections.notificationIcon(package)
        }
    }
}

struct DoppRow<Trailing: View>: View {
    let level: DoppLevel
    let accent: ProductAccentColor
    let package: String
    let app: String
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
        .padding(.vertical, 8)
        .padding(.trailing, 8)
        .background {
            if level == .high { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(DoppColors.wash) }
        }
    }

    private func layout(wide: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(DoppColors.bar(level, accent: accent) ?? .clear)
                .frame(width: 4)
                .frame(maxHeight: .infinity)
                .accessibilityHidden(true)
            DoppSourceIcon(package: package, app: app, collections: collections, edge: 28).padding(.leading, 8)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).fontWeight(level == .high ? .semibold : .regular)
                    .foregroundStyle(level == .low ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)).lineLimit(2)
                secondLine.font(.callout).lineLimit(1)
                ForEach(details, id: \.self) {
                    Text(verbatim: $0).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                if !wide { actions.padding(.top, 4) }
            }
            .frame(
                minWidth: wide ? Self.titleWidth : nil, idealWidth: wide ? Self.titleWidth : nil, maxWidth: .infinity,
                alignment: .leading
            )
            .padding(.leading, 12)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if wide { actions }
                if let time {
                    Text(verbatim: time).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .fixedSize()
            .padding(.leading, 8)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    static var titleWidth: CGFloat { 200 }

    private var actions: some View {
        HStack(spacing: 8) { trailing() }.buttonStyle(.bordered).controlSize(.small).fixedSize()
    }

    private var secondLine: Text {
        let tail = Text(verbatim: rest).foregroundStyle(.secondary)
        guard let person, !person.isEmpty else { return tail }
        let head = Text(verbatim: person).foregroundStyle(level == .high ? DoppColors.high : .secondary)
        return rest.isEmpty ? head : head + Text(verbatim: ", ").foregroundStyle(.secondary) + tail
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
    var onSeen: ((DoppSortedNotice) -> Void)?

    var body: some View {
        let r = record
        let store = agent.reminders
        let level = DoppLevel.of(r.facts(entry: entry, open: { store.status($0) == .open }), now: now)
        let calendar = agent.calendar
        var details = [String]()
        if DoppGroup(r.kind) == .plans, let did = DoppSortedPage.did(entry) { details.append(did) }
        if let detail = r.schedule == true ? r.text : r.related, !detail.isEmpty, detail != r.line {
            details.append(detail)
        }
        let time =
            calendar.isDate(r.date, inSameDayAs: now)
            ? DoppAutoWords.time(r.date, calendar: calendar)
            : DoppAutoWords.when(r.date, hasTime: false, calendar: calendar)
        return DoppRow(
            level: level, accent: accent, package: r.package, app: r.app, collections: collections, title: r.line,
            person: r.who, rest: r.who == nil || r.sender != r.who ? r.sender : "", details: details, time: time
        ) {
            if let onMeet, r.canMeet, entry.map({ $0.undone }) ?? true {
                Button(L10n.render("미리 알림에 넣기")) { onMeet(r) }
            }
            if let onSeen {
                Button(L10n.render("확인")) { onSeen(r) }
            }
        }
    }
}

struct DoppMeetSheet: View {
    @ObservedObject var agent: DoppAgent
    let record: DoppSortedNotice
    @Binding var at: Date
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.render("\(record.person ?? record.sender) 만나기")).font(.headline)
            if let related = record.related { Text(verbatim: related).font(.callout).foregroundStyle(.secondary) }
            DatePicker(L10n.render("시각"), selection: $at, in: agent.clock()...).datePickerStyle(.field)
            HStack {
                Spacer()
                Button(L10n.render("취소")) { close() }.keyboardShortcut(.cancelAction)
                Button(L10n.render("넣기")) {
                    let when = at
                    let id = record.id
                    close()
                    Task { await agent.meetCall(id, at: when) }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 380)
    }
}
