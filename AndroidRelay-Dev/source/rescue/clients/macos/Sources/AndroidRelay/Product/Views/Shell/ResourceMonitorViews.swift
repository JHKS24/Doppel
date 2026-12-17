import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

enum ResourceMonitorPresentation {
    static func label(_ metric: ResourceMetric) -> String {
        switch metric {
        case .cpu: "CPU"
        case .memory: "RAM"
        case .gpu: "GPU"
        case .cpuPower: L10n.render("CPU 추정 전력")
        case .diskRead: L10n.render("디스크 읽기")
        case .diskWrite: L10n.render("디스크 쓰기")
        }
    }

    static func chosen(_ options: ResourceMonitorOptions) -> [ResourceMetric] {
        ResourceMetric.allCases.filter { options.visibleMetrics.contains($0) }
    }

    static func graphed(_ options: ResourceMonitorOptions) -> [ResourceMetric] {
        let list = chosen(options)
        return list.isEmpty ? [.cpu, .memory, .gpu] : list
    }

    static func reason(_ metric: ResourceMetric, codes: [String: String]) -> String? {
        guard let code = codes[metric.rawValue], !code.isEmpty else { return nil }
        switch code {
        case "app_gpu_unavailable": return L10n.render("앱 GPU 값을 읽을 수 없어요")
        case "app_energy_unavailable", "cpu_energy_unavailable": return L10n.render("앱 전력 값을 읽을 수 없어요")
        case "app_disk_io_unavailable": return L10n.render("앱 디스크 입출력 값을 읽을 수 없어요")
        case "helper_identity_unverified": return L10n.render("함께 도는 도우미 프로그램을 확인하지 못해 합계를 내지 않았어요")
        case "first_sample": return L10n.render("다음 측정부터 보여요")
        case "app_cpu_unavailable": return L10n.render("앱 CPU 값을 읽을 수 없어요")
        case "app_memory_unavailable": return L10n.render("앱 메모리 값을 읽을 수 없어요")
        default: return L10n.render("값을 읽을 수 없어요")
        }
    }

    static func periodTitle(_ period: ResourcePeriod) -> String {
        switch period {
        case .day: L10n.render("최근 1일")
        case .week: L10n.render("최근 7일")
        case .month: L10n.render("최근 30일")
        }
    }

    static func historyReason(_ code: String?) -> String? {
        switch code {
        case nil: nil
        case "mixed_measurement_segments": L10n.render("측정 기준이 달라 평균을 비교할 수 없어요")
        default: L10n.render("기록을 읽을 수 없어요")
        }
    }

    static func graphValue(_ metric: ResourceMetric, _ value: Double?) -> String {
        guard let value else { return "--" }
        switch metric {
        case .memory: return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
        case .cpuPower: return String(format: "%.2f W", value)
        case .diskRead, .diskWrite:
            return ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .file) + "/s"
        default: return String(format: "%.1f%%", value)
        }
    }
}

struct ResourceChartData: Equatable {
    var segments: [[CGPoint]] = []
    var gaps: [ClosedRange<Double>] = []
    var maximum = 0.0
    var hasPoints: Bool { !segments.isEmpty }

    init() {}
    init(window: ResourceHistoryWindow, metric: ResourceMetric) {
        let span = max(window.end.timeIntervalSince(window.start), 1)
        let rows = window.points.filter { $0.metrics[metric]?.average != nil }.sorted { $0.start < $1.start }
        func x(_ date: Date) -> Double { min(max(date.timeIntervalSince(window.start) / span, 0), 1) }
        guard !rows.isEmpty else {
            gaps = [0...1]
            return
        }
        var current: [CGPoint] = []
        var previous: ResourceHistoryPoint?
        for row in rows {
            let width = max(row.end.timeIntervalSince(row.start), 60)
            let value = row.metrics[metric]?.average ?? 0
            maximum = max(maximum, value)
            let joined =
                previous.map { $0.segment == row.segment && row.start.timeIntervalSince($0.end) <= width * 1.5 }
                ?? false
            if !joined, !current.isEmpty {
                segments.append(current)
                current = []
            }
            if let last = previous, row.start.timeIntervalSince(last.end) > width * 1.5 {
                gaps.append(x(last.end)...x(row.start))
            }
            current.append(
                CGPoint(
                    x: x(
                        Date(
                            timeIntervalSince1970: (row.start.timeIntervalSince1970 + row.end.timeIntervalSince1970) / 2
                        )), y: value))
            previous = row
        }
        if !current.isEmpty { segments.append(current) }
        if let first = rows.first,
            first.start.timeIntervalSince(window.start) > max(first.end.timeIntervalSince(first.start), 60) * 1.5
        {
            gaps.append(0...x(first.start))
        }
        if let last = rows.last,
            window.end.timeIntervalSince(last.end) > max(last.end.timeIntervalSince(last.start), 60) * 1.5
        {
            gaps.append(x(last.end)...1)
        }
    }
}

