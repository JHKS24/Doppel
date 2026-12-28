import AndroidRelayCore
import Combine
import Foundation

@MainActor final class WhatsNew: ObservableObject {
    struct Edition: Decodable, Sendable {
        let version: String
        let mac: [Group]
        let phone: [Group]
    }

    struct Group: Decodable, Sendable {
        let topic: Topic
        let ko: [String]
        let en: [String]
    }

    enum Topic: String, Decodable, Sendable {
        case messages, notifications, files, mac, dopp, screen, other

        init(from decoder: Decoder) throws {
            self = try Topic(rawValue: decoder.singleValueContainer().decode(String.self)) ?? .other
        }

        var title: String {
            switch self {
            case .messages: L10n.render("문자")
            case .notifications: L10n.render("알림")
            case .files: L10n.render("사진과 파일")
            case .mac: L10n.render("Mac 제어")
            case .dopp: "Dopp"
            case .screen: L10n.render("폰 화면")
            case .other: L10n.render("그 밖의 개선")
            }
        }

        var symbol: String {
            switch self {
            case .messages: "message"
            case .notifications: "bell"
            case .files: "photo"
            case .mac: "desktopcomputer"
            case .dopp: "sparkle"
            case .screen: "iphone"
            case .other: "checkmark.circle"
            }
        }
    }

    struct Page: Identifiable, Equatable {
        struct Section: Equatable {
            let version: String
            let groups: [Group]
        }
        struct Group: Equatable {
            let topic: Topic
            let lines: [String]
        }
        let id: String
        let sections: [Section]
    }

    static let key = "whatsNew.seenVersion"
    static let firstPublic = "1.0.1"

    @Published private(set) var previous: AppUpdateVersion?
    private let defaults: UserDefaults
    private let current: AppUpdateVersion?
    private let editions: [Edition]
    private var loading: AnyCancellable?

    init(
        defaults: UserDefaults, current: AppUpdateVersion? = AppUpdateController.current,
        editions: [Edition] = WhatsNew.packaged()
    ) {
        self.defaults = defaults
        self.current = current
        self.editions = editions
    }

    static func packaged() -> [Edition] {
        LocalizationCatalog.defaultBundles().lazy.compactMap { $0.url(forResource: "whats-new", withExtension: "json") }
            .first
            .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([Edition].self, from: $0) } ?? []
    }

    func start(_ pairings: PairedDeviceStore) {
        loading = pairings.$isLoaded.combineLatest(pairings.$isLoading, pairings.$problem).filter {
            $0 && !$1 && $2 == nil
        }.first()
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.begin(usedBefore: !pairings.value.devices.isEmpty)
            }
    }

    func begin(usedBefore: Bool) {
        guard let current else { return }
        let stored = defaults.string(forKey: Self.key).flatMap(AppUpdateVersion.init)
        guard let previous = stored ?? (usedBefore ? AppUpdateVersion(Self.firstPublic) : current), previous < current
        else {
            if stored == nil { close() }
            return
        }
        self.previous = previous
        if page?.sections.isEmpty == true { close() }
    }

    var page: Page? {
        guard let previous, let current else { return nil }
        return Page(
            id: current.name, sections: Self.sections(editions, after: previous, upTo: current, language: L10n.language)
        )
    }

    static func sections(
        _ editions: [Edition], after previous: AppUpdateVersion, upTo current: AppUpdateVersion,
        language: AppLanguage
    ) -> [Page.Section] {
        editions.compactMap { edition in AppUpdateVersion(edition.version).map { (version: $0, groups: edition.mac) } }
            .filter { previous < $0.version && $0.version <= current && !$0.groups.isEmpty }
            .sorted { $0.version > $1.version }
            .map { section in
                .init(
                    version: section.version.name,
                    groups: section.groups.map { .init(topic: $0.topic, lines: language == .korean ? $0.ko : $0.en) })
            }
    }

    func close() {
        previous = nil
        if let current { defaults.set(current.name, forKey: Self.key) }
    }
}
