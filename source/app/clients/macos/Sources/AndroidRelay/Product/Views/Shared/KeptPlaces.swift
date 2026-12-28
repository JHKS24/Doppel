import SwiftUI

@MainActor final class KeptPlaces {
    private var places: [String: any KeptPlaceResetting] = [:]

    func place<Value: Equatable>(_ name: String, _ start: Value) -> KeptPlace<Value> {
        if let place = places[name] as? KeptPlace<Value> { return place }
        let place = KeptPlace(start)
        places[name] = place
        return place
    }

    func reset() { places.values.forEach { $0.reset() } }
}

@MainActor private protocol KeptPlaceResetting: AnyObject {
    func reset()
}

@MainActor final class KeptPlace<Value: Equatable>: ObservableObject, KeptPlaceResetting {
    private let start: Value
    @Published private(set) var value: Value

    init(_ start: Value) {
        self.start = start
        value = start
    }
    func set(_ next: Value) { if value != next { value = next } }
    func reset() { set(start) }
}

@MainActor @propertyWrapper struct Kept<Value: Equatable>: DynamicProperty {
    @ObservedObject private var place: KeptPlace<Value>

    init(wrappedValue start: Value, _ name: String, in places: KeptPlaces) { place = places.place(name, start) }

    var wrappedValue: Value {
        get { place.value }
        nonmutating set { place.set(newValue) }
    }
    var projectedValue: Binding<Value> { Binding(get: { place.value }, set: { place.set($0) }) }
}

extension View {
    func covered<Cover: View>(_ covered: Bool, @ViewBuilder by cover: () -> Cover) -> some View {
        opacity(covered ? 0 : 1).disabled(covered).allowsHitTesting(!covered).accessibilityHidden(covered)
            .overlay(alignment: .top) { if covered { cover() } }
    }

    func startsAt<ID: Hashable>(_ chosen: ID?) -> some View {
        ScrollViewReader { proxy in startsAt(chosen, in: proxy) }
    }

    func startsAt<ID: Hashable>(_ chosen: @autoclosure @escaping () -> ID?, in proxy: ScrollViewProxy) -> some View {
        task {
            guard let id = chosen() else { return }
            await Task.yield()
            if !Task.isCancelled { proxy.scrollTo(id, anchor: .center) }
        }
    }
}
