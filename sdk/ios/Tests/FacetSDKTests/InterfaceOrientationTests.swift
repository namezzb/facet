import XCTest
@testable import FacetSDK

final class InterfaceOrientationTests: XCTestCase {
    func testMapsUIKitRawValuesToProtocolNames() {
        XCTAssertEqual(InterfaceOrientation.name(rawValue: 1), "portrait")
        XCTAssertEqual(InterfaceOrientation.name(rawValue: 2), "portraitUpsideDown")
        XCTAssertEqual(InterfaceOrientation.name(rawValue: 3), "landscapeLeft")
        XCTAssertEqual(InterfaceOrientation.name(rawValue: 4), "landscapeRight")
        XCTAssertNil(InterfaceOrientation.name(rawValue: 0))
        XCTAssertNil(InterfaceOrientation.name(rawValue: 99))
    }

    func testMapsFixedScreenWindowXAxisToAllInterfaceOrientations() {
        XCTAssertEqual(InterfaceOrientation.name(fixedScreenXAxisX: 1, y: 0), "portrait")
        XCTAssertEqual(InterfaceOrientation.name(fixedScreenXAxisX: -1, y: 0), "portraitUpsideDown")
        XCTAssertEqual(InterfaceOrientation.name(fixedScreenXAxisX: 0, y: -1), "landscapeLeft")
        XCTAssertEqual(InterfaceOrientation.name(fixedScreenXAxisX: 0, y: 1), "landscapeRight")
    }

    func testFixedScreenXAxisRejectsMissingOrNonFiniteGeometry() {
        XCTAssertNil(InterfaceOrientation.name(fixedScreenXAxisX: 0, y: 0))
        XCTAssertNil(InterfaceOrientation.name(fixedScreenXAxisX: .nan, y: 1))
        XCTAssertNil(InterfaceOrientation.name(fixedScreenXAxisX: 1, y: .infinity))
    }

    func testProjectsFullScreenFixedRectToEveryInterfaceAxis() {
        let fixedBounds = CGRect(x: 0, y: 0, width: 390, height: 844)

        XCTAssertEqual(
            InterfaceOrientation.screenRect(
                fromFixed: fixedBounds,
                fixedBounds: fixedBounds,
                orientation: "portrait"
            ),
            CGRect(x: 0, y: 0, width: 390, height: 844)
        )
        XCTAssertEqual(
            InterfaceOrientation.screenRect(
                fromFixed: fixedBounds,
                fixedBounds: fixedBounds,
                orientation: "portraitUpsideDown"
            ),
            CGRect(x: 0, y: 0, width: 390, height: 844)
        )
        for orientation in ["landscapeLeft", "landscapeRight"] {
            XCTAssertEqual(
                InterfaceOrientation.screenRect(
                    fromFixed: fixedBounds,
                    fixedBounds: fixedBounds,
                    orientation: orientation
                ),
                CGRect(x: 0, y: 0, width: 844, height: 390)
            )
        }
    }

    func testProjectsWindowOffsetInsteadOfOnlySwappingItsSize() {
        let fixedBounds = CGRect(x: 0, y: 0, width: 390, height: 844)
        let window = CGRect(x: 50, y: 100, width: 300, height: 500)

        XCTAssertEqual(
            InterfaceOrientation.screenRect(
                fromFixed: window,
                fixedBounds: fixedBounds,
                orientation: "landscapeRight"
            ),
            CGRect(x: 100, y: 40, width: 500, height: 300)
        )
        XCTAssertEqual(
            InterfaceOrientation.screenRect(
                fromFixed: window,
                fixedBounds: fixedBounds,
                orientation: "landscapeLeft"
            ),
            CGRect(x: 244, y: 50, width: 500, height: 300)
        )
    }

