struct RelayFIFO<Element: Sendable>: Sendable {
    private var incoming: [Element] = []
    private var ready: [Element] = []
    var count: Int { incoming.count + ready.count }
    var isEmpty: Bool { incoming.isEmpty && ready.isEmpty }

    mutating func append(_ value: Element) { incoming.append(value) }

    mutating func removeFirst() -> Element {
        if ready.isEmpty {
            if incoming.count == 1 { return incoming.removeLast() }
            swap(&incoming, &ready)
            ready.reverse()
        }
        return ready.removeLast()
    }

    mutating func removeAll() { self = .init() }
}
