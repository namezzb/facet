#if canImport(UIKit)
import UIKit
import XCTest
@testable import FacetSDK

final class IvarTracerTests: XCTestCase {
    func testTracesObjcAndSwiftStoredPropertiesOfAppClasses() throws {
        let viewController = TracedHostViewController()
        viewController.loadViewIfNeeded()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.rootViewController = viewController
        window.isHidden = false
        _ = viewController.lazyBadge  // 让 lazy 存储真的有值

        let index = IvarTracer.trace(windows: [window], scope: .appClasses)

        let title = try XCTUnwrap(index.traces(for: viewController.titleLabel))
        XCTAssertEqual(title, [IvarTrace(hostClassName: "TracedHostViewController", ivarName: "titleLabel", relation: "",
                                        qualifiedHostClassName: NSStringFromClass(TracedHostViewController.self))])
        let badge = try XCTUnwrap(index.traces(for: viewController.lazyBadge))
        XCTAssertEqual(badge.map(\.ivarName), ["lazyBadge"], "lazy var 的 $__lazy_storage_$_ 前缀要剥掉")
        XCTAssertEqual(badge.map(\.qualifiedHostClassName), [NSStringFromClass(TracedHostViewController.self)])
        let content = try XCTUnwrap(index.traces(for: viewController.content))
        XCTAssertEqual(content.map(\.relation), [""], "持有者是 VC 而不是 superview，关系留空")
        XCTAssertNil(index.traces(for: viewController.view), "VC 的根视图由 UIKit 私有 ivar 持有，appClasses 不该扫到系统类")
        XCTAssertGreaterThan(index.hostCount, 0)
        XCTAssertGreaterThanOrEqual(index.elapsedMs, 0)
    }

    func testAllClassesScopeReachesUIKitPrivateIvars() throws {
        let viewController = TracedHostViewController()
        viewController.loadViewIfNeeded()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.rootViewController = viewController
        window.isHidden = false

        let index = IvarTracer.trace(windows: [window], scope: .allClasses)

        let rootTraces = try XCTUnwrap(index.traces(for: viewController.view))
        XCTAssertTrue(rootTraces.contains { $0.hostClassName == "UIViewController" && $0.ivarName == "_view" },
                      "旧口径要能看到 UIViewController._view，实际：\(rootTraces)")
    }

    // 曾经：测试模块名 FacetSDKTests 命中 isInspectorPrivateLayer 的宽泛 "Facet" 前缀，
    // 本模块里定义的 view 走 displayItem(forLayer:) 会被整个滤成 nil。判定已改成按类型自己的
    // 名字 + 精确模块名（`FacetSDK.`），本模块的 view 不再被误伤。
    func testHostSwitchOnlyReachesTheTwoProductScopes() {
        // 宿主 API 是个布尔；allClasses 是量成本上界用的内部口径，从这里到不了（planning/65 §3.3）。
        let original = Facet.ivarTraceEnabled
        defer { Facet.ivarTraceEnabled = original }
        Facet.ivarTraceEnabled = true
        XCTAssertEqual(Facet.ivarTraceScope, .appClasses)
        Facet.ivarTraceEnabled = false
        XCTAssertEqual(Facet.ivarTraceScope, .off)
    }

    func testOffScopeCollectsNothingAndTraversalStaysClean() throws {
        let host = TracedContainerView()
        let index = IvarTracer.trace(windows: [], scope: .off)
        XCTAssertNil(index.traces(for: host.child))
        XCTAssertEqual(index.hostCount, 0)

        let item = try XCTUnwrap(displayItem(forLayer: host.child.layer, depth: 0))
        XCTAssertNil(item.ivarTraces, "没有索引时节点不带 ivarTraces 字段")
    }

    func testDisplayItemAttachesTracesByObjectIdentity() throws {
        let host = TracedContainerView()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.addSubview(host)
        let index = IvarTracer.trace(windows: [window], scope: .appClasses)

        let child = try XCTUnwrap(displayItem(forLayer: host.child.layer, depth: 0, ivarTraces: index))
        XCTAssertEqual(child.ivarTraces, [IvarTrace(hostClassName: "TracedContainerView", ivarName: "child", relation: "superview",
                                                 qualifiedHostClassName: NSStringFromClass(TracedContainerView.self))])
        let orphan = try XCTUnwrap(displayItem(forLayer: UIView().layer, depth: 0, ivarTraces: index))
        XCTAssertNil(orphan.ivarTraces, "没人持有的节点不带字段")
    }

    func testNestedPrivateDeclaringClassesWithSameDisplayNameKeepRawRuntimeIdentity() throws {
        let host = SecondHostNamespace.HostView()
        _ = host.inheritedMirrorChild
        _ = host.ownMirrorChild
        var index = IvarTraceIndex()
        IvarTracer.markIvars(of: host, scope: .appClasses, into: &index)

        let inheritedName = NSStringFromClass(FirstHostNamespace.HostView.self)
        let ownName = NSStringFromClass(SecondHostNamespace.HostView.self)
        XCTAssertNotEqual(inheritedName, ownName)
        XCTAssertNotEqual(ownName, String(describing: SecondHostNamespace.HostView.self), "private runtime 名不能 demangle")
        for (target, name, field) in [
            (host.inheritedObjcChild, inheritedName, "inheritedObjcChild"),
            (host.inheritedMirrorChild, inheritedName, "inheritedMirrorChild"),
            (host.ownObjcChild, ownName, "ownObjcChild"),
            (host.ownMirrorChild, ownName, "ownMirrorChild"),
        ] {
            let trace = try XCTUnwrap(index.traces(for: target)?.first { $0.ivarName == field })
            XCTAssertEqual(trace.hostClassName, "HostView")
            XCTAssertEqual(trace.qualifiedHostClassName, name, "必须使用声明类而非宿主实际子类")
        }
    }

