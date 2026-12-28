import Combine
import Foundation

@MainActor final class FileWorkspaceObservation: ObservableObject {
    private var subscriptions = Set<AnyCancellable>()
    init(_ recent: RecentContentController) {
        watch(recent.$pages)
        watch(recent.$loadErrors)
        watch(recent.$range)
        watch(recent.$fileFolder)
        watch(recent.$photoSort)
        watch(recent.$fileSort)
        watch(recent.$photoDescending)
        watch(recent.$fileDescending)
        watch(recent.$isBusy)
        watch(recent.$previewItem)
        watch(recent.$verifiedPreview)
        watch(recent.$catalogStates)
        watch(recent.$catalogFailures)
        watch(recent.$fileOrder)
    }
    private func watch<T>(_ publisher: Published<T>.Publisher) {
        publisher.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
    }
}
