import XCTest
@testable import FacetSDK

final class ConnectionToastTests: XCTestCase {
    func testRemoteFailureMessageIncludesEndpointAndRecoveryHint() {
        XCTAssertEqual(
            ConnectionToast.remoteFailureMessage(
                deviceName: "iPhone 15",
                stableDeviceId: "device-123",
                host: "relay.example.test"
            ),
            """
            Facet 远程连接失败
            设备: iPhone 15
            ID: device-123
            Server: relay.example.test
            请检查网络、企业 VPN 或二维码后重试
            """
        )
    }

    func testRemoteFailureMessageOmitsBlankEndpoint() {
        XCTAssertEqual(
            ConnectionToast.remoteFailureMessage(
                deviceName: "iPhone",
                stableDeviceId: "device-123",
                host: " "
            ),
            """
            Facet 远程连接失败
            设备: iPhone
            ID: device-123
            请检查网络、企业 VPN 或二维码后重试
            """
        )
    }

    // MARK: - 断开按钮出现的条件

    func testRemoteConnectedOffersDisconnect() {
        XCTAssertEqual(
            connectionToastAction(connected: true, mode: .remote(host: "10.0.0.2:49170"), title: "断开连接")?.title,
            "断开连接"
        )
    }

    func testRemoteConnectedWithoutHostStillOffersDisconnect() {
        // host 只是显示信息，拿不到不影响"这是一条远程连接"这个事实。
        XCTAssertNotNil(connectionToastAction(connected: true, mode: .remote(host: nil), title: "断开连接"))
    }

    func testLocalConnectionHasNoDisconnect() {
        // 本地连接（USB / 局域网直连）不经 relay，给了也是死键。
        XCTAssertNil(connectionToastAction(connected: true, mode: .local, title: "断开连接"))
    }

    func testDisconnectedRemoteHasNoDisconnect() {
        // 已经断开了，再给"断开"没有意义。
        XCTAssertNil(connectionToastAction(connected: false, mode: .remote(host: "10.0.0.2:49170"), title: "断开连接"))
    }

    func testActionableToastStaysLongerThanPlainOne() {
        // 3 秒够读完三行字，但不够"看到按钮 → 决定 → 抬手点下去"。
        XCTAssertGreaterThan(ConnectionToast.actionableDurationSeconds, ConnectionToast.plainDurationSeconds)
    }

    // MARK: - 触摸拦截（planning/233 问题 7）

    func testPlainToastNeverEatsTouches() {
        // 这是本组用例的核心：纯提示的 toast 压在首屏按钮上会让 tap 静默失效，
        // 而症状（不抛错、无异常返回值、只是"点了没反应"）几乎无法归因。
        XCTAssertFalse(connectionToastShouldAcceptTouches(action: nil))
    }

    func testActionableToastKeepsItsButtonTappable() {
        // 修法不能是"一律关掉交互"——带按钮的 toast 本来就要能点，那是设计意图。
        let action = ConnectionToastAction(title: "断开连接") {}
        XCTAssertTrue(connectionToastShouldAcceptTouches(action: action))
    }

    func testToastDisabledSwitchDefaultsOff() {
        // 默认必须是开着的：关掉 toast 是自动化场景的显式选择，不是所有人的默认。
        UserDefaults.standard.removeObject(forKey: "FacetConnectionToastDisabled")
        XCTAssertFalse(ConnectionToast.isDisabled)
    }

    func testToastDisabledSwitchReadsUserDefaults() {
        // 走 UserDefaults 而不是 Info.plist，是为了让自动化能用启动参数关掉它
        // （`-FacetConnectionToastDisabled YES`），不需要重新构建被测 App。
        UserDefaults.standard.set(true, forKey: "FacetConnectionToastDisabled")
        defer { UserDefaults.standard.removeObject(forKey: "FacetConnectionToastDisabled") }
        XCTAssertTrue(ConnectionToast.isDisabled)
    }
}
