import XCTest
@testable import FacetSDK

final class DevicePluginInvokeResultTests: XCTestCase {
    func testSharedDevicePluginInvokeResultUnwrappingFixture() throws {
        for fixture in try loadFixtures() {
            guard let payload = fixture["payload"] as? [String: Any],
                  let expected = fixture["expected"] as? [String: Any],
                  let name = fixture["name"] as? String else {
                return XCTFail("invalid fixture row: \(fixture)")
            }

            let value = RequestHandler.devicePluginInvokeResultValue(from: payload)
            XCTAssertTrue(NSDictionary(dictionary: value as? [String: Any] ?? [:]).isEqual(to: expected), name)
        }
    }

    /// 按**测试源码自己的位置**找 fixture，不按 cwd。
    ///
    /// 模拟器里跑测试时 cwd 是 app 的沙盒目录，从那儿往上拼永远拼不到仓库路径
    /// （这条测试因此在模拟器上稳定失败，是环境问题不是断言问题）。`#filePath` 在编译时
    /// 落下的就是这个文件在仓库里的位置，编译和运行在同一台机器上，路径必然成立。
    private func loadFixtures() throws -> [[String: Any]] {
        // <repo>/sdk/ios/Tests/FacetSDKTests/DevicePluginInvokeResultTests.swift → <repo>/sdk
        let sdkRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = sdkRoot.appendingPathComponent("fixtures/device-plugin-invoke-result-unwrapping.json")
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw NSError(domain: "DevicePluginInvokeResultTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "fixture not found at \(url.path)"])
        }
        let data = try Data(contentsOf: url)
        return try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
    }
}
