import CoreGraphics
import QuartzCore

/// 图层「在窗口里实际能画出多大一块」的几何判定。
///
/// 起因：视频帧 patch 原先对 window 图层树里**每一个** `AVPlayerLayer` /
/// `AVSampleBufferDisplayLayer` 都做（`collectPlayerLayers` 递归遍历，没有任何可见性
/// 判断），而 patch 一旦非空就会把 LiveView 采集压到 `patchedVideoMaxFps = 5`。
/// 后果是「页面里只要挂着一个播放器，整条 LiveView 就 5fps」——哪怕它被滚出屏幕、
/// 一个像素都画不出来。
///
/// 只判「与 window.bounds 相交」还不够：滚动容器把内容裁掉时，图层的 window 矩形
/// 仍可能与 window.bounds 相交，而它其实完全被裁没了。所以要逐级与开了
/// `masksToBounds` 的祖先求交——这才是「可视区」的准确含义。
///
/// 放在 UIKit guard 之外、只依赖 QuartzCore：`CALayer` 在 macOS 上也有，于是这套
/// 几何逻辑能直接用 `swift test` 压（`LayerVisibilityTests`），不需要设备。
enum LayerVisibility {

    /// `layer` 在 `root` 坐标系里实际可见的矩形；完全不可见时返回 `.null`。
    ///
    /// - 逐级与开了 `masksToBounds` 的祖先求交（滚动容器、圆角裁剪都属此类）。
    /// - `layer` 不在 `root` 的图层树里时返回 `.null`——拿不到有意义的几何关系，
    ///   宁可当作不可见，也不要靠 `convert` 在跨树情况下的未定义结果去猜。
    static func visibleRect(of layer: CALayer, in root: CALayer) -> CGRect {
        let bounds = layer.bounds
        guard bounds.width > 0, bounds.height > 0 else { return .null }

        var rect = layer.convert(bounds, to: root)
        var reachedRoot = layer === root
        var ancestor = layer.superlayer
        while let current = ancestor {
            if current === root {
                reachedRoot = true
                break
            }
            if current.masksToBounds {
                rect = rect.intersection(current.convert(current.bounds, to: root))
                if rect.isNull || rect.isEmpty { return .null }
            }
            ancestor = current.superlayer
        }
        guard reachedRoot else { return .null }

        let clipped = rect.intersection(root.bounds)
        return clipped.isEmpty ? .null : clipped
    }

    /// `layer` 是否与 `root` 的可视区有交集。
    static func intersectsVisibleArea(of layer: CALayer, in root: CALayer) -> Bool {
        !visibleRect(of: layer, in: root).isNull
    }
}
