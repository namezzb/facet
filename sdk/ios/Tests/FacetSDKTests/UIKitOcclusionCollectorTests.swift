#if canImport(UIKit)
import UIKit
import XCTest
@testable import FacetSDK

@MainActor final class UIKitOcclusionCollectorTests: XCTestCase {
    private func object(_ value: [String: JSONValue]) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as! [String: Any]
    }
    func testPaintingDelegateDoesNotMakeAnotherLayerTheSameUIView() throws {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let decorative = CALayer(); decorative.frame = view.bounds; decorative.delegate = view
        view.layer.addSublayer(decorative)
        let item = displayItem(forLayer: view.layer, depth: 0)!
        XCTAssertEqual(item.oid, objectOid(view))
        XCTAssertEqual(item.subitems[0].oid, objectOid(decorative))
        XCTAssertNotEqual(item.oid, item.subitems[0].oid)
        XCTAssertEqual(item.subitems[0].cls, "CALayer")
    }
    func testNonzeroWindowOriginUsesScreenCoordinatesForBothFrameAndMapping() throws {
        let window = UIWindow(frame: CGRect(x: 30, y: 50, width: 200, height: 300))
        let view = UIView(frame: CGRect(x: 10, y: 20, width: 80, height: 40))
        window.addSubview(view)
        let expected = view.convert(view.bounds, to: window.screen.coordinateSpace)
        XCTAssertEqual(UIKitOcclusionCollector.frameInScreen(view.layer), expected)
        let item = displayItem(forLayer: view.layer, depth: 0)!
        XCTAssertEqual(item.frame.x, Double(expected.minX))
        let paint = try object(item.paintEvidence!)
        let matrix = (paint["localToScreen"] as? [String: Any])?["value"] as? [Double]
        XCTAssertEqual(matrix?[4], Double(expected.minX))
        XCTAssertEqual(matrix?[5], Double(expected.minY))
    }
    /// 310 §17.43：带旋转 / 缩放的图层不再一律 unknown —— 映射是 2D 仿射就原样报，
    /// 把局部 bounds 四角映过去要正好落在 UIKit 自己算出的位置；触摸证据仍只认纯平移。
    func testRotatedAndScaledLayersReportTheirAffineMapping() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        let view = UIView(frame: CGRect(x: 100, y: 100, width: 40, height: 20))
        window.addSubview(view)
        view.transform = CGAffineTransform(rotationAngle: .pi / 6).scaledBy(x: 2, y: 1.5)
        let item = displayItem(forLayer: view.layer, depth: 0)!
        let paint = try object(item.paintEvidence!)
        let mapping = paint["localToScreen"] as? [String: Any]
        XCTAssertEqual(mapping?["state"] as? String, "known")
        let m = try XCTUnwrap(mapping?["value"] as? [Double])
        for local in [CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0), CGPoint(x: 0, y: 20), CGPoint(x: 40, y: 20)] {
            let expected = view.convert(local, to: window.screen.coordinateSpace)
            XCTAssertEqual(m[0] * Double(local.x) + m[2] * Double(local.y) + m[4], Double(expected.x), accuracy: 0.001)
            XCTAssertEqual(m[1] * Double(local.x) + m[3] * Double(local.y) + m[5], Double(expected.y), accuracy: 0.001)
        }
        let touch = try object(item.touchDispatch!)
        XCTAssertEqual(touch["reason"] as? String, "touch-animation-or-transform-unobserved")
    }

    func testRealPerspectiveLayerStaysUnknown() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        let view = UIView(frame: CGRect(x: 100, y: 100, width: 80, height: 80))
        window.addSubview(view)
        var t = CATransform3DIdentity
        t.m34 = -1.0 / 200
        view.layer.transform = CATransform3DRotate(t, .pi / 4, 0, 1, 0)
        let item = displayItem(forLayer: view.layer, depth: 0)!
        let mapping = try object(item.paintEvidence!)["localToScreen"] as? [String: Any]
        XCTAssertEqual(mapping?["state"] as? String, "unknown")
        XCTAssertEqual(mapping?["reason"] as? String, "non-affine-layer-mapping")
    }

    func testPerspectiveSingularAndMismatchedFrameStayUnknown() {
        let size = CGSize(width: 10, height: 10)
        let frame = CGRect(x: 0, y: 0, width: 10, height: 10)
        func corners(_ points: [(CGFloat, CGFloat)]) -> [CGPoint] { points.map { CGPoint(x: $0.0, y: $0.1) } }
        let square = corners([(0, 0), (10, 0), (0, 10), (10, 10)])
        // 纯平移：照旧报。
        XCTAssertEqual(UIKitOcclusionCollector.affineMapping(origin: .zero, unitX: CGPoint(x: 1, y: 0), unitY: CGPoint(x: 0, y: 1),
            size: size, mappedCorners: square, frame: frame), [1, 0, 0, 1, 0, 0])
        // 透视：原点附近看着是单位阵，远角却被拉偏 —— 不是仿射。
        XCTAssertNil(UIKitOcclusionCollector.affineMapping(origin: .zero, unitX: CGPoint(x: 1, y: 0), unitY: CGPoint(x: 0, y: 1),
            size: size, mappedCorners: corners([(0, 0), (10, 0), (0, 10), (12, 11)]), frame: CGRect(x: 0, y: 0, width: 12, height: 11)))
        // 奇异：x 轴被压成 0，逆映射不存在。
        XCTAssertNil(UIKitOcclusionCollector.affineMapping(origin: .zero, unitX: .zero, unitY: CGPoint(x: 0, y: 1),
            size: size, mappedCorners: corners([(0, 0), (0, 0), (0, 10), (0, 10)]), frame: CGRect(x: 0, y: 0, width: 0, height: 10)))
        // 与 frame 不同口径（例如一边是窗口坐标、一边是屏幕坐标）：不报。
        XCTAssertNil(UIKitOcclusionCollector.affineMapping(origin: .zero, unitX: CGPoint(x: 1, y: 0), unitY: CGPoint(x: 0, y: 1),
            size: size, mappedCorners: square, frame: frame.offsetBy(dx: 30, dy: 0)))
    }

    func testStandardHitMatchesUIKitAndIgnoresBackgroundTransparency() throws {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let target = UIView(frame: CGRect(x: 20, y: 20, width: 50, height: 50))
        let cover = UIView(frame: CGRect(x: 10, y: 10, width: 100, height: 100))
        cover.backgroundColor = .clear
        root.addSubview(target); root.addSubview(cover)
        XCTAssertTrue(root.hitTest(CGPoint(x: 40, y: 40), with: nil) === cover)
        let item = displayItem(forLayer: root.layer, depth: 0)!
        let facts = try object(item.touchDispatch!)
        XCTAssertEqual(facts["state"] as? String, "known")
        XCTAssertEqual(facts["childRuntimeIds"] as? [String], ["@ios-\(objectOid(target))", "@ios-\(objectOid(cover))"])
        cover.isUserInteractionEnabled = false
        XCTAssertTrue(root.hitTest(CGPoint(x: 40, y: 40), with: nil) === target)
        XCTAssertEqual(try object(displayItem(forLayer: cover.layer, depth: 0)!.touchDispatch!)["rejectsSubtree"] as? Bool, true)
    }
    func testLayerZOrderDoesNotReplaceUIViewInputOrder() throws {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let a = UIView(frame: root.bounds), b = UIView(frame: root.bounds)
        root.addSubview(a); root.addSubview(b); a.layer.zPosition = 10
        XCTAssertTrue(root.hitTest(CGPoint(x: 50, y: 50), with: nil) === b)
        let item = displayItem(forLayer: root.layer, depth: 0)!
        XCTAssertEqual(try object(item.touchDispatch!)["childRuntimeIds"] as? [String], ["@ios-\(objectOid(a))", "@ios-\(objectOid(b))"])
        let paint = try object(item.paintEvidence!)
        XCTAssertEqual((paint["childOrder"] as? [String: Any])?["value"] as? [Int], [1, 0])
    }
    func testCustomHitAndAnimationCannotBecomeStandardFacts() throws {
        let view = CustomHit(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(try object(UIKitOcclusionCollector.touch(layer: view.layer, frame: view.frame, children: []))["state"] as? String, "unknown")
        let plain = UIView(frame: view.frame)
        plain.layer.add(CABasicAnimation(keyPath: "opacity"), forKey: "fade")
        XCTAssertEqual(try object(UIKitOcclusionCollector.touch(layer: plain.layer, frame: plain.frame, children: []))["state"] as? String, "unknown")
    }
    func testRoundedBackgroundAndUnknownMaskAreSerialized() throws {
        let view = UIView(frame: CGRect(x: 12, y: 18, width: 100, height: 80))
        view.backgroundColor = .blue; view.layer.cornerRadius = 12
        view.layer.cornerCurve = .circular
        let paint = try object(displayItem(forLayer: view.layer, depth: 0)!.paintEvidence!)
        XCTAssertEqual((paint["compositing"] as? [String: Any])?["state"] as? String, "known", String(describing: paint))
        let fills = (paint["background"] as? [String: Any])?["value"] as? [[String: Any]]
        XCTAssertEqual(fills?.first?["radii"] as? [Double], Array(repeating: 12, count: 8))
        XCTAssertEqual(fills?.first?["colors"] as? [String], ["#FF0000FF"])
        view.layer.mask = CALayer()
        let masked = try object(displayItem(forLayer: view.layer, depth: 0)!.paintEvidence!)
        XCTAssertEqual((masked["compositing"] as? [String: Any])?["state"] as? String, "unknown")
    }
    /// iOS 26 puts a `DestOutView` inside the tab bar whose layer geometry is not
    /// a finite number. Emitting it made JSONSerialization reject the whole
    /// snapshot, so every capture of a screen with a tab bar failed.
    func testNonFiniteLayerGeometryBecomesAnExplicitGapInsteadOfFailingTheEncoder() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.addSubview(view)
        view.backgroundColor = .black
        view.layer.cornerRadius = .infinity
        let paint = try object(UIKitOcclusionCollector.paint(layer: view.layer, frame: view.frame, children: []))
        let background = paint["background"] as! [String: Any]
        XCTAssertEqual(background["state"] as? String, "unknown")
        XCTAssertEqual(background["reason"] as? String, "non-finite-layer-geometry")
        // The encoder has to accept the result: that is the whole point.
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: paint))
    }
    /// UIKit clamps an infinite window level to a finite one, so this guard cannot
    /// be reached through the public API. It stays as defence for the encoder and
    /// is only asserted on the path that is reachable.
    func testAnOrdinaryWindowStillReportsItsGroup() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        window.windowLevel = .normal
        let group = try XCTUnwrap(UIKitOcclusionCollector.windowGroup(window))
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: try object(group)))
    }
    func testAlmostOpaqueColorCannotRoundIntoOpaqueEvidence() throws {
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: 100, height: 80)
        layer.backgroundColor = UIColor(red: 0, green: 0, blue: 1, alpha: 0.9999).cgColor
        let paint = try object(UIKitOcclusionCollector.paint(layer: layer, frame: layer.frame, children: []))
        let fills = (paint["background"] as? [String: Any])?["value"] as? [[String: Any]]
        XCTAssertEqual(fills?.first?["colors"] as? [String], ["#FE0000FF"])
    }

    /// 连续圆角只有在真的被画出来或真的用于裁剪时才不可表示。iOS 18 的 UIWindow 下有一个
    /// 全屏 UIDropShadowView：62pt 连续圆角、不裁剪也不绘制。它是所有 App 内容的共同祖先，
    /// 判成不可表示会让整屏后代的 compositing 都变 unknown，一个遮挡场景都判不出来。
    func testInertContinuousCornerDoesNotInvalidateCompositing() throws {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        view.layer.cornerRadius = 62
        view.layer.cornerCurve = .continuous
        view.layer.masksToBounds = false
        view.backgroundColor = nil

        let inert = try object(UIKitOcclusionCollector.paint(layer: view.layer, frame: view.frame, children: []))
        XCTAssertEqual((inert["compositing"] as? [String: Any])?["state"] as? String, "known")
        XCTAssertEqual((inert["compositing"] as? [String: Any])?["value"] as? String, "source-over")

        // 同一个圆角一旦真的用来裁剪，仍然要判不可表示——守住「收窄」没有收过头。
        view.layer.masksToBounds = true
        let clipping = try object(UIKitOcclusionCollector.paint(layer: view.layer, frame: view.frame, children: []))
        XCTAssertEqual((clipping["compositing"] as? [String: Any])?["reason"] as? String, "continuous-corner-unrepresented")

        // 画出来也一样：背景色按圆角绘制，形状表达不了就不能声称证明。
        view.layer.masksToBounds = false
        view.backgroundColor = .red
        let painting = try object(UIKitOcclusionCollector.paint(layer: view.layer, frame: view.frame, children: []))
        XCTAssertEqual((painting["compositing"] as? [String: Any])?["reason"] as? String, "continuous-corner-unrepresented")
    }

    /// 320：采集器自己剪掉屏外整页的图层（收起的导航栏就是这个形状），原先会让这个节点的
    /// childOrder 报 unknown。它是全屏内容的共同祖先，于是整屏一点遮挡都判不出来。
    /// 剩下那些孩子的前后关系仍然是事实，被剪掉的那些只记一条「只加墨」的检查。
    func testPrunedOffscreenSublayerKeepsTheOrderOfWhatWeDidEmit() throws {
        let screen = UIScreen.main.bounds
        let window = UIWindow(frame: screen)
        let container = UIView(frame: screen)
        window.addSubview(container)
        let hiddenBar = UIView(frame: CGRect(x: 0, y: -60, width: screen.width, height: 60))
        let content = UIView(frame: container.bounds)
        container.addSubview(hiddenBar); container.addSubview(content)
        XCTAssertTrue(isLayerOffScreenFullPage(hiddenBar.layer))

        let item = try XCTUnwrap(displayItem(forLayer: container.layer, depth: 0))
        XCTAssertEqual(item.subitems.map(\.oid), [objectOid(content)])
        let paint = try object(try XCTUnwrap(item.paintEvidence))
        let order = paint["childOrder"] as? [String: Any]
        XCTAssertEqual(order?["state"] as? String, "known")
        XCTAssertEqual(order?["value"] as? [Int], [0])
        let checks = try XCTUnwrap(paint["compositingChecks"] as? [[String: Any]])
        XCTAssertEqual(checks.first { $0["name"] as? String == "child-set" }?["reason"] as? String, "omitted-sublayer-painter")
    }

    /// 逐项报告是 310 §17.42 A 的契约：一条读不到不能把别的检查一起吞掉，
    /// 概括 reason 只是第一条未通过项的转述。
    func testCompositingIsReportedCheckByCheck() throws {
        let plain = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let clean = try object(UIKitOcclusionCollector.paint(layer: plain.layer, frame: plain.frame, children: []))
        let passed = try XCTUnwrap(clean["compositingChecks"] as? [[String: Any]])
        XCTAssertFalse(passed.isEmpty)
        XCTAssertTrue(passed.allSatisfy { $0["state"] as? String == "passed" })
        XCTAssertEqual((clean["compositing"] as? [String: Any])?["state"] as? String, "known")

        let effect = UIVisualEffectView(frame: plain.frame)
        effect.layer.shouldRasterize = true
        let mixed = try object(UIKitOcclusionCollector.paint(layer: effect.layer, frame: effect.frame, children: []))
        let checks = try XCTUnwrap(mixed["compositingChecks"] as? [[String: Any]])
        let reason = { (name: String) in checks.first { $0["name"] as? String == name }?["reason"] as? String }
        XCTAssertEqual(reason("rasterization"), "rasterization-or-edge-antialiasing")
        XCTAssertEqual(reason("material"), "material-compositing-unobserved")
        XCTAssertNil(reason("mask-or-filter"))
        XCTAssertEqual((mixed["compositing"] as? [String: Any])?["reason"] as? String, "rasterization-or-edge-antialiasing")
    }
}
private final class CustomHit: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}
#endif