struct ResourceChart: View {
    let current: ResourceChartData
    var previous: ResourceChartData?
    var mini = false
    var label: String = ""

    var body: some View {
        Canvas { context, size in
            let top: CGFloat = 2
            let bottom: CGFloat = size.height - 2
            let ceiling = CGFloat(max(current.maximum, previous?.maximum ?? 0) * 1.15)
            let scale: CGFloat = ceiling > 0 ? ceiling : 1
            for gap in current.gaps {
                let left = CGFloat(gap.lowerBound) * size.width
                let right = CGFloat(gap.upperBound) * size.width
                context.fill(
                    Path(CGRect(x: left, y: top, width: max(right - left, 1), height: bottom - top)),
                    with: .color(Color.secondary.opacity(0.12)))
            }
            var base = Path()
            base.move(to: CGPoint(x: 0, y: bottom))
            base.addLine(to: CGPoint(x: size.width, y: bottom))
            context.stroke(base, with: .color(.secondary.opacity(0.3)), lineWidth: 1)
            func draw(_ data: ResourceChartData, color: Color, dash: [CGFloat]) {
                var path = Path()
                for segment in data.segments {
                    let points = segment.map {
                        CGPoint(x: $0.x * size.width, y: bottom - $0.y / scale * (bottom - top))
                    }
                    if points.count == 1, let only = points.first {
                        context.fill(
                            Path(ellipseIn: CGRect(x: only.x - 1.75, y: only.y - 1.75, width: 3.5, height: 3.5)),
                            with: .color(color))
                    } else if let first = points.first {
                        path.move(to: first)
                        for point in points.dropFirst() { path.addLine(to: point) }
                    }
                }
                context.stroke(
                    path, with: .color(color),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round, dash: dash))
            }
            if !mini, let previous { draw(previous, color: .secondary.opacity(0.8), dash: [4, 4]) }
            draw(current, color: .accentColor, dash: [])
        }
        .frame(height: mini ? 44 : 150)
        .accessibilityElement()
        .accessibilityLabel(label)
    }
}

@MainActor final class ResourceHistoryModel: ObservableObject {
    @Published private(set) var comparison: ResourceHistoryComparison?
    private var generation = 0

    func load(_ period: ResourcePeriod) async {
        generation += 1
        let ticket = generation
        let result = await ResourceMonitorController.shared.history(period: period)
        guard ticket == generation, !Task.isCancelled else { return }
        comparison = result
    }
    func clear(_ period: ResourcePeriod) async {
        await ResourceMonitorController.shared.clearHistory()
        await load(period)
    }
}

struct ResourceHistoryView: View {
    private let monitor = ResourceMonitorController.shared
    @State private var monitorOptions = ResourceMonitorController.shared.options
    @State private var unsupportedReasons = ResourceMonitorController.shared.unsupportedReasons
    @StateObject private var history = ResourceHistoryModel()
    @State private var period = ResourcePeriod.day
    @State private var metric = ResourceMetric.cpu
    @State private var compare = true
    @State private var historyRevision = ResourceMonitorController.shared.historyRevision

    private var metrics: [ResourceMetric] { ResourceMonitorPresentation.graphed(monitorOptions) }
    private var loadKey: String {
        "\(period.rawValue)/\(monitorOptions.recordEnabled)/\(monitorOptions.retentionDays)/\(historyRevision)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            Picker(L10n.render("기간"), selection: $period) {
                ForEach(ResourcePeriod.allCases, id: \.self) {
                    Text(ResourceMonitorPresentation.periodTitle($0)).tag($0)
                }
            }.pickerStyle(.segmented).labelsHidden()
            Picker(L10n.render("항목"), selection: $metric) {
                ForEach(metrics, id: \.self) { Text(ResourceMonitorPresentation.label($0)).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            content
        }
        .onReceive(monitor.$options.removeDuplicates()) { monitorOptions = $0 }
        .onReceive(monitor.$unsupportedReasons.removeDuplicates()) { unsupportedReasons = $0 }
        .onReceive(monitor.$historyRevision.removeDuplicates()) { historyRevision = $0 }
        .task(id: loadKey) { await history.load(period) }
        .onChange(of: metrics) { _, list in if !list.contains(metric) { metric = list[0] } }
        .onAppear { if !metrics.contains(metric) { metric = metrics[0] } }
    }

