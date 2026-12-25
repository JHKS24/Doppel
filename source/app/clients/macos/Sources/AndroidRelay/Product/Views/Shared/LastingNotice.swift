import SwiftUI

enum LastingCondition {
    static let delay: Duration = .seconds(4)

    static func settled(_ holds: Bool, already: Bool, after delay: Duration = delay) async -> Bool {
        guard holds else { return false }
        guard !already else { return true }
        do { try await Task.sleep(for: delay) } catch { return false }
        return true
    }
}

struct LastingNotice<Content: View>: View {
    private let holds: Bool
    private let delay: Duration
    private let content: () -> Content
    @State private var lasted: Bool

    init(_ holds: Bool, after delay: Duration = LastingCondition.delay, @ViewBuilder content: @escaping () -> Content) {
        self.holds = holds
        self.delay = delay
        self.content = content
        _lasted = State(initialValue: holds)
    }

    var body: some View {
        VStack(spacing: 0) {
            if holds, lasted { content() }
        }
        .task(id: holds) { lasted = await LastingCondition.settled(holds, already: lasted, after: delay) }
    }
}
