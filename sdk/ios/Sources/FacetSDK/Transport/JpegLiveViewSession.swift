import Foundation

#if canImport(UIKit)
import UIKit

final class JpegLiveViewSession {
    struct FrameEvent: Encodable, Equatable {
        let sessionId: String
        let ts: Double
        let seq: Int
        let fmt: String
        let w: Double
        let h: Double
        let data: String
    }

    private var fps: Int
    private var quality: CGFloat
    private var maxSize: Int
    private let sendFrame: (FrameEvent) -> Void
    private let sendState: (LiveViewStateEvent) -> Void

    private var timer: DispatchSourceTimer?
    private var sessionId: String?
    private var frameSeq = 0
    private var framesSent = 0

    init(
        fps: Int,
        quality: Int,
        maxSize: Int,
        sendFrame: @escaping (FrameEvent) -> Void,
        sendState: @escaping (LiveViewStateEvent) -> Void
    ) {
        self.fps = max(1, min(fps, 10))
        self.quality = CGFloat(max(1, min(quality, 100))) / 100.0
        self.maxSize = max(0, maxSize)
        self.sendFrame = sendFrame
        self.sendState = sendState
    }

    func start(sessionId: String) -> Bool {
        runOnMain {
            self.stopLocked()
            self.sessionId = sessionId
            self.frameSeq = 0
            self.framesSent = 0
            self.startTimerLocked()
            self.sendState(LiveViewStateEvent(
                sessionId: sessionId,
                actualFps: self.fps,
                streamBackend: "uikit-render",
                codec: "jpeg",
                reason: "started"
            ))
            return true
        }
    }

    func stop() -> Int {
        runOnMain {
            let sent = self.framesSent
            self.stopLocked()
            return sent
        }
    }

    func update(fps nextFps: Int?, maxSize nextMaxSize: Int?, quality nextQuality: Int? = nil) -> Bool {
        runOnMain {
            guard let sessionId = self.sessionId else { return false }
            var didUpdate = false
            if let nextFps {
                self.fps = max(1, min(nextFps, 10))
                self.startTimerLocked()
                didUpdate = true
            }
            if let nextMaxSize {
                self.maxSize = max(0, nextMaxSize)
                didUpdate = true
            }
            if let nextQuality {
                self.quality = CGFloat(max(1, min(nextQuality, 100))) / 100.0
                didUpdate = true
            }
            if didUpdate {
                self.sendState(LiveViewStateEvent(
                    sessionId: sessionId,
                    actualFps: self.fps,
                    streamBackend: "uikit-render",
                    codec: "jpeg",
                    reason: "manual"
                ))
            }
            return true
        }
    }

    private func stopLocked() {
        timer?.cancel()
        timer = nil
        sessionId = nil
    }

    private func startTimerLocked() {
        timer?.cancel()
        let source = DispatchSource.makeTimerSource(queue: .main)
        let interval = DispatchTimeInterval.milliseconds(max(1, Int(round(1000.0 / Double(fps)))))
        source.schedule(deadline: .now(), repeating: interval)
        source.setEventHandler { [weak self] in
            self?.captureTick()
        }
        timer = source
        source.resume()
    }

    private func captureTick() {
        guard let sessionId else { return }
        guard let frame = makeFrame(sessionId: sessionId, seq: frameSeq) else { return }
        frameSeq += 1
        framesSent += 1
        sendFrame(frame)
    }

    private func makeFrame(sessionId: String, seq: Int) -> FrameEvent? {
        let windows = activeWindows()
        let bounds = UIScreen.main.bounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        let screen = UIScreen.main
        let physW = Int(bounds.width * screen.scale)
        let physH = Int(bounds.height * screen.scale)
        let (targetW, _) = Self.applyMaxSize(physW: physW, physH: physH, maxSize: maxSize)
        let renderScale = max(0.1, CGFloat(targetW) / bounds.width)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = renderScale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        let image = renderer.image { context in
            context.cgContext.setFillColor(UIColor.black.cgColor)
            context.cgContext.fill(bounds)
            for window in windows {
                #if canImport(AVFoundation) && canImport(ObjectiveC)
                let drew = VideoLayerFramePatcher.withPatchedVideoLayers(in: window) { afterScreenUpdates in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: afterScreenUpdates)
                }
                if !drew {
                    window.layer.render(in: context.cgContext)
                }
                #else
                if !window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) {
                    window.layer.render(in: context.cgContext)
                }
                #endif
            }
            // JPEG LiveView 恒为应用内渲染,捕不到跨进程键盘 → 键盘可见时画占位块。
            if let keyboard = keyboardFrameInScreen() {
                KeyboardOverlay.drawPlaceholder(in: keyboard.frame)
            }
        }
        guard let data = image.jpegData(compressionQuality: quality) else { return nil }
        return FrameEvent(
            sessionId: sessionId,
            ts: Date().timeIntervalSince1970 * 1000,
            seq: seq,
            fmt: "jpeg",
            w: Double(image.size.width * image.scale),
            h: Double(image.size.height * image.scale),
            data: data.base64EncodedString()
        )
    }

    private static func applyMaxSize(physW: Int, physH: Int, maxSize: Int) -> (Int, Int) {
        let longSide = max(physW, physH)
        if maxSize > 0, longSide > maxSize {
            let ratio = Double(maxSize) / Double(longSide)
            return (max(1, Int(Double(physW) * ratio)), max(1, Int(Double(physH) * ratio)))
        }
        return (physW, physH)
    }
}

#else

final class JpegLiveViewSession {
    struct FrameEvent: Encodable, Equatable {
        let sessionId: String
        let ts: Double
        let seq: Int
        let fmt: String
        let w: Double
        let h: Double
        let data: String
    }

    init(
        fps: Int,
        quality: Int,
        maxSize: Int,
        sendFrame: @escaping (FrameEvent) -> Void,
        sendState: @escaping (LiveViewStateEvent) -> Void
    ) {}

    func start(sessionId: String) -> Bool { false }
    func stop() -> Int { 0 }
    func update(fps nextFps: Int?, maxSize nextMaxSize: Int?, quality nextQuality: Int? = nil) -> Bool { false }
}

#endif
