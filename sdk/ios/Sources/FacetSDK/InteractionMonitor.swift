#if canImport(UIKit)
import UIKit

public struct InteractionEventPayload: Encodable {
    public let kind: String
    public let timestamp: Double
    public let point: PointPayload?
    public let direction: String?
    public let distance: Double?
    public let text: String?
    public let key: String?
    public let inputCommandId: String?
    public let hitView: HitViewPayload?

    public struct PointPayload: Encodable {
        public let x: Double
        public let y: Double
    }

    public struct HitViewPayload: Encodable {
        public let runtimeId: String
        public let className: String
        public let accessibilityId: String?
        public let accessibilityLabel: String?
        public let text: String?
        public let frame: FramePayload

        public struct FramePayload: Encodable {
            public let x: Double
            public let y: Double
            public let w: Double
            public let h: Double
        }
    }
}

/// Monitors user interactions (physical touches on the device screen) and reports them
/// via a callback. The WebSocketServer hooks this up to `sendEvent("userInteraction", ...)`.
///
/// Uses a transparent UIWindow with a pass-through hit test to observe touch events
/// without interfering with the app's normal touch handling.
final class InteractionMonitor {
    private let onInteraction: (InteractionEventPayload) -> Void
    private var monitorWindow: MonitorWindow?
    private var textDebounceTimer: Timer?
    private var lastTextValue: String?
    private var pendingInputCommandId: String?

    init(onInteraction: @escaping (InteractionEventPayload) -> Void) {
        self.onInteraction = onInteraction
    }

