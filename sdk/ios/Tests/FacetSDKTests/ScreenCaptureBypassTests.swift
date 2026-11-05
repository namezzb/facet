import XCTest
@testable import FacetSDK
#if canImport(UIKit)
import UIKit
#endif

final class ScreenCaptureBypassTests: XCTestCase {
    func testDefaultsOnOnlyAfterTheFirstConnection() {
        var applied: [Bool] = []
        let state = ConnectionBoundScreenCaptureBypassState { applied.append($0) }

        XCTAssertFalse(state.snapshot.effective)
        let connected = state.setConnection(source: "local", connected: true)

        XCTAssertTrue(connected.requested)
        XCTAssertTrue(connected.effective)
        XCTAssertEqual(applied, [true])
    }

    func testExplicitDisableWinsAcrossReconnects() {
        var applied: [Bool] = []
        let state = ConnectionBoundScreenCaptureBypassState { applied.append($0) }
        state.setConnection(source: "remote-1", connected: true)

        state.setRequested(false)
        state.setConnection(source: "remote-1", connected: false)
        let reconnected = state.setConnection(source: "remote-2", connected: true)

        XCTAssertFalse(reconnected.requested)
        XCTAssertFalse(reconnected.effective)
        XCTAssertEqual(applied, [true, false])
    }

    func testLastDisconnectRestoresButOneOfTwoDoesNot() {
        var applied: [Bool] = []
        let state = ConnectionBoundScreenCaptureBypassState { applied.append($0) }
        state.setConnection(source: "local", connected: true)
        state.setConnection(source: "remote", connected: true)

        XCTAssertTrue(state.setConnection(source: "local", connected: false).effective)
        XCTAssertFalse(state.setConnection(source: "remote", connected: false).effective)
        XCTAssertEqual(applied, [true, false])
    }

    func testObjCBridgeMasksBothCaptureStateGenerationsAndRestoresOriginals() {
        // 前置条件：全局控制器此刻不该挂着任何连接。
        //
        // 这是本文件里唯一动全局单例的用例，`effective = requested && 连接数>0` —— 别的用例漏掉
        // 一个未断开的 source 时，下面「断开后应恢复」那三条会红，症状是「怎么还在遮挡」，
        // 离真因隔着好几步（2026-09-13 全量里撞到过一次，单跑必过，静态读不出泄漏源）。
        // 先在这里断言，下次它会当场点名连接数，而不是让人从遮挡行为反推。
        XCTAssertEqual(
            ScreenCaptureBypassController.snapshotForTesting.connectionCount, 0,
            "进入本用例时全局控制器还挂着连接：有别的用例报了 connected 却没断开"
        )
        // Controller 的全局 requested 初值为 true；用唯一 source，测试后务必清掉。
        ScreenCaptureBypassController.reportConnection(source: "test-filter", connected: true)
        XCTAssertFalse(ScreenCaptureBypassController.filterLegacyCapturedValue(true))
        XCTAssertEqual(ScreenCaptureBypassController.filterSceneCaptureState(1), 0)

        #if canImport(UIKit)
        if #available(iOS 17.0, *) {
            let capturedTraits = UITraitCollection(sceneCaptureState: .active)
            XCTAssertEqual(capturedTraits.sceneCaptureState, .inactive)
        }
        #endif

        ScreenCaptureBypassController.reportConnection(source: "test-filter", connected: false)
        XCTAssertTrue(ScreenCaptureBypassController.filterLegacyCapturedValue(true))
        XCTAssertEqual(ScreenCaptureBypassController.filterSceneCaptureState(1), 1)

        #if canImport(UIKit)
        if #available(iOS 17.0, *) {
            let capturedTraits = UITraitCollection(sceneCaptureState: .active)
            XCTAssertEqual(capturedTraits.sceneCaptureState, .active)
        }
        #endif
    }
}
