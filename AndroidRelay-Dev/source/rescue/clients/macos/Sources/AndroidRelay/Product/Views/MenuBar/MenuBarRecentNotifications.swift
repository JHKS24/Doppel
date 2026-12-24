import AndroidRelayCore
import Combine

@MainActor final class MenuBarRecentNotifications: ObservableObject {
    @Published private(set) var items: [AndroidNotificationSnapshot] = []
    private var observation: AnyCancellable?
    private let select: ([AndroidNotificationSnapshot]) -> [AndroidNotificationSnapshot]

    init(
        select: @escaping ([AndroidNotificationSnapshot]) -> [AndroidNotificationSnapshot] = MenuBarNotificationPreview
            .recent
    ) {
        self.select = select
    }

    func start(_ updates: AnyPublisher<[AndroidNotificationSnapshot], Never>) {
        guard observation == nil else { return }
        observation =
            updates
            .removeDuplicates()
            .map(select)
            .removeDuplicates()
            .sink { [weak self] items in
                guard self?.items != items else { return }
                self?.items = items
            }
    }

    func stop() { observation = nil }
}