    @ViewBuilder private var content: some View {
        if let comparison = history.comparison {
            let current = ResourceChartData(window: comparison.current, metric: metric)
            let previous = ResourceChartData(window: comparison.previous, metric: metric)
            if metric == .gpu || metric == .cpuPower,
                let reason = ResourceMonitorPresentation.reason(metric, codes: unsupportedReasons),
                !comparison.current.points.contains(where: { $0.metrics[metric] != nil }),
                !comparison.previous.points.contains(where: { $0.metrics[metric] != nil })
            {
                Text(reason).foregroundStyle(.secondary)
            } else {
                ResourceChart(
                    current: current, previous: compare && previous.hasPoints ? previous : nil,
                    label: ResourceMonitorPresentation.label(metric) + ", "
                        + ResourceMonitorPresentation.periodTitle(period))
                Toggle(L10n.render("이전 기간과 비교"), isOn: $compare).toggleStyle(.switch)
                if let note = noteText(comparison, current: current, previous: previous) {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                summary(comparison)
                if metric.isDiskIO, let reason = ResourceMonitorPresentation.reason(metric, codes: unsupportedReasons) {
                    Text(reason).font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func noteText(
        _ comparison: ResourceHistoryComparison, current: ResourceChartData, previous: ResourceChartData
    ) -> String? {
        if comparison.unavailableReason != nil { return L10n.render("기록을 읽을 수 없어요") }
        if !current.hasPoints && !previous.hasPoints {
            return monitorOptions.recordEnabled ? L10n.render("이 기간에 기록이 없어요") : L10n.render("기록이 꺼져 있어요")
        }
        return ResourceMonitorPresentation.historyReason(comparison.current.summaryUnavailableReason)
            ?? ResourceMonitorPresentation.historyReason(comparison.previous.summaryUnavailableReason)
    }

    private func coverage(_ window: ResourceHistoryWindow, _ summary: ResourceMetricSummary?) -> String {
        let seconds = window.end.timeIntervalSince(window.start)
        guard let summary, seconds > 0 else { return "--" }
        return String(format: "%.0f%%", min(max(summary.coverageSeconds / seconds * 100, 0), 100))
    }

    private func summary(_ comparison: ResourceHistoryComparison) -> some View {
        Grid(alignment: .leading, horizontalSpacing: RelayMetrics.Spacing.xl, verticalSpacing: RelayMetrics.Spacing.xs)
        {
            GridRow {
                Text("")
                Text(L10n.render("평균"))
                Text(L10n.render("최대"))
                Text(L10n.render("측정 범위"))
                if metric.isDiskIO { Text(L10n.render("측정 합계")) }
            }.font(.caption).foregroundStyle(.secondary)
            ForEach([(L10n.render("이번 기간"), comparison.current), (L10n.render("이전 기간"), comparison.previous)], id: \.0)
            { title, window in
                let values = window.metrics[metric]
                GridRow {
                    Text(title)
                    Text(ResourceMonitorPresentation.graphValue(metric, values?.average))
                    Text(ResourceMonitorPresentation.graphValue(metric, values?.maximum))
                    Text(coverage(window, values))
                    if metric.isDiskIO {
                        Text(
                            values.map {
                                ByteCountFormatter.string(fromByteCount: Int64($0.weightedSum), countStyle: .file)
                            } ?? "--")
                    }
                }.monospacedDigit()
            }
        }
    }
}

struct AppVisibilityReporter: View {
    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .background(WindowVisibilityReader { ResourceMonitorController.shared.setAppVisible($0) })
            .onDisappear { ResourceMonitorController.shared.setAppVisible(false) }
            .accessibilityHidden(true)
    }
}

struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ObservingView { ObservingView(onChange: onChange) }
    func updateNSView(_ view: ObservingView, context: Context) { view.onChange = onChange }
    static func dismantleNSView(_ view: ObservingView, coordinator: ()) { view.teardown() }

    final class ObservingView: NSView {
        var onChange: (Bool) -> Void
        private var tokens: [NSObjectProtocol] = []
        private var last: Bool?

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }

        private var visible: Bool {
            guard let window else { return false }
            return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
                && !NSApp.isHidden
        }
        private func publish() {
            let value = visible
            guard value != last else { return }
            last = value
            onChange(value)
        }
        func teardown() {
            for token in tokens { NotificationCenter.default.removeObserver(token) }
            tokens = []
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            teardown()
            if let window {
                let center = NotificationCenter.default
                for name in [
                    NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                    NSWindow.didDeminiaturizeNotification, NSWindow.willCloseNotification,
                ] {
                    tokens.append(
                        center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                            Task { @MainActor in self?.publish() }
                        })
                }
                for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                    tokens.append(
                        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                            Task { @MainActor in self?.publish() }
                        })
                }
            }
            publish()
        }
    }
}
