import Foundation
import QuartzCore
import XCTest
@testable import FacetSDK

#if canImport(UIKit)
import UIKit
import AVFoundation

/// planning/146 review P2-4：`isVideoInternalRenderLayer` 曾按 `hasPrefix("Fig")` 无条件
/// 剪掉整棵子树，会误删业务自定义的 FigureLayer / FigBadgeLayer。收窄为「Fig 前缀 + 无宿主
/// UIView + 处于视频承载层之下」三条件同时满足才裁。
final class VideoInternalLayerFilterTests: XCTestCase {
    // 类名以 Fig 开头，模拟 Apple 私有解码层的命名。
    final class FigVideoTestLayer: CALayer {}
    // 类名以 Fig 开头，但代表业务自定义层。
    final class FigureBusinessLayer: CALayer {}

    func testPrunesFigLayerWithoutHostViewUnderAVPlayer() {
        let player = AVPlayerLayer()
        let fig = FigVideoTestLayer()
        player.addSublayer(fig)
        XCTAssertTrue(isVideoInternalRenderLayer(fig))
    }

    func testPrunesNestedFigLayerUnderAnotherFigLayer() {
        let player = AVPlayerLayer()
        let outer = FigVideoTestLayer()
        let inner = FigVideoTestLayer()
        player.addSublayer(outer)
        outer.addSublayer(inner)
        XCTAssertTrue(isVideoInternalRenderLayer(inner))
    }

    func testKeepsFigPrefixedBusinessLayerBackingAView() {
        // 业务 FigureLayer 作为某个 view 的 backing layer：有宿主 UIView delegate，不应被裁。
        let host = UIView()
        let fig = FigureBusinessLayer()
        fig.delegate = host
        let player = AVPlayerLayer()
        player.addSublayer(fig)
        XCTAssertFalse(isVideoInternalRenderLayer(fig))
    }

    func testKeepsFigPrefixedLayerNotUnderVideoAncestor() {
        // 独立的业务 FigBadgeLayer，不在任何视频承载层之下，不应被裁。
        let container = CALayer()
        let fig = FigureBusinessLayer()
        container.addSublayer(fig)
        XCTAssertFalse(isVideoInternalRenderLayer(fig))
    }

    func testKeepsNonFigLayerUnderAVPlayer() {
        let player = AVPlayerLayer()
        let normal = CALayer()
        player.addSublayer(normal)
        XCTAssertFalse(isVideoInternalRenderLayer(normal))
    }
}
#endif