    func testViewLayerAndMinimalCaptureKeepQualifiedNodeChainAndController() throws {
        let controller = NestedHostController()
        let host = SecondHostNamespace.HostView()
        controller.view = host
        host.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        host.addSubview(host.ownObjcChild)
        let expectedChain = [
            NSStringFromClass(SecondHostNamespace.HostView.self),
            NSStringFromClass(FirstHostNamespace.HostView.self),
            NSStringFromClass(UIView.self), NSStringFromClass(UIResponder.self), NSStringFromClass(NSObject.self),
        ]
        let items = [
            displayItem(for: host),
            try XCTUnwrap(displayItem(forLayer: host.layer, depth: 0)),
            try XCTUnwrap(displayItem(forLayer: host.layer, depth: 0, minimal: true)),
        ]
        for item in items {
            XCTAssertEqual(item.cls, "HostView")
            XCTAssertEqual(item.classChain, buildClassChain(host), "旧展示链不改变")
            XCTAssertEqual(item.hostViewController, "NestedHostController")
            XCTAssertEqual(item.displayName, "NestedHostController", "VC 根视图的展示不改变")
            XCTAssertEqual(item.qualifiedClassName, expectedChain.first)
            XCTAssertEqual(item.qualifiedClassChain, expectedChain)
            XCTAssertEqual(item.qualifiedHostViewController, NSStringFromClass(NestedHostController.self))
            XCTAssertEqual(item.subitems.first?.qualifiedClassName, NSStringFromClass(UIView.self))
        }
    }

    func testPureLayerCapturePreservesRawPrivateClassAndSuperclassNames() throws {
        let layer = NestedHostLayer()
        for minimal in [false, true] {
            let item = try XCTUnwrap(displayItem(forLayer: layer, depth: 0, minimal: minimal))
            XCTAssertEqual(item.cls, "NestedHostLayer")
            XCTAssertEqual(item.qualifiedClassName, NSStringFromClass(NestedHostLayer.self))
            XCTAssertEqual(item.qualifiedClassChain, [NSStringFromClass(NestedHostLayer.self), "CALayer", "NSObject"])
            XCTAssertNil(item.qualifiedHostViewController)
        }
    }

    func testOffsetCollectorCompositionDoesNotDropQualifiedFields() throws {
        let container = UIView(frame: CGRect(x: 30, y: 40, width: 100, height: 100))
        let child = SecondHostNamespace.HostView()
        let controller = NestedHostController()
        controller.view = child
        let original = displayItem(for: child)
        let collector = QualifiedNodeCollector(container: container, item: original)
        try CollectorRegistry.shared.registerAll([collector])
        defer { CollectorRegistry.shared.unregister(collector) }

        let result = try XCTUnwrap(displayItem(forLayer: container.layer, depth: 0))
        let shifted = try XCTUnwrap(result.subitems.first)
        XCTAssertEqual(shifted.frame.x, original.frame.x + 30)
        XCTAssertEqual(shifted.frame.y, original.frame.y + 40)
        XCTAssertEqual(shifted.cls, original.cls)
        XCTAssertEqual(shifted.qualifiedClassName, original.qualifiedClassName)
        XCTAssertEqual(shifted.qualifiedClassChain, original.qualifiedClassChain)
        XCTAssertEqual(shifted.qualifiedHostViewController, original.qualifiedHostViewController)
    }
}

private final class TracedHostViewController: UIViewController {
    let titleLabel = UILabel()
    let content = UIView()
    lazy var lazyBadge = UIView()
    weak var weakPeer: UIView?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.addSubview(content)
        content.addSubview(titleLabel)
    }
}

private final class TracedContainerView: UIView {
    let child = UIView()
    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(child)
    }
    required init?(coder: NSCoder) { fatalError() }
}

private enum FirstHostNamespace {
    class HostView: UIView {
        @objc let inheritedObjcChild = UIView()
        lazy var inheritedMirrorChild = UIView()
    }
}

private enum SecondHostNamespace {
    final class HostView: FirstHostNamespace.HostView {
        @objc let ownObjcChild = UIView()
        lazy var ownMirrorChild = UIView()
    }
}

private final class NestedHostController: UIViewController {}
private final class NestedHostLayer: CALayer {}

private final class QualifiedNodeCollector: ViewTreeCollector {
    let collectorID = "test.qualified-node-offset"
    let source = "test"
    private let container: UIView
    private let item: DisplayItem

    init(container: UIView, item: DisplayItem) {
        self.container = container
        self.item = item
    }

    func canCollect(view: UIView) -> Bool { view === container }
    func prefetch(completion: @escaping () -> Void) { completion() }
    func collectSubtree(container: UIView) -> [DisplayItem] { [item] }
    func markTimedOut() {}
}
#endif
