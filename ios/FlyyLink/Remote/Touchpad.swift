import SwiftUI
import UIKit

/// What a touchpad does with each gesture. Distances are in points.
protocol TouchpadHandler: AnyObject {
    /// One finger slid by this much over `elapsed` seconds.
    func touchpadMoved(dx: Double, dy: Double, elapsed: TimeInterval)
    /// Two or more fingers slid by this much.
    func touchpadScrolled(dx: Double, dy: Double)
    /// A quick tap with this many fingers.
    func touchpadTapped(fingers: Int)
    /// A finger was held still long enough to start dragging, and then let go.
    func touchpadHold(_ down: Bool)
}

extension TouchpadHandler {
    func touchpadHold(_ down: Bool) {}
}

/// How often a touchpad sends, and whether holding still starts a drag.
struct TouchpadPace {
    var moveEvery: TimeInterval = 0.016
    var scrollEvery: TimeInterval
    var holdToDrag: Bool

    static let computer = TouchpadPace(scrollEvery: 0.05, holdToDrag: true)
    /// Each scroll is a swipe on the TV, so they go out less often.
    static let tv = TouchpadPace(scrollEvery: 0.1, holdToDrag: false)
}

/// A laptop touchpad: slide to move, tap to click, two fingers to scroll, two-finger tap for the other click, and
/// hold still to drag. Built on UIKit touches, which count fingers reliably.
struct TouchpadSurface: UIViewRepresentable {
    let handler: TouchpadHandler
    var pace: TouchpadPace
    var onDragging: (Bool) -> Void = { _ in }

    func makeUIView(context: Context) -> TouchpadView {
        let view = TouchpadView()
        update(view)
        return view
    }

    func updateUIView(_ view: TouchpadView, context: Context) {
        update(view)
    }

    private func update(_ view: TouchpadView) {
        view.handler = handler
        view.pace = pace
        view.onDragging = onDragging
    }
}

final class TouchpadView: UIView {
    weak var handler: TouchpadHandler?
    var pace = TouchpadPace.computer
    var onDragging: (Bool) -> Void = { _ in }

    private static let holdDelay: TimeInterval = 0.45
    private static let tapTime: TimeInterval = 0.3
    private static let slop: Double = 8

    private var fingers = 0
    private var travelled = 0.0
    private var pending = CGVector.zero
    private var startedAt: TimeInterval = 0
    private var sentAt: TimeInterval = 0
    private var dragging = false
    private var hold: DispatchWorkItem?
    private let tapFeedback = UIImpactFeedbackGenerator(style: .light)
    private let holdFeedback = UIImpactFeedbackGenerator(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .allowsDirectInteraction
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let down = active(event)

        if fingers == 0 {
            start(at: touches.first?.timestamp ?? ProcessInfo.processInfo.systemUptime)
        }
        if down > fingers {
            pending = .zero
            if down > 1 { cancelHold() }
        }
        fingers = max(fingers, down)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let moving = event?.touches(for: self)?.filter { $0.phase == .moved } ?? touches
        guard !moving.isEmpty else { return }

        let sum = moving.reduce(CGVector.zero) { total, touch in
            let now = touch.location(in: self)
            let before = touch.previousLocation(in: self)
            return CGVector(dx: total.dx + now.x - before.x, dy: total.dy + now.y - before.y)
        }
        let count = CGFloat(max(active(event), 1))
        let step = CGVector(dx: sum.dx / count, dy: sum.dy / count)

        travelled += hypot(step.dx, step.dy)
        pending.dx += step.dx
        pending.dy += step.dy
        if travelled > Self.slop { cancelHold() }

        send(at: moving.first?.timestamp ?? ProcessInfo.processInfo.systemUptime, force: false)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishIfLifted(touches, event, tapping: true)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        finishIfLifted(touches, event, tapping: false)
    }

    private func start(at time: TimeInterval) {
        travelled = 0
        pending = .zero
        startedAt = time
        sentAt = time
        dragging = false
        tapFeedback.prepare()

        guard pace.holdToDrag else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.fingers == 1 else { return }

            self.holdFeedback.impactOccurred()
            self.dragging = true
            self.handler?.touchpadHold(true)
            self.onDragging(true)
        }
        hold = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdDelay, execute: work)
    }

    private func finishIfLifted(_ touches: Set<UITouch>, _ event: UIEvent?, tapping: Bool) {
        guard active(event) == 0, fingers > 0 else { return }

        let now = touches.first?.timestamp ?? ProcessInfo.processInfo.systemUptime
        cancelHold()
        send(at: now, force: true)

        if dragging {
            handler?.touchpadHold(false)
            onDragging(false)
        } else if tapping, travelled < Self.slop, now - startedAt < Self.tapTime {
            tapFeedback.impactOccurred()
            handler?.touchpadTapped(fingers: fingers)
        }

        fingers = 0
        dragging = false
    }

    private func send(at now: TimeInterval, force: Bool) {
        let elapsed = now - sentAt
        let gap = fingers > 1 ? pace.scrollEvery : pace.moveEvery
        guard pending != .zero, force || elapsed >= gap else { return }

        if fingers > 1 {
            handler?.touchpadScrolled(dx: pending.dx, dy: pending.dy)
        } else {
            handler?.touchpadMoved(dx: pending.dx, dy: pending.dy, elapsed: elapsed)
        }
        pending = .zero
        sentAt = now
    }

    private func cancelHold() {
        hold?.cancel()
        hold = nil
    }

    /// Fingers still on the glass.
    private func active(_ event: UIEvent?) -> Int {
        event?.touches(for: self)?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? 0
    }
}