    func start() {
        guard monitorWindow == nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.installMonitorWindow()
            self?.observeTextChanges()
        }
    }

    func stop() {
        DispatchQueue.main.async { [weak self] in
            self?.monitorWindow?.isHidden = true
            self?.monitorWindow = nil
            self?.textDebounceTimer?.invalidate()
            self?.textDebounceTimer = nil
            NotificationCenter.default.removeObserver(self as Any)
        }
    }

    /// Server sets this before injecting an InputCommand so SDK can tag the resulting
    /// userInteraction event with the same id for dedup.
    func setPendingInputCommandId(_ id: String?) {
        pendingInputCommandId = id
    }

    // MARK: - Monitor Window

    private func installMonitorWindow() {
        guard let scene = facetActiveWindowScene() else { return }
        let window = MonitorWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        window.windowLevel = .alert + 1000
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = true
        window.rootViewController = PassthroughViewController()
        window.isHidden = false
        window.onTouchEvent = { [weak self] phase, touches, event in
            self?.handleTouchPhase(phase, touches: touches, event: event)
        }
        monitorWindow = window
    }

    // MARK: - Touch Handling

    private var activeTouches: [UITouch: CGPoint] = [:]
    private var touchStartTime: TimeInterval = 0

    private func handleTouchPhase(_ phase: TouchPhase, touches: Set<UITouch>, event: UIEvent?) {
        guard let touch = touches.first else { return }
        let point = touch.location(in: nil)

        switch phase {
        case .began:
            activeTouches[touch] = point
            touchStartTime = CACurrentMediaTime()

        case .moved:
            activeTouches[touch] = point

        case .ended:
            let startPoint = activeTouches.removeValue(forKey: touch) ?? point
            let duration = CACurrentMediaTime() - touchStartTime
            let dx = point.x - startPoint.x
            let dy = point.y - startPoint.y
            let distance = sqrt(dx * dx + dy * dy)

            if distance > 20 {
                emitSwipe(from: startPoint, to: point, distance: distance)
            } else if duration > 0.5 {
                emitInteraction(kind: "longPress", point: point)
            } else {
                emitInteraction(kind: "tap", point: point)
            }

        case .cancelled:
            activeTouches.removeValue(forKey: touch)
        }
    }

    private func emitSwipe(from: CGPoint, to: CGPoint, distance: CGFloat) {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let direction: String
        if abs(dx) > abs(dy) {
            direction = dx > 0 ? "right" : "left"
        } else {
            direction = dy > 0 ? "down" : "up"
        }

        let hitView = hitTestView(at: from)
        let payload = InteractionEventPayload(
            kind: "swipe",
            timestamp: Date().timeIntervalSince1970 * 1000,
            point: .init(x: Double(from.x), y: Double(from.y)),
            direction: direction,
            distance: Double(distance),
            text: nil,
            key: nil,
            inputCommandId: consumeInputCommandId(),
            hitView: hitView
        )
        onInteraction(payload)
    }

    private func emitInteraction(kind: String, point: CGPoint) {
        let hitView = hitTestView(at: point)
        let payload = InteractionEventPayload(
            kind: kind,
            timestamp: Date().timeIntervalSince1970 * 1000,
            point: .init(x: Double(point.x), y: Double(point.y)),
            direction: nil,
            distance: nil,
            text: nil,
            key: nil,
            inputCommandId: consumeInputCommandId(),
            hitView: hitView
        )
        onInteraction(payload)
    }

    // MARK: - Text Input Observation

    private func observeTextChanges() {
        NotificationCenter.default.addObserver(
            forName: UITextField.textDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let field = notification.object as? UITextField else { return }
            self?.debounceTextInput(field.text ?? "")
        }
        NotificationCenter.default.addObserver(
            forName: UITextView.textDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let view = notification.object as? UITextView else { return }
            self?.debounceTextInput(view.text ?? "")
        }
    }

    private func debounceTextInput(_ text: String) {
        lastTextValue = text
        textDebounceTimer?.invalidate()
        textDebounceTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            guard let self, let text = self.lastTextValue else { return }
            let payload = InteractionEventPayload(
                kind: "textInput",
                timestamp: Date().timeIntervalSince1970 * 1000,
                point: nil,
                direction: nil,
                distance: nil,
                text: text,
                key: nil,
                inputCommandId: self.consumeInputCommandId(),
                hitView: nil
            )
            self.onInteraction(payload)
        }
    }

    // MARK: - Hit Test

    private func hitTestView(at point: CGPoint) -> InteractionEventPayload.HitViewPayload? {
        // Find the actual app window (not our monitor window)
        guard let appWindow = activeWindows()
            .first(where: { $0 !== monitorWindow && !$0.isHidden })
        else { return nil }

        guard let view = appWindow.hitTest(point, with: nil) else { return nil }

        let frame = view.convert(view.bounds, to: nil)
        return .init(
            runtimeId: String(format: "%p", unsafeBitCast(view, to: Int.self)),
            className: String(describing: type(of: view)),
            accessibilityId: view.accessibilityIdentifier,
            accessibilityLabel: view.accessibilityLabel,
            text: (view as? UILabel)?.text ?? (view as? UITextField)?.text ?? (view as? UITextView)?.text,
            frame: .init(x: Double(frame.origin.x), y: Double(frame.origin.y), w: Double(frame.size.width), h: Double(frame.size.height))
        )
    }

    private func consumeInputCommandId() -> String? {
        let id = pendingInputCommandId
        pendingInputCommandId = nil
        return id
    }
}

// MARK: - Monitor Window (pass-through)

private enum TouchPhase {
    case began, moved, ended, cancelled
}

private final class MonitorWindow: UIWindow {
    var onTouchEvent: ((TouchPhase, Set<UITouch>, UIEvent?) -> Void)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Always return nil so touches pass through to the underlying app windows
        return nil
    }

    override func sendEvent(_ event: UIEvent) {
        super.sendEvent(event)
        guard let touches = event.allTouches else { return }
        for touch in touches {
            let phase: TouchPhase
            switch touch.phase {
            case .began: phase = .began
            case .moved: phase = .moved
            case .ended: phase = .ended
            case .cancelled: phase = .cancelled
            default: continue
            }
            onTouchEvent?(phase, [touch], event)
        }
    }
}

private final class PassthroughViewController: UIViewController {
    override func loadView() {
        let v = PassthroughView()
        v.backgroundColor = .clear
        self.view = v
    }
}

private final class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        return nil
    }
}
#endif
