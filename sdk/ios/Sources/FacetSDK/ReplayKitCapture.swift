import Foundation

#if canImport(UIKit) && canImport(ReplayKit)
import CoreMedia
import CoreVideo
import ReplayKit
import UIKit

final class ReplayKitCapture: NSObject {
    static let shared = ReplayKitCapture()

    private let lock = NSLock()
    private var running = false
    private var stopping = false
    private var firstFrameSeen = false
    private var onFrame: ((CVPixelBuffer, CMTime) -> Void)?
    private var onFirstFrame: (() -> Void)?
    private var onStop: ((Error?) -> Void)?

    var isAvailable: Bool {
        RPScreenRecorder.shared().isAvailable
    }

    func start(
        onFrame: @escaping (CVPixelBuffer, CMTime) -> Void,
        onFirstFrame: @escaping () -> Void,
        onStop: @escaping (Error?) -> Void,
        completion: @escaping (Error?) -> Void
    ) {
        lock.lock()
        if stopping {
            lock.unlock()
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                self?.start(
                    onFrame: onFrame,
                    onFirstFrame: onFirstFrame,
                    onStop: onStop,
                    completion: completion
                )
            }
            return
        }
        if running || RPScreenRecorder.shared().isRecording {
            running = true
            firstFrameSeen = false
            self.onFrame = onFrame
            self.onFirstFrame = onFirstFrame
            self.onStop = onStop
            lock.unlock()
            completion(nil)
            return
        }
        running = true
        firstFrameSeen = false
        self.onFrame = onFrame
        self.onFirstFrame = onFirstFrame
        self.onStop = onStop
        lock.unlock()

        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable else {
            clearCallbacks()
            completion(NSError(
                domain: "FacetReplayKit",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "ReplayKit is not available"]
            ))
            return
        }

        recorder.isMicrophoneEnabled = false
        recorder.startCapture(handler: { [weak self] sampleBuffer, type, error in
            self?.handleSampleBuffer(sampleBuffer, type: type, error: error)
        }, completionHandler: { [weak self] error in
            if let error {
                if RPScreenRecorder.shared().isRecording {
                    self?.adoptExistingCapture()
                    completion(nil)
                    return
                }
                self?.clearCallbacks()
                completion(error)
                return
            }
            completion(nil)
        })
    }

    func stopCaptureOnly(completion: (() -> Void)? = nil) {
        lock.lock()
        let shouldStop = running || RPScreenRecorder.shared().isRecording
        running = false
        stopping = shouldStop
        firstFrameSeen = false
        onFrame = nil
        onFirstFrame = nil
        onStop = nil
        lock.unlock()

        guard shouldStop else {
            completion?()
            return
        }
        RPScreenRecorder.shared().stopCapture { [weak self] _ in
            self?.markStopped()
            DispatchQueue.main.async {
                completion?()
            }
        }
    }

    private func handleSampleBuffer(_ sampleBuffer: CMSampleBuffer, type: RPSampleBufferType, error: Error?) {
        if let error {
            notifyStopped(error: error)
            return
        }
        guard type == .video, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        let frameHandler = onFrame
        let firstHandler = onFirstFrame
        let shouldNotifyFirst = !firstFrameSeen
        if shouldNotifyFirst {
            firstFrameSeen = true
        }
        lock.unlock()

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        DispatchQueue.main.async {
            if shouldNotifyFirst {
                firstHandler?()
            }
            frameHandler?(pixelBuffer, pts)
        }
    }

    private func notifyStopped(error: Error?) {
        lock.lock()
        guard running else {
            lock.unlock()
            return
        }
        running = false
        firstFrameSeen = false
        let stopHandler = onStop
        onFrame = nil
        onFirstFrame = nil
        onStop = nil
        lock.unlock()

        DispatchQueue.main.async {
            stopHandler?(error)
        }
    }

    private func adoptExistingCapture() {
        lock.lock()
        running = true
        stopping = false
        firstFrameSeen = false
        lock.unlock()
    }

    private func markStopped() {
        lock.lock()
        stopping = false
        lock.unlock()
    }

    private func clearCallbacks() {
        lock.lock()
        running = false
        stopping = false
        firstFrameSeen = false
        onFrame = nil
        onFirstFrame = nil
        onStop = nil
        lock.unlock()
    }
}
#endif