    /// 物理触点上报用的就是这条投影（`AppTouchObserver` → `DeviceTouchEmitter` →
    /// `InterfaceOrientation.screenPoint`）。点投影复用 `screenRect` 的零尺寸 rect，所以
    /// 「窗口原点」与「触点」永远同一套几何 —— 各写一份早晚会漂，而漂开的表现就是
    /// 2026-09-21 那条画到黑边上的轨迹：window 坐标被当成整屏坐标用，差一个窗口原点。
    func testProjectsPointThroughTheSameGeometryAsWindowRect() {
        // 展开的 iPhone Duo：fixed（自然竖屏）669×951，界面是 landscapeLeft 的 951×669。
        let fixedBounds = CGRect(x: 0, y: 0, width: 669, height: 951)
        let fixedPoint = CGPoint(x: 1, y: 288)

        func project(_ orientation: String) -> CGPoint {
            InterfaceOrientation.screenRect(
                fromFixed: CGRect(origin: fixedPoint, size: .zero),
                fixedBounds: fixedBounds,
                orientation: orientation
            ).origin
        }

        XCTAssertEqual(project("portrait"), CGPoint(x: 1, y: 288))
        XCTAssertEqual(project("portraitUpsideDown"), CGPoint(x: 668, y: 663))
        // 288 = (951 − 375) / 2，兼容窗口在整屏上的水平原点。
        XCTAssertEqual(project("landscapeLeft"), CGPoint(x: 663, y: 1))
        XCTAssertEqual(project("landscapeRight"), CGPoint(x: 288, y: 668))

        // 竖屏下窗口 rect 与其 origin 点必须落在同一处：这是「两套口径没有漂」的下限。
        let window = CGRect(x: 1, y: 288, width: 375, height: 667)
        XCTAssertEqual(
            InterfaceOrientation.screenRect(fromFixed: window, fixedBounds: fixedBounds, orientation: "portrait").origin,
            project("portrait")
        )
    }

    #if canImport(UIKit)
    /// 用真实 UIKit 换算验 `windowPoint(fromScreen:in:)`：一个不在屏幕原点的窗口（台前调度 / Split View /
    /// Duo 兼容窗口的形状），整屏上落在窗口内 (10, 20) 处的点必须换回 (10, 20)，且与 `screenPoint` 来回一圈不漂。
    func testWindowPointFromScreenUndoesTheWindowOrigin() {
        let window = UIWindow(frame: CGRect(x: 288, y: 40, width: 375, height: 667))
        let inside = CGPoint(x: 10, y: 20)
        let screen = InterfaceOrientation.screenPoint(inside, in: window)
        XCTAssertEqual(screen.x, 298, accuracy: 0.001)
        XCTAssertEqual(screen.y, 60, accuracy: 0.001)
        let back = InterfaceOrientation.windowPoint(fromScreen: screen, in: window)
        XCTAssertEqual(back.x, inside.x, accuracy: 0.001)
        XCTAssertEqual(back.y, inside.y, accuracy: 0.001)
    }
    #endif

    /// `fixedPoint(fromScreen:)` 是 `screenRect(fromFixed:)` 对点的逆：四个方向都要来回一趟回到原点，
    /// 否则 core 推来的整屏触点换回 window 坐标时会落到错的边上。
    func testFixedPointFromScreenInvertsScreenProjectionForEveryOrientation() {
        let fixedBounds = CGRect(x: 0, y: 0, width: 669, height: 951)
        let fixedPoint = CGPoint(x: 288, y: 1)
        for orientation in ["portrait", "portraitUpsideDown", "landscapeLeft", "landscapeRight"] {
            let screen = InterfaceOrientation.screenRect(
                fromFixed: CGRect(origin: fixedPoint, size: .zero),
                fixedBounds: fixedBounds,
                orientation: orientation
            ).origin
            XCTAssertEqual(
                InterfaceOrientation.fixedPoint(fromScreen: screen, fixedBounds: fixedBounds, orientation: orientation),
                fixedPoint,
                orientation
            )
        }
    }
}
