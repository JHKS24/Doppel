import AppKit
import SwiftUI

struct NativeMediaTimeline: NSViewRepresentable {
    let trackKey: AnyHashable
    let duration: Double
    let playing: Bool
    let canSeek: Bool
    var compact = false
    var advancesDuringSeek = false
    var timesAtBottom = false
    let accessibilityLabel: String
    let position: @MainActor () -> Double
    var seek: @MainActor (Int64) async -> Void = { _ in }
    var beginSeek: (@MainActor (Int64) -> Task<Void, Never>)?

    func makeNSView(context: Context) -> MediaTimelineControl { MediaTimelineControl() }
    func updateNSView(_ view: MediaTimelineControl, context: Context) {
        view.configure(
            trackKey: trackKey, duration: duration, playing: playing,
            canSeek: canSeek, compact: compact, advancesDuringSeek: advancesDuringSeek, timesAtBottom: timesAtBottom,
            label: accessibilityLabel, position: position, seek: seek, beginSeek: beginSeek)
    }
    static func dismantleNSView(_ view: MediaTimelineControl, coordinator: ()) { view.stop() }
}

@MainActor
final class MediaTimelineControl: NSView {
    let slider = TimelineTrackingSlider()
    let elapsed = NSTextField(labelWithString: "00:00")
    let total = NSTextField(labelWithString: "00:00")
    private var position: (() -> Double)?
    private var seek: ((Int64) async -> Void)?
    private var beginSeek: ((Int64) -> Task<Void, Never>)?
    private var timer: Timer?
    private var trackKey: AnyHashable = ""
    private var generation = 0
    private var trackingGeneration: Int?
    private var waitingForSeek = false
    private var pendingTarget: Double?
    private var advancesDuringSeek = false
    private var playing = false
    private var compact = false
    private var timesAtBottom = false
    private static let animationInterval: TimeInterval = 1.0 / 30
    private static let animationTolerance: TimeInterval = 0.005
    var isAnimating: Bool { timer != nil }
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        slider.minValue = 0
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(sliderChanged)
        slider.onTrackingChanged = { [weak self] tracking in
            guard let self else { return }
            if tracking {
                self.trackingGeneration = self.generation
            } else {
                let committed = self.trackingGeneration == self.generation && self.commitSeek()
                if !committed { self.restoreUncommitted() }
                self.trackingGeneration = nil
            }
            self.refreshAnimation()
        }
        [slider, elapsed, total].forEach(addSubview)
        elapsed.isSelectable = false
        total.isSelectable = false
        elapsed.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        total.font = elapsed.font
    }
    required init?(coder: NSCoder) { nil }

    func configure(
        trackKey: AnyHashable, duration: Double, playing: Bool, canSeek: Bool,
        compact: Bool, advancesDuringSeek: Bool = false, timesAtBottom: Bool = false, label: String,
        position: @escaping () -> Double,
        seek: @escaping (Int64) async -> Void = { _ in },
        beginSeek: ((Int64) -> Task<Void, Never>)? = nil
    ) {
        if self.trackKey != trackKey {
            generation &+= 1
            waitingForSeek = false
            pendingTarget = nil
            self.trackKey = trackKey
        }
        self.position = position
        self.seek = seek
        self.beginSeek = beginSeek
        self.playing = playing
        self.advancesDuringSeek = advancesDuringSeek
        if self.compact != compact || self.timesAtBottom != timesAtBottom {
            self.compact = compact
            self.timesAtBottom = timesAtBottom
            needsLayout = true
        }
        let hasDuration = duration.isFinite && duration > 0
        slider.maxValue = hasDuration ? duration : 1
        slider.isEnabled = canSeek && hasDuration
        slider.isHidden = !hasDuration
        total.isHidden = !hasDuration
        elapsed.setAccessibilityLabel(hasDuration ? nil : label)
        slider.controlSize = compact ? .small : .regular
        slider.trackFillColor = compact ? .white.withAlphaComponent(0.9) : nil
        slider.setAccessibilityLabel(label)
        let color: NSColor = compact ? .white.withAlphaComponent(0.55) : .secondaryLabelColor
        elapsed.textColor = color
        total.textColor = color
        elapsed.alignment = compact ? .left : .right
        total.alignment = compact ? .right : .left
        setText(total, hasDuration ? Self.time(duration) : "")
        refreshPosition()
        refreshAnimation()
    }

    override func layout() {
        super.layout()
        let height = max(elapsed.intrinsicContentSize.height, total.intrinsicContentSize.height)
        if compact {
            let sliderHeight = RelayMetrics.Size.fileCompactTimelineSlider
            slider.frame = NSRect(x: 0, y: 0, width: bounds.width, height: sliderHeight)
            let labelY =
                timesAtBottom ? max(sliderHeight, bounds.height - height) : sliderHeight + RelayMetrics.Spacing.xxs
            elapsed.frame = NSRect(x: 0, y: labelY, width: bounds.width / 2, height: height)
            total.frame = NSRect(x: bounds.width / 2, y: labelY, width: bounds.width / 2, height: height)
        } else {
            let labelWidth = max(elapsed.intrinsicContentSize.width, total.intrinsicContentSize.width).rounded(.up)
            let inset = labelWidth + RelayMetrics.Spacing.l
            let sliderHeight = RelayMetrics.Size.fileTimelineSlider
            let labelY = max(0, (sliderHeight - height) / 2)
            elapsed.frame = NSRect(x: 0, y: labelY, width: labelWidth, height: height)
            slider.frame = NSRect(x: inset, y: 0, width: max(0, bounds.width - 2 * inset), height: sliderHeight)
            total.frame = NSRect(x: max(0, bounds.width - labelWidth), y: labelY, width: labelWidth, height: height)
        }
        if timer == nil { refreshAnimation() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeVisibility()
    }
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        observeVisibility()
    }
    override func viewDidHide() {
        super.viewDidHide()
        refreshAnimation()
    }
    override func viewDidUnhide() {
        super.viewDidUnhide()
        refreshPosition()
        refreshAnimation()
    }

    private func observeVisibility() {
        NotificationCenter.default.removeObserver(self)
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(visibilityChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
            if let clip = enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(
                    self, selector: #selector(visibilityChanged),
                    name: NSView.boundsDidChangeNotification, object: clip)
            }
        }
        refreshPosition()
        refreshAnimation()
    }
    @objc private func visibilityChanged() {
        refreshPosition()
        refreshAnimation()
    }

    private var shouldAnimate: Bool {
        playing && !slider.isTracking && (!waitingForSeek || advancesDuringSeek) && !isHiddenOrHasHiddenAncestor
            && window?.occlusionState.contains(.visible) == true && !visibleRect.isEmpty
    }
    private func refreshAnimation() {
        guard shouldAnimate else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.animationInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.shouldAnimate else {
                    self.refreshAnimation()
                    return
                }
                self.refreshPosition()
            }
        }
        timer.tolerance = Self.animationTolerance
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func refreshPosition() {
        guard !slider.isTracking, !waitingForSeek || advancesDuringSeek, let position else { return }
        show(position())
    }

    private func restoreUncommitted() {
        guard !slider.isTracking else { return }
        if waitingForSeek, !advancesDuringSeek, let pendingTarget {
            show(pendingTarget)
        } else if let position {
            show(position())
        }
    }

    private func show(_ value: Double) {
        guard value.isFinite else { return }
        if slider.isHidden {
            setElapsed(max(0, value))
            return
        }
        let bounded = min(slider.maxValue, max(0, value))
        if slider.doubleValue != bounded { slider.doubleValue = bounded }
        setElapsed(bounded)
    }

    @objc private func sliderChanged() {
        setElapsed(slider.doubleValue)
        if !slider.isTracking, !commitSeek() { restoreUncommitted() }
    }
    @discardableResult private func commitSeek() -> Bool {
        guard slider.isEnabled, !waitingForSeek || beginSeek != nil, let seek else { return false }
        generation &+= 1
        waitingForSeek = true
        let token = generation
        let value = Int64(slider.doubleValue.rounded())
        pendingTarget = Double(value)
        let operation = beginSeek?(value)
        refreshAnimation()
        Task { [weak self] in
            if let operation { await operation.value } else { await seek(value) }
            guard let self, self.generation == token else { return }
            self.waitingForSeek = false
            self.pendingTarget = nil
            self.refreshPosition()
            self.refreshAnimation()
        }
        return true
    }

    func stop() {
        generation &+= 1
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.removeObserver(self)
        position = nil
        seek = nil
        beginSeek = nil
        playing = false
        pendingTarget = nil
    }
    isolated deinit {
        timer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    private func setElapsed(_ milliseconds: Double) {
        let text = Self.time(milliseconds)
        setText(elapsed, text)
        if slider.accessibilityValueDescription() != text { slider.setAccessibilityValueDescription(text) }
    }
    private func setText(_ field: NSTextField, _ text: String) {
        if field.stringValue != text {
            field.stringValue = text
            needsLayout = true
        }
    }
    private static func time(_ milliseconds: Double) -> String {
        RelayFormat.duration(milliseconds.isFinite ? milliseconds / 1_000 : 0)
    }
}

@MainActor
final class TimelineTrackingSlider: NSSlider {
    private(set) var isTracking = false
    var onTrackingChanged: ((Bool) -> Void)?
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else {
            super.mouseDown(with: event)
            return
        }
        isTracking = true
        onTrackingChanged?(true)
        super.mouseDown(with: event)
        isTracking = false
        onTrackingChanged?(false)
    }
}
