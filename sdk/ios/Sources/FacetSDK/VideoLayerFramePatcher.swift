import Foundation

#if canImport(UIKit) && canImport(AVFoundation) && canImport(ObjectiveC)
import AVFoundation
import CoreImage
import ObjectiveC
import QuartzCore
import UIKit
#if canImport(FacetSDKObjC)
import FacetSDKObjC
#endif

private var playerItemOutputKey: UInt8 = 0

struct VideoLayerPatch {
    weak var layer: CALayer?
    let previousContents: Any?
    let previousGravity: CALayerContentsGravity
    let hiddenSublayers: [(CALayer, Bool)]
}

struct VideoLayerPatchSet {
    let sampleBufferLayers: [CALayer]
    let playerLayers: [VideoLayerPatch]

    var isEmpty: Bool {
        sampleBufferLayers.count == 0 && playerLayers.isEmpty
    }
}

enum VideoLayerFramePatcher {
    private static let ciContext = CIContext()

    static func install() {
        FacetSampleBufferCaptureInstall()
    }

    static func withPatchedVideoLayers<T>(
        in window: UIWindow,
        waitForScreenUpdates: Bool = true,
        onPatchState: ((Bool) -> Void)? = nil,
        _ body: (_ afterScreenUpdates: Bool) -> T
    ) -> T {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let patches = applyLastFrame(to: window)
        CATransaction.commit()
        let hasPatches = !patches.isEmpty
        onPatchState?(hasPatches)

        defer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            restore(patches)
            CATransaction.commit()
        }

        return body(hasPatches && waitForScreenUpdates)
    }

    static func applyLastFrame(to window: UIWindow) -> VideoLayerPatchSet {
        install()
        let sampleBufferLayers = FacetSampleBufferCaptureApplyLastFrame(window)
        var playerLayers: [AVPlayerLayer] = []
        collectPlayerLayers(from: window.layer, into: &playerLayers)

        var patches: [VideoLayerPatch] = []
        for layer in playerLayers {
            // 可见性先判：不在可视区里的播放器一个像素都画不出来，patch 它纯属浪费，
            // 而且会让 `hasPatches` 为真、把 LiveView 采集压到 5fps
            // （`LiveViewSession.patchedVideoMaxFps`）。几何判定比 `copyCurrentImage`
            // 便宜几个数量级，必须排在它前面。
            guard LayerVisibility.intersectsVisibleArea(of: layer, in: window.layer) else { continue }
            guard
                let item = layer.player?.currentItem,
                let cgImage = copyCurrentImage(from: item)
            else {
                continue
            }

            let sublayers = layer.sublayers ?? []
            let hiddenStates = sublayers.map { ($0, $0.isHidden) }
            patches.append(VideoLayerPatch(
                layer: layer,
                previousContents: layer.contents,
                previousGravity: layer.contentsGravity,
                hiddenSublayers: hiddenStates
            ))

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contents = cgImage
            layer.contentsGravity = contentsGravity(for: layer.videoGravity)
            for sublayer in sublayers {
                sublayer.isHidden = true
            }
            CATransaction.commit()
        }
        return VideoLayerPatchSet(sampleBufferLayers: sampleBufferLayers, playerLayers: patches)
    }

    static func restore(_ patches: VideoLayerPatchSet) {
        guard !patches.isEmpty else { return }
        FacetSampleBufferCaptureRestoreLayers(patches.sampleBufferLayers)
        guard !patches.playerLayers.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for patch in patches.playerLayers {
            guard let layer = patch.layer else { continue }
            layer.contents = patch.previousContents
            layer.contentsGravity = patch.previousGravity
            for (sublayer, hidden) in patch.hiddenSublayers {
                sublayer.isHidden = hidden
            }
        }
        CATransaction.commit()
    }

    private static func collectPlayerLayers(from layer: CALayer, into result: inout [AVPlayerLayer]) {
        if let playerLayer = layer as? AVPlayerLayer {
            result.append(playerLayer)
        }
        for sublayer in layer.sublayers ?? [] {
            collectPlayerLayers(from: sublayer, into: &result)
        }
    }

    private static func copyCurrentImage(from item: AVPlayerItem) -> CGImage? {
        let (output, justCreated) = ensureOutput(on: item)
        // output 刚装上时 pipeline 还没把帧灌进来，copyPixelBuffer 首次返回 nil。
        // 单次 snapshot 不像 LiveView 那样连续取帧，所以这里要短暂等待首帧到达再取，
        // 否则播放器区域会是纯黑/纯背景（LiveView 第二帧起就有帧，不受影响）。
        guard let pixelBuffer = copyPixelBufferWaitingForFirstFrame(output: output, item: item, allowWait: justCreated) else {
            return nil
        }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return nil }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        return ciContext.createCGImage(image, from: CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// 取当前帧；output 刚创建时给最多 ~250ms 让首帧到达后重试。
    private static func copyPixelBufferWaitingForFirstFrame(
        output: AVPlayerItemVideoOutput,
        item: AVPlayerItem,
        allowWait: Bool
    ) -> CVPixelBuffer? {
        var displayTime = CMTime.invalid
        let itemTime = item.currentTime()
        if let pixelBuffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &displayTime) {
            return pixelBuffer
        }
        guard allowWait else { return nil }

        // 主线程同步等待首帧。步进 10ms，最多 25 次（~250ms）。
        let stepMicroseconds: useconds_t = 10_000
        let maxAttempts = 25
        for _ in 0..<maxAttempts {
            usleep(stepMicroseconds)
            let now = item.currentTime()
            if output.hasNewPixelBuffer(forItemTime: now) {
                var displayTime2 = CMTime.invalid
                if let pixelBuffer = output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: &displayTime2) {
                    return pixelBuffer
                }
            }
        }
        // 兜底：即便 hasNewPixelBuffer 一直 false，也再试一次直接 copy（部分管线不更新该标志）。
        var fallbackDisplayTime = CMTime.invalid
        return output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: &fallbackDisplayTime)
    }

    /// 返回 output 以及它是否是本次新创建的（新创建时需要等首帧）。
    private static func ensureOutput(on item: AVPlayerItem) -> (output: AVPlayerItemVideoOutput, justCreated: Bool) {
        if let existing = objc_getAssociatedObject(item, &playerItemOutputKey) as? AVPlayerItemVideoOutput {
            return (existing, false)
        }
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
        item.add(output)
        objc_setAssociatedObject(item, &playerItemOutputKey, output, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return (output, true)
    }

    private static func contentsGravity(for videoGravity: AVLayerVideoGravity) -> CALayerContentsGravity {
        switch videoGravity {
        case .resize:
            return .resize
        case .resizeAspectFill:
            return .resizeAspectFill
        default:
            return .resizeAspect
        }
    }
}
#endif
